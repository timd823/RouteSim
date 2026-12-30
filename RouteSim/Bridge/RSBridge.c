// RouteSim - small C layer over the idevice FFI. See RSBridge.h.

#include "RSBridge.h"
#include "idevice.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <sys/socket.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct RSSession {
    AdapterHandle *adapter;
    RsdHandshakeHandle *handshake;
    RemoteServerHandle *remote_server;
    LocationSimulationHandle *location;
};

struct RSHeartbeat {
    HeartbeatClientHandle *client;
};

static pthread_once_t rs_init_once = PTHREAD_ONCE_INIT;

static void rs_init_logger(void) {
    idevice_init_logger(Warn, Disabled, NULL);
}

void rs_bridge_init(uint64_t timeout_seconds) {
    pthread_once(&rs_init_once, rs_init_logger);
    idevice_set_global_timeout(timeout_seconds > 0 ? timeout_seconds : 10);
}

static void rs_write_err(char *err, size_t err_len, const char *step, const char *msg) {
    if (err == NULL || err_len == 0) {
        return;
    }
    snprintf(err, err_len, "%s: %s", step, msg ? msg : "unknown error");
}

/// Converts an FFI error into a return code + message and frees it.
static int rs_take_err(IdeviceFfiError *e, char *err, size_t err_len, const char *step) {
    if (e == NULL) {
        return 0;
    }
    int code = e->code != 0 ? e->code : -1;
    char msg[256];
    snprintf(msg, sizeof msg, "%s (code %d)", e->message ? e->message : "error", (int)e->code);
    rs_write_err(err, err_len, step, msg);
    idevice_error_free(e);
    return code;
}

/// Quick TCP reachability check. The OS connect timeout can be minutes when the
/// VPN is off; this fails within `timeout_ms` instead.
static int rs_probe(const struct sockaddr_in *addr, int timeout_ms, char *err, size_t err_len) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        rs_write_err(err, err_len, "network", strerror(errno));
        return -1;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
#ifdef SO_NOSIGPIPE
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
    int rc = connect(fd, (const struct sockaddr *)addr, sizeof *addr);
    if (rc != 0 && errno == EINPROGRESS) {
        struct pollfd pfd = {.fd = fd, .events = POLLOUT};
        rc = poll(&pfd, 1, timeout_ms);
        if (rc == 0) {
            close(fd);
            rs_write_err(err, err_len, "network",
                         "device not reachable (timeout) - is LocalDevVPN connected?");
            return -2;
        }
        int so_err = 0;
        socklen_t len = sizeof so_err;
        if (rc < 0 || getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_err, &len) != 0 || so_err != 0) {
            char msg[160];
            snprintf(msg, sizeof msg, "device not reachable (%s) - is LocalDevVPN connected?",
                     strerror(so_err ? so_err : errno));
            close(fd);
            rs_write_err(err, err_len, "network", msg);
            return -3;
        }
    } else if (rc != 0) {
        char msg[160];
        snprintf(msg, sizeof msg, "device not reachable (%s) - is LocalDevVPN connected?",
                 strerror(errno));
        close(fd);
        rs_write_err(err, err_len, "network", msg);
        return -3;
    }
    close(fd);
    return 0;
}

int rs_pairing_check(const uint8_t *pairing, size_t pairing_len, char *err, size_t err_len) {
    if (pairing == NULL || pairing_len == 0) {
        rs_write_err(err, err_len, "pairing file", "empty file");
        return -1;
    }
    IdevicePairingFile *pf = NULL;
    int rc = rs_take_err(idevice_pairing_file_from_bytes(pairing, pairing_len, &pf), err, err_len,
                         "pairing file");
    if (pf != NULL) {
        idevice_pairing_file_free(pf);
    }
    return rc;
}

static int rs_make_provider(const char *ip, const uint8_t *pairing, size_t pairing_len,
                            const char *label, IdeviceProviderHandle **out,
                            char *err, size_t err_len) {
    *out = NULL;
    if (ip == NULL || pairing == NULL || pairing_len == 0) {
        rs_write_err(err, err_len, "setup", "missing IP address or pairing file");
        return -1;
    }

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof addr);
#ifdef __APPLE__
    addr.sin_len = sizeof addr;
#endif
    addr.sin_family = AF_INET;
    addr.sin_port = htons(LOCKDOWN_PORT);
    if (inet_pton(AF_INET, ip, &addr.sin_addr) != 1) {
        rs_write_err(err, err_len, "setup", "invalid IPv4 address");
        return -1;
    }

    IdevicePairingFile *pf = NULL;
    int rc = rs_take_err(idevice_pairing_file_from_bytes(pairing, pairing_len, &pf),
                         err, err_len, "pairing file");
    if (rc != 0) {
        return rc;
    }

    rc = rs_probe(&addr, 4000, err, err_len);
    if (rc != 0) {
        idevice_pairing_file_free(pf);
        return rc;
    }

    // The provider takes ownership of the pairing file, also on failure.
    return rs_take_err(idevice_tcp_provider_new((const idevice_sockaddr *)&addr, pf, label, out),
                       err, err_len, "provider");
}

int rs_session_open(const char *ip, const uint8_t *pairing, size_t pairing_len,
                    RSSession **out, char *err, size_t err_len) {
    if (out == NULL) {
        rs_write_err(err, err_len, "setup", "null output");
        return -1;
    }
    *out = NULL;

    IdeviceProviderHandle *provider = NULL;
    int rc = rs_make_provider(ip, pairing, pairing_len, "RouteSim", &provider, err, err_len);
    if (rc != 0) {
        return rc;
    }

    CoreDeviceProxyHandle *proxy = NULL;
    rc = rs_take_err(core_device_proxy_connect(provider, &proxy), err, err_len,
                     "CoreDeviceProxy (is LocalDevVPN on?)");
    idevice_provider_free(provider);
    if (rc != 0) {
        return rc;
    }

    uint16_t rsd_port = 0;
    rc = rs_take_err(core_device_proxy_get_server_rsd_port(proxy, &rsd_port), err, err_len,
                     "RSD port");
    if (rc != 0) {
        core_device_proxy_free(proxy);
        return rc;
    }

    RSSession *s = calloc(1, sizeof *s);
    if (s == NULL) {
        core_device_proxy_free(proxy);
        rs_write_err(err, err_len, "setup", "out of memory");
        return -1;
    }

    // Consumes the proxy.
    rc = rs_take_err(core_device_proxy_create_tcp_adapter(proxy, &s->adapter), err, err_len,
                     "tunnel");
    if (rc != 0) {
        free(s);
        return rc;
    }

    ReadWriteOpaque *stream = NULL;
    rc = rs_take_err(adapter_connect(s->adapter, rsd_port, &stream), err, err_len, "RSD connect");
    if (rc != 0) {
        rs_session_close(s);
        return rc;
    }

    // Consumes the stream.
    rc = rs_take_err(rsd_handshake_new(stream, &s->handshake), err, err_len, "RSD handshake");
    if (rc != 0) {
        rs_session_close(s);
        return rc;
    }

    rc = rs_take_err(remote_server_connect_rsd(s->adapter, s->handshake, &s->remote_server),
                     err, err_len, "DVT (developer disk image mounted? Developer Mode on?)");
    if (rc != 0) {
        rs_session_close(s);
        return rc;
    }

    rc = rs_take_err(location_simulation_new(s->remote_server, &s->location), err, err_len,
                     "location service");
    if (rc != 0) {
        rs_session_close(s);
        return rc;
    }

    *out = s;
    return 0;
}

int rs_session_set_location(RSSession *s, double latitude, double longitude,
                            char *err, size_t err_len) {
    if (s == NULL || s->location == NULL) {
        rs_write_err(err, err_len, "set location", "not connected");
        return -1;
    }
    return rs_take_err(location_simulation_set(s->location, latitude, longitude), err, err_len,
                       "set location");
}

int rs_session_clear_location(RSSession *s, char *err, size_t err_len) {
    if (s == NULL || s->location == NULL) {
        rs_write_err(err, err_len, "clear location", "not connected");
        return -1;
    }
    return rs_take_err(location_simulation_clear(s->location), err, err_len, "clear location");
}

void rs_session_close(RSSession *s) {
    if (s == NULL) {
        return;
    }
    // The location client borrows the remote server, which borrows the tunnel.
    if (s->location) location_simulation_free(s->location);
    if (s->remote_server) remote_server_free(s->remote_server);
    if (s->handshake) rsd_handshake_free(s->handshake);
    if (s->adapter) adapter_free(s->adapter);
    free(s);
}

int rs_ddi_status(const char *ip, const uint8_t *pairing, size_t pairing_len,
                  int *mounted, char *err, size_t err_len) {
    if (mounted == NULL) {
        rs_write_err(err, err_len, "setup", "null output");
        return -1;
    }
    *mounted = 0;

    IdeviceProviderHandle *provider = NULL;
    int rc = rs_make_provider(ip, pairing, pairing_len, "RouteSim", &provider, err, err_len);
    if (rc != 0) {
        return rc;
    }

    ImageMounterHandle *mounter = NULL;
    rc = rs_take_err(image_mounter_connect(provider, &mounter), err, err_len,
                     "image mounter (is LocalDevVPN on?)");
    if (rc != 0) {
        idevice_provider_free(provider);
        return rc;
    }

    plist_t *devices = NULL;
    size_t count = 0;
    rc = rs_take_err(image_mounter_copy_devices(mounter, &devices, &count), err, err_len,
                     "list images");
    if (rc == 0) {
        *mounted = count > 0 ? 1 : 0;
        if (devices != NULL) {
            idevice_plist_array_free(devices, count);
        }
    }

    image_mounter_free(mounter);
    idevice_provider_free(provider);
    return rc;
}

int rs_ddi_mount(const char *ip, const uint8_t *pairing, size_t pairing_len,
                 const uint8_t *image, size_t image_len,
                 const uint8_t *trust_cache, size_t trust_cache_len,
                 const uint8_t *build_manifest, size_t build_manifest_len,
                 char *err, size_t err_len) {
    if (image == NULL || trust_cache == NULL || build_manifest == NULL) {
        rs_write_err(err, err_len, "mount", "missing image files");
        return -1;
    }

    IdeviceProviderHandle *provider = NULL;
    int rc = rs_make_provider(ip, pairing, pairing_len, "RouteSim", &provider, err, err_len);
    if (rc != 0) {
        return rc;
    }

    LockdowndClientHandle *lockdown = NULL;
    rc = rs_take_err(lockdownd_connect(provider, &lockdown), err, err_len,
                     "lockdown (is LocalDevVPN on?)");
    if (rc != 0) {
        idevice_provider_free(provider);
        return rc;
    }

    IdevicePairingFile *pf = NULL;
    rc = rs_take_err(idevice_pairing_file_from_bytes(pairing, pairing_len, &pf), err, err_len,
                     "pairing file");
    if (rc == 0) {
        rc = rs_take_err(lockdownd_start_session(lockdown, pf), err, err_len, "lockdown session");
        idevice_pairing_file_free(pf);
    }

    uint64_t chip_id = 0;
    if (rc == 0) {
        plist_t value = NULL;
        rc = rs_take_err(lockdownd_get_value(lockdown, "UniqueChipID", NULL, &value), err,
                         err_len, "UniqueChipID");
        if (rc == 0 && value != NULL) {
            plist_get_uint_val(value, &chip_id);
            plist_free(value);
        }
        if (rc == 0 && chip_id == 0) {
            rs_write_err(err, err_len, "UniqueChipID", "device returned no chip id");
            rc = -1;
        }
    }
    lockdownd_client_free(lockdown);

    if (rc == 0) {
        ImageMounterHandle *mounter = NULL;
        rc = rs_take_err(image_mounter_connect(provider, &mounter), err, err_len, "image mounter");
        if (rc == 0) {
            rc = rs_take_err(image_mounter_mount_personalized(mounter, provider, image, image_len,
                                                              trust_cache, trust_cache_len,
                                                              build_manifest, build_manifest_len,
                                                              NULL, chip_id),
                             err, err_len, "mount developer disk image");
            image_mounter_free(mounter);
        }
    }

    idevice_provider_free(provider);
    return rc;
}

int rs_heartbeat_open(const char *ip, const uint8_t *pairing, size_t pairing_len,
                      RSHeartbeat **out, char *err, size_t err_len) {
    if (out == NULL) {
        rs_write_err(err, err_len, "setup", "null output");
        return -1;
    }
    *out = NULL;

    IdeviceProviderHandle *provider = NULL;
    int rc = rs_make_provider(ip, pairing, pairing_len, "RouteSim-Heartbeat", &provider, err,
                              err_len);
    if (rc != 0) {
        return rc;
    }

    RSHeartbeat *hb = calloc(1, sizeof *hb);
    if (hb == NULL) {
        idevice_provider_free(provider);
        rs_write_err(err, err_len, "setup", "out of memory");
        return -1;
    }

    rc = rs_take_err(heartbeat_connect(provider, &hb->client), err, err_len, "heartbeat");
    idevice_provider_free(provider);
    if (rc != 0) {
        free(hb);
        return rc;
    }

    *out = hb;
    return 0;
}

int rs_heartbeat_tick(RSHeartbeat *hb, uint64_t *interval, char *err, size_t err_len) {
    if (hb == NULL || hb->client == NULL || interval == NULL) {
        rs_write_err(err, err_len, "heartbeat", "not connected");
        return -1;
    }
    uint64_t next = *interval;
    // Give the device some slack beyond the interval it asked for.
    int rc = rs_take_err(heartbeat_get_marco(hb->client, *interval + 10, &next), err, err_len,
                         "heartbeat marco");
    if (rc != 0) {
        return rc;
    }
    *interval = next > 0 ? next : 15;
    return rs_take_err(heartbeat_send_polo(hb->client), err, err_len, "heartbeat polo");
}

void rs_heartbeat_close(RSHeartbeat *hb) {
    if (hb == NULL) {
        return;
    }
    if (hb->client) heartbeat_client_free(hb->client);
    free(hb);
}
