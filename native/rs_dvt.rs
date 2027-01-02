//! RouteSim's addition to idevice-ffi: the plain location service (DVT) with a time limit on
//! every request. Without one, a single lost answer blocks the caller for good, and the only
//! way out is a new tunnel, which may not be possible on mobile data.
//!
//! scripts/build-idevice.sh copies this file into the ffi crate.

use std::{future::Future, ptr::null_mut, time::Duration};

use idevice::{
    IdeviceError, RsdService,
    dvt::{location_simulation::LocationSimulationClient, remote_server::RemoteServerClient},
};
use tokio::time::timeout;

use crate::{
    IdeviceFfiError,
    core_device_proxy::AdapterHandle,
    dvt::{location_simulation::LocationSimulationHandle, remote_server::RemoteServerHandle},
    ffi_err,
    rsd::RsdHandshakeHandle,
    run_sync_local,
};

fn limited<T: 'static>(
    timeout_ms: u64,
    work: impl Future<Output = Result<T, IdeviceError>>,
) -> Result<T, IdeviceError> {
    run_sync_local(async move {
        timeout(Duration::from_millis(timeout_ms), work)
            .await
            .unwrap_or(Err(IdeviceError::Timeout))
    })
}

/// Opens the service inside an existing tunnel.
///
/// # Safety
/// `adapter` and `handshake` must be valid handles, the outputs valid pointers. Free
/// `out_location` before `out_server`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_dvt_open(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    timeout_ms: u64,
    out_server: *mut *mut RemoteServerHandle,
    out_location: *mut *mut LocationSimulationHandle<'static>,
) -> *mut IdeviceFfiError {
    if adapter.is_null() || handshake.is_null() || out_server.is_null() || out_location.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let adapter = unsafe { &mut (*adapter).0 };
    let handshake = unsafe { &mut (*handshake).0 };
    let server = limited(timeout_ms, async {
        let mut server = RemoteServerClient::connect_rsd(adapter, handshake).await?;
        // The device introduces itself first.
        server.read_message(0).await?;
        Ok(server)
    });
    let server = match server {
        Ok(server) => Box::into_raw(Box::new(RemoteServerHandle(server))),
        Err(e) => return ffi_err!(e),
    };
    let client = unsafe { &mut (*server).0 };
    match limited(timeout_ms, LocationSimulationClient::new(client)) {
        Ok(location) => {
            unsafe {
                *out_server = server;
                *out_location = Box::into_raw(Box::new(LocationSimulationHandle(location)));
            }
            null_mut()
        }
        Err(e) => {
            drop(unsafe { Box::from_raw(server) });
            ffi_err!(e)
        }
    }
}

/// Sets a fixed location. After an error the service has to be opened again.
///
/// # Safety
/// `location` must be a valid handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_dvt_set(
    location: *mut LocationSimulationHandle<'static>,
    latitude: f64,
    longitude: f64,
    timeout_ms: u64,
) -> *mut IdeviceFfiError {
    if location.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let client = unsafe { &mut (*location).0 };
    match limited(timeout_ms, client.set(latitude, longitude)) {
        Ok(()) => null_mut(),
        Err(e) => ffi_err!(e),
    }
}

/// Ends the simulation of this service.
///
/// # Safety
/// `location` must be a valid handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_dvt_clear(
    location: *mut LocationSimulationHandle<'static>,
    timeout_ms: u64,
) -> *mut IdeviceFfiError {
    if location.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let client = unsafe { &mut (*location).0 };
    match limited(timeout_ms, client.clear()) {
        Ok(()) => null_mut(),
        Err(e) => ffi_err!(e),
    }
}
