// RouteSim - small C layer over the idevice FFI.
//
// Every function returns 0 on success. On failure it returns a non-zero code
// and writes a NUL-terminated message into `err` (if `err` is not NULL).
// The functions block; call them from a background queue, never the main thread.

#ifndef RS_BRIDGE_H
#define RS_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RSSession RSSession;
typedef struct RSHeartbeat RSHeartbeat;

/// Initialises logging and the network timeout once. Safe to call repeatedly.
void rs_bridge_init(uint64_t timeout_seconds);

/// Fallback port of the remotepairing service when Bonjour finds nothing.
#define RS_RP_DEFAULT_PORT 49152

#define RS_PORT_OK 0
#define RS_PORT_REFUSED 1
#define RS_PORT_TIMEOUT 2
#define RS_PORT_OTHER_SERVICE 3
#define RS_PORT_FAILED 4
#define RS_PORT_NO_TUNNEL 5

/// Does the remotepairing service answer at this port? Returns one of RS_PORT_*.
/// `through_tunnel` != 0 only uses the VPN interface, 0 leaves the way to iOS.
int rs_port_check(const char *ip, uint16_t port, int through_tunnel, unsigned timeout_ms);

/// Searches first...last for the remotepairing service, for when Bonjour does not know it.
/// Returns 0 when it was not found within `budget_ms`.
uint16_t rs_port_find(const char *ip, uint16_t first, uint16_t last, unsigned budget_ms);

/// Parses the result of rs_pair_host_run (a RemotePairing property list) with idevice
/// without connecting. 0 = accepted.
int rs_pairing_check(const uint8_t *pairing, size_t pairing_len, char *err, size_t err_len);

/// Opens a tunnel to the device at `ip` (e.g. "10.7.0.1" with LocalDevVPN). The location
/// services are connected when they are first used. `rp_port` is the port of the
/// iPhone's remotepairing service (0 = RS_RP_DEFAULT_PORT).
int rs_session_open(const char *ip, uint16_t rp_port, const uint8_t *pairing, size_t pairing_len,
                    RSSession **out, char *err, size_t err_len);

/// The iPhone has no service that takes a speed (iOS before 27, or an old disk image).
#define RS_ERR_NO_MOTION (-30)
/// The tunnel itself is gone, a new session is needed.
#define RS_ERR_TUNNEL (-31)
/// This request was not answered, but the tunnel works and the location stays as it was.
/// Just ask again.
#define RS_ERR_NO_ANSWER (-32)
/// Nothing comes through the tunnel at the moment, but it is not broken and a new one cannot be
/// opened (mobile data). Keep it and ask again.
#define RS_ERR_SILENT (-33)

/// Moves the device along `count` >= 2 points (latitude, longitude, ...) at `speed` m/s, so
/// that apps also see speed and direction. `step` = metres between two updates. The device
/// stays at the last point, so send the next piece before it gets there.
int rs_session_play(RSSession *session, const double *coordinates, size_t count, double speed,
                    double step, char *err, size_t err_len);

/// Sets a fixed location. Apps see no speed. `lasting` != 0 prefers the CoreDevice service:
/// iOS keeps what it was told there without an open connection to the service, while the plain
/// one belongs to its connection. Falls back to the plain service by itself.
int rs_session_set_location(RSSession *session, double latitude, double longitude, int lasting,
                            char *err, size_t err_len);

int rs_session_clear_location(RSSession *session, char *err, size_t err_len);

/// Frees all handles. Does not clear the simulated location by itself.
void rs_session_close(RSSession *session);

/// The location is held by the service that keeps it without an open connection.
int rs_session_is_lasting(const RSSession *session);

/// Is the tunnel of this session still worth keeping?
int rs_session_alive(RSSession *session);

/// Closes the location services but keeps the tunnel; they open again when needed.
void rs_session_reset_services(RSSession *session);

/// Sets *mounted to 1 when a developer disk image is mounted, otherwise 0.
int rs_session_image_mounted(RSSession *session, int *mounted, char *err, size_t err_len);

/// Mounts a personalized developer disk image (iOS 17+).
int rs_session_mount_image(RSSession *session, const uint8_t *image, size_t image_len,
                           const uint8_t *trust_cache, size_t trust_cache_len,
                           const uint8_t *build_manifest, size_t build_manifest_len, char *err,
                           size_t err_len);

/// Heartbeat that keeps the network pairing session alive. It runs in the tunnel of the
/// session, so it needs no second connection to the iPhone. This call returns at once, the
/// first tick connects. Independent of the session afterwards: may be used on another thread
/// and closed in any order.
int rs_session_heartbeat(RSSession *session, RSHeartbeat **out, char *err, size_t err_len);

/// Waits for one "marco" from the device and answers with "polo".
/// `interval` is in/out: pass the last interval (start with 15).
int rs_heartbeat_tick(RSHeartbeat *heartbeat, uint64_t *interval, char *err, size_t err_len);

void rs_heartbeat_close(RSHeartbeat *heartbeat);

// MARK: Pairing by code (iOS 27+)
//
// The iPhone itself starts the pairing: RouteSim advertises a "pairable host" via
// Bonjour (done by the caller), the user taps it in Settings > Privacy & Security >
// Developer Mode, iOS connects to our listener and asks for the code we generated.

typedef struct RSPairHost RSPairHost;

/// Something connected and the pairing conversation starts. detail = peer address.
#define RS_PAIR_EVENT_CONNECTED 1
/// Show this code to the user. detail = 6 digits.
#define RS_PAIR_EVENT_CODE 2
/// The code typed on the iPhone was wrong; still listening, the next try gets a new code.
#define RS_PAIR_EVENT_WRONG_CODE 3
/// This attempt ended early (cancelled on the iPhone, connection lost); still listening.
#define RS_PAIR_EVENT_ATTEMPT_FAILED 4
/// Another device tried to pair and was turned away. detail = its address.
#define RS_PAIR_EVENT_FOREIGN 5

/// Called on the thread that runs rs_pair_host_run. `detail` is only valid during the call.
typedef void (*rs_pair_event_cb)(int event, const char *detail, void *context);

#define RS_PAIR_ERR_CANCELLED (-20)
#define RS_PAIR_ERR_TIMEOUT (-21)
#define RS_PAIR_ERR_TOO_MANY_CODES (-22)

/// Creates a fresh host identity called `name` and a TCP listener on a free port.
/// `device_ip` (may be NULL) is an extra address that counts as "this iPhone", because
/// LocalDevVPN mirrors the phone under that address.
int rs_pair_host_create(const char *name, const char *device_ip, RSPairHost **out, char *err,
                        size_t err_len);

uint16_t rs_pair_host_port(const RSPairHost *host);
/// Bonjour instance name to advertise as _remotepairing-pairable-host._tcp.
const char *rs_pair_host_service_id(const RSPairHost *host);
/// TXT record as an XML property list (string values). Owned by the host.
const uint8_t *rs_pair_host_txt(const RSPairHost *host, size_t *len);

/// Waits for this iPhone and pairs with it. Blocks until it succeeded, was cancelled or
/// `total_seconds` passed. Failed attempts are reported as events and do not end the wait.
/// `code_seconds` limits how long one attempt may take once the code is shown.
/// On success *pairing receives the pairing data (free with rs_pair_data_free) and
/// `device_name` the iPhone's name.
int rs_pair_host_run(RSPairHost *host, unsigned total_seconds, unsigned code_seconds,
                     rs_pair_event_cb callback, void *context, uint8_t **pairing,
                     size_t *pairing_len, char *device_name, size_t device_name_len, char *err,
                     size_t err_len);

/// Ends rs_pair_host_run promptly. Any thread, any time before rs_pair_host_free.
void rs_pair_host_cancel(RSPairHost *host);
/// Must not be called while rs_pair_host_run is still running.
void rs_pair_host_free(RSPairHost *host);
void rs_pair_data_free(uint8_t *data, size_t len);

#ifdef __cplusplus
}
#endif

#endif
