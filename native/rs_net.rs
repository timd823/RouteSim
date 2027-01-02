//! RouteSim's addition to idevice-ffi: reaching the iPhone's own services through the VPN
//! interface of LocalDevVPN.
//!
//! Without Wi-Fi iOS can send such a connection out over mobile data, although the VPN is on.
//! So connections are tied to the tunnel interface first, and only use the normal routing when
//! that does not work. This file also finds the port of the remotepairing service without
//! Bonjour, which needs a network that can do multicast.
//!
//! It also opens the tunnel with a time limit and keeps an internal error of the library from
//! ending the whole app.
//!
//! scripts/build-idevice.sh copies this file into the ffi crate and makes the tunnel code use
//! `connect` and the runtime use `contain`.

use std::{
    ffi::{CStr, c_char, c_int},
    io,
    net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4},
    os::fd::AsRawFd,
    time::{Duration, Instant},
};

use idevice::{
    IdeviceError, RsdService,
    heartbeat::HeartbeatClient,
    lockdown::LockdownClient,
    mobile_image_mounter::ImageMounter,
    remote_pairing::{RemotePairingClient, RpPairingSocket, connect_tls_psk_tunnel_native},
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle as Tunnel},
};
use tokio::{
    net::{TcpSocket, TcpStream},
    task::JoinSet,
    time::timeout,
};

use crate::{
    IdeviceFfiError,
    core_device_proxy::AdapterHandle,
    ffi_err,
    heartbeat::HeartbeatClientHandle,
    rp_pairing_file::RpPairingFileHandle,
    rsd::RsdHandshakeHandle,
    run_sync_local,
    tunnel_provider::write_result,
};

pub const RS_NET_OK: c_int = 0;
pub const RS_NET_REFUSED: c_int = 1;
pub const RS_NET_TIMEOUT: c_int = 2;
/// Something listens there, but it is not the remotepairing service.
pub const RS_NET_OTHER_SERVICE: c_int = 3;
pub const RS_NET_FAILED: c_int = 4;
pub const RS_NET_NO_TUNNEL: c_int = 5;

/// How long the attempt through the tunnel interface may take before the normal routing.
const BOUND_TIMEOUT: Duration = Duration::from_secs(3);
const SCAN_CONNECT_TIMEOUT: Duration = Duration::from_millis(400);
const HANDSHAKE_TIMEOUT: Duration = Duration::from_millis(1500);

/// A panic must not cross into C: that ends the app, and with it the simulation. The calling
/// thread is parked instead. RouteSim gives up on a call that takes too long and opens a new
/// connection, so this costs one thread.
pub(crate) fn contain<R>(work: impl FnOnce() -> R) -> R {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(work)) {
        Ok(result) => result,
        Err(_) => loop {
            std::thread::sleep(Duration::from_secs(3600));
        },
    }
}

/// Like `contain`, on a thread of its own with plenty of stack. iOS gives a background thread
/// 512 KB; opening the tunnel needs more and would end the app.
pub(crate) fn roomy<R>(work: impl FnOnce() -> R) -> R {
    struct Across<T>(T);
    // The caller waits until the work is done, so nothing is used by two threads at once.
    unsafe impl<T> Send for Across<T> {}

    let mut work = Some(work);
    let place = Across(&mut work);
    let result = std::thread::scope(|scope| {
        std::thread::Builder::new()
            .name("RouteSim idevice".into())
            .stack_size(8 << 20)
            .spawn_scoped(scope, move || {
                let place = place;
                Across(contain(place.0.take().expect("only taken here")))
            })
            .ok()
            .map(|thread| thread.join())
    });
    match result {
        Some(Ok(result)) => result.0,
        Some(Err(_)) => contain(|| panic!("the worker never panics")),
        // No thread to be had: still better than nothing.
        None => contain(work.take().expect("the thread never started")),
    }
}

/// The tunnel interface whose address is in the same /16 as `target` (10.7.x.x).
fn tunnel_index(target: Ipv4Addr) -> Option<u32> {
    let mut list: *mut libc::ifaddrs = std::ptr::null_mut();
    if unsafe { libc::getifaddrs(&mut list) } != 0 {
        return None;
    }
    let mut found = None;
    let mut next = list;
    while !next.is_null() && found.is_none() {
        let entry = unsafe { &*next };
        next = entry.ifa_next;
        if entry.ifa_addr.is_null()
            || entry.ifa_flags & (libc::IFF_UP as libc::c_uint) == 0
            || c_int::from(unsafe { (*entry.ifa_addr).sa_family }) != libc::AF_INET
            || !unsafe { CStr::from_ptr(entry.ifa_name) }.to_bytes().starts_with(b"utun")
        {
            continue;
        }
        let address = unsafe { std::ptr::read_unaligned(entry.ifa_addr as *const libc::sockaddr_in) };
        let address = Ipv4Addr::from(u32::from_be(address.sin_addr.s_addr));
        if address.octets()[..2] == target.octets()[..2] {
            let index = unsafe { libc::if_nametoindex(entry.ifa_name) };
            found = (index != 0).then_some(index);
        }
    }
    unsafe { libc::freeifaddrs(list) };
    found
}

fn bind_to_interface(fd: c_int, index: u32) -> io::Result<()> {
    #[cfg(target_vendor = "apple")]
    let (level, option) = (libc::IPPROTO_IP, libc::IP_BOUND_IF);
    #[cfg(not(target_vendor = "apple"))]
    let (level, option) = (libc::SOL_SOCKET, libc::SO_BINDTOIFINDEX);
    let rc = unsafe {
        libc::setsockopt(
            fd,
            level,
            option,
            (&raw const index).cast(),
            size_of::<u32>() as libc::socklen_t,
        )
    };
    if rc == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
}

async fn connect_bound(addr: SocketAddrV4, index: u32) -> io::Result<TcpStream> {
    let socket = TcpSocket::new_v4()?;
    bind_to_interface(socket.as_raw_fd(), index)?;
    socket.connect(addr.into()).await
}

/// Connects through the tunnel interface if there is one for this address, else (or when that
/// fails) the way iOS would route it.
pub(crate) async fn connect(addr: SocketAddr) -> io::Result<TcpStream> {
    if let SocketAddr::V4(v4) = addr
        && let Some(index) = tunnel_index(*v4.ip())
        && let Ok(Ok(stream)) = timeout(BOUND_TIMEOUT, connect_bound(v4, index)).await
    {
        return Ok(stream);
    }
    TcpStream::connect(addr).await
}

/// Asks the way every connection to the service begins. Nothing is changed on the device.
async fn speaks_rppairing(stream: TcpStream) -> bool {
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "RouteSim");
    matches!(timeout(HANDSHAKE_TIMEOUT, client.attempt_pair_verify()).await, Ok(Ok(_)))
}

async fn check(addr: SocketAddrV4, index: Option<u32>, limit: Duration) -> c_int {
    let connecting = async {
        match index {
            Some(index) => connect_bound(addr, index).await,
            None => TcpStream::connect(addr).await,
        }
    };
    match timeout(limit, connecting).await {
        Err(_) => RS_NET_TIMEOUT,
        Ok(Err(e)) if e.kind() == io::ErrorKind::ConnectionRefused => RS_NET_REFUSED,
        Ok(Err(e)) if e.kind() == io::ErrorKind::TimedOut => RS_NET_TIMEOUT,
        Ok(Err(_)) => RS_NET_FAILED,
        Ok(Ok(stream)) => {
            if speaks_rppairing(stream).await { RS_NET_OK } else { RS_NET_OTHER_SERVICE }
        }
    }
}

/// Tries all ports, many at a time. A port that is closed refuses or (the system limits how
/// many refusals it sends) stays silent; an open one always answers quickly.
async fn scan(ip: Ipv4Addr, first: u16, last: u16, budget: Duration) -> Option<u16> {
    let parallel = raise_file_limit();
    let index = tunnel_index(ip);
    let end = Instant::now() + budget;
    let mut ports = first..=last;
    let mut running = JoinSet::new();
    loop {
        while running.len() < parallel
            && Instant::now() < end
            && let Some(port) = ports.next()
        {
            let addr = SocketAddrV4::new(ip, port);
            running.spawn(async move {
                (check(addr, index, SCAN_CONNECT_TIMEOUT).await == RS_NET_OK).then_some(port)
            });
        }
        match running.join_next().await {
            Some(Ok(Some(port))) => return Some(port),
            Some(_) => {}
            None => return None,
        }
    }
}

/// iOS starts apps with room for 256 open files. Returns how many connections to try at once.
fn raise_file_limit() -> usize {
    let mut limit = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
    unsafe {
        if libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) == 0 && limit.rlim_cur < 1024 {
            limit.rlim_cur = limit.rlim_max.min(1024);
            libc::setrlimit(libc::RLIMIT_NOFILE, &limit);
        }
        if libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) == 0 && limit.rlim_cur >= 1024 {
            return 256;
        }
    }
    100
}

fn parse(ip: *const c_char) -> Option<Ipv4Addr> {
    if ip.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ip) }.to_str().ok()?.parse().ok()
}

/// Ties a TCP socket to the tunnel interface for `ip`. Returns false if there is none.
///
/// # Safety
/// `ip` must be NULL or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_bind(fd: c_int, ip: *const c_char) -> bool {
    parse(ip)
        .and_then(tunnel_index)
        .is_some_and(|index| bind_to_interface(fd, index).is_ok())
}

/// Does the remotepairing service answer at this port? `through_tunnel` = only over the tunnel
/// interface, otherwise the way iOS routes it. 0 = yes, 1 = refused, 2 = no answer,
/// 3 = another service, 4 = other error, 5 = no tunnel interface.
///
/// # Safety
/// `ip` must be NULL or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_check(
    ip: *const c_char,
    port: u16,
    through_tunnel: bool,
    timeout_ms: u64,
) -> c_int {
    let Some(ip) = parse(ip) else {
        return RS_NET_FAILED;
    };
    let index = tunnel_index(ip);
    if through_tunnel && index.is_none() {
        return RS_NET_NO_TUNNEL;
    }
    let index = index.filter(|_| through_tunnel);
    let limit = Duration::from_millis(timeout_ms);
    run_sync_local(async move { check(SocketAddrV4::new(ip, port), index, limit).await })
}

/// Searches `first`...`last` for the remotepairing service. Returns 0 if it was not found.
///
/// # Safety
/// `ip` must be NULL or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_find_port(
    ip: *const c_char,
    first: u16,
    last: u16,
    budget_ms: u64,
) -> u16 {
    let Some(ip) = parse(ip) else {
        return 0;
    };
    let budget = Duration::from_millis(budget_ms);
    run_sync_local(async move { scan(ip, first, last, budget).await }).unwrap_or(0)
}

/// The last steps of tunnel_create_rppairing. Also returns the port that lists the services.
async fn finish(
    client: &mut RemotePairingClient<RpPairingSocket<TcpStream>>,
    mut addr: SocketAddr,
) -> Result<(Tunnel, RsdHandshake, u16), IdeviceError> {
    addr.set_port(client.create_tcp_listener().await?);
    let stream = connect(addr)
        .await
        .map_err(|e| IdeviceError::InternalError(format!("TLS tunnel: {e}")))?;
    let tunnel = connect_tls_psk_tunnel_native(stream, client.encryption_key()).await?;
    let parse = |ip: &str| {
        ip.parse::<IpAddr>().map_err(|e| IdeviceError::InternalError(format!("{e}")))
    };
    let (own, peer) = (parse(&tunnel.info.client_address)?, parse(&tunnel.info.server_address)?);
    let (mtu, port) = (tunnel.info.mtu as usize, tunnel.info.server_rsd_port);
    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), own, peer);
    adapter.set_mss(mtu.clamp(1280, 8192) - 60);
    let mut tunnel = adapter.to_async_handle();
    let handshake = services(&mut tunnel, port).await?;
    Ok((tunnel, handshake, port))
}

async fn services(tunnel: &mut Tunnel, port: u16) -> Result<RsdHandshake, IdeviceError> {
    let stream = tunnel
        .connect(port)
        .await
        .map_err(|e| IdeviceError::InternalError(format!("list of services: {e}")))?;
    RsdHandshake::new(stream).await
}

/// Asks again which services there are. A developer disk image brings new ones, and a second
/// tunnel may be impossible to open (mobile data).
///
/// # Safety
/// The handles must be valid and not used by another thread meanwhile.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_refresh_services(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    port: u16,
    timeout_ms: u64,
) -> *mut IdeviceFfiError {
    let (adapter, handshake) = unsafe { (&mut (*adapter).0, &mut (*handshake).0) };
    let result = run_sync_local(async move {
        timeout(Duration::from_millis(timeout_ms), services(adapter, port))
            .await
            .unwrap_or(Err(IdeviceError::Timeout))
    });
    match result {
        Ok(new) => {
            *handshake = new;
            std::ptr::null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}

/// Like tunnel_create_rppairing, but the whole conversation has a time limit, and it never
/// falls back to pairing anew (which would ask the user for a code).
///
/// # Safety
/// The strings must be NUL-terminated, `pairing_file` a valid handle (it is borrowed), and the
/// outputs valid pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_tunnel(
    ip: *const c_char,
    port: u16,
    hostname: *const c_char,
    pairing_file: *mut RpPairingFileHandle,
    timeout_ms: u64,
    out_adapter: *mut *mut AdapterHandle,
    out_handshake: *mut *mut RsdHandshakeHandle,
    out_services_port: *mut u16,
) -> *mut IdeviceFfiError {
    let Some(ip) = parse(ip) else {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    };
    if hostname.is_null()
        || pairing_file.is_null()
        || out_adapter.is_null()
        || out_handshake.is_null()
        || out_services_port.is_null()
    {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let host = unsafe { CStr::from_ptr(hostname) }.to_string_lossy().into_owned();
    let pairing = unsafe { &mut (*pairing_file).0 };
    let addr = SocketAddr::from((ip, port));
    let result = run_sync_local(async {
        let opening = async {
            let stream = connect(addr)
                .await
                .map_err(|e| IdeviceError::InternalError(format!("connect: {e}")))?;
            let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), &host);
            client.attempt_pair_verify().await?;
            client.validate_pairing(pairing).await?;
            finish(&mut client, addr).await
        };
        // On the heap: it is large.
        timeout(Duration::from_millis(timeout_ms), Box::pin(opening))
            .await
            .unwrap_or(Err(IdeviceError::Timeout))
    });
    match result {
        Ok((adapter, handshake, port)) => {
            unsafe { *out_services_port = port };
            write_result(adapter, handshake, out_adapter, out_handshake);
            std::ptr::null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}

/// A second pair of handles for the same tunnel, so another thread can use it. Each pair is
/// freed on its own; the tunnel closes with the last one.
///
/// # Safety
/// All pointers must be valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_share_tunnel(
    adapter: *const AdapterHandle,
    handshake: *const RsdHandshakeHandle,
    out_adapter: *mut *mut AdapterHandle,
    out_handshake: *mut *mut RsdHandshakeHandle,
) {
    unsafe { write_result((*adapter).0.clone(), (*handshake).0.clone(), out_adapter, out_handshake) }
}

/// Does the iPhone still answer through this tunnel? A service that refuses counts as an answer.
/// 1 = yes, 0 = silence so far, -1 = the tunnel is broken. Silence can end again, and over
/// mobile data there may be no second tunnel, so the two must not be mixed up.
///
/// # Safety
/// The handles must be valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_tunnel_alive(
    adapter: *const AdapterHandle,
    handshake: *const RsdHandshakeHandle,
    timeout_ms: u64,
) -> i32 {
    let mut adapter = unsafe { (*adapter).0.clone() };
    let services = unsafe { &(*handshake).0.services };
    let Some(port) = services
        .get("com.apple.mobile.heartbeat.shim.remote")
        .or_else(|| services.values().next())
        .map(|s| s.port)
    else {
        return -1;
    };
    run_sync_local(async move {
        let asking = async {
            loop {
                match adapter.connect(port).await {
                    Ok(_) => return 1,
                    Err(e) => match e.kind() {
                        io::ErrorKind::ConnectionRefused | io::ErrorKind::ConnectionReset => {
                            return 1;
                        }
                        io::ErrorKind::TimedOut => {}
                        _ => return -1,
                    },
                }
            }
        };
        timeout(Duration::from_millis(timeout_ms), asking)
            .await
            .unwrap_or(0)
    })
}

/// heartbeat_connect_rsd with a time limit.
///
/// # Safety
/// All pointers must be valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_heartbeat(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    timeout_ms: u64,
    out: *mut *mut HeartbeatClientHandle,
) -> *mut IdeviceFfiError {
    let (adapter, handshake) = unsafe { (&mut (*adapter).0, &mut (*handshake).0) };
    let result = run_sync_local(async move {
        let connecting = HeartbeatClient::connect_rsd(adapter, handshake);
        timeout(Duration::from_millis(timeout_ms), connecting)
            .await
            .unwrap_or(Err(IdeviceError::Timeout))
    });
    match result {
        Ok(client) => {
            unsafe { *out = Box::into_raw(Box::new(HeartbeatClientHandle(client))) };
            std::ptr::null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}

/// The number of mounted developer disk images, with a time limit.
///
/// # Safety
/// All pointers must be valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_count_images(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    timeout_ms: u64,
    out: *mut usize,
) -> *mut IdeviceFfiError {
    let (adapter, handshake) = unsafe { (&mut (*adapter).0, &mut (*handshake).0) };
    let result = run_sync_local(async move {
        let counting = async {
            let mut mounter = ImageMounter::connect_rsd(adapter, handshake).await?;
            Ok(mounter.copy_devices().await?.len())
        };
        timeout(Duration::from_millis(timeout_ms), counting)
            .await
            .unwrap_or(Err(IdeviceError::Timeout))
    });
    match result {
        Ok(count) => {
            unsafe { *out = count };
            std::ptr::null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}

/// Mounts the personalized developer disk image, with a time limit: when Apple's server hangs,
/// only this fails and not the whole connection.
///
/// # Safety
/// All pointers must be valid and have the given lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_mount_image(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    image: *const u8,
    image_len: usize,
    trust_cache: *const u8,
    trust_cache_len: usize,
    build_manifest: *const u8,
    build_manifest_len: usize,
    timeout_ms: u64,
) -> *mut IdeviceFfiError {
    let (adapter, handshake) = unsafe { (&mut (*adapter).0, &mut (*handshake).0) };
    let (image, trust_cache, manifest) = unsafe {
        (
            std::slice::from_raw_parts(image, image_len).to_vec(),
            std::slice::from_raw_parts(trust_cache, trust_cache_len).to_vec(),
            std::slice::from_raw_parts(build_manifest, build_manifest_len),
        )
    };
    let result = run_sync_local(async move {
        let mounting = async {
            let mut lockdown = LockdownClient::connect_rsd(adapter, handshake).await?;
            let chip_id = lockdown
                .get_value(Some("UniqueChipID"), None)
                .await?
                .as_unsigned_integer()
                .ok_or_else(|| IdeviceError::InternalError("no chip id".into()))?;
            drop(lockdown);
            let mut mounter = ImageMounter::connect_rsd(adapter, handshake).await?;
            mounter
                .mount_personalized_rsd(
                    adapter, handshake, image, trust_cache, manifest, None, chip_id,
                )
                .await
        };
        timeout(Duration::from_millis(timeout_ms), Box::pin(mounting))
            .await
            .unwrap_or(Err(IdeviceError::Timeout))
    });
    match result {
        Ok(()) => std::ptr::null_mut(),
        Err(e) => ffi_err!(e),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_panic_does_not_end_the_process() {
        let (done, finished) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            contain(|| panic!("expected in this test"));
            let _ = done.send(());
        });
        assert!(finished.recv_timeout(Duration::from_millis(300)).is_err());
        assert_eq!(contain(|| 7), 7);
    }

    #[test]
    fn there_is_more_stack_than_ios_gives_a_thread() {
        let small = std::thread::Builder::new().stack_size(512 * 1024);
        let sum = small.spawn(|| {
            let mut own = 1u8; // borrowed across the thread
            roomy(|| {
                let big = std::hint::black_box([1u8; 2 << 20]);
                own += big[7];
            });
            own
        });
        assert_eq!(sum.unwrap().join().unwrap(), 2);
    }
}
