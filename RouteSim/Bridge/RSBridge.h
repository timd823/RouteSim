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

#define RS_PAIRING_INVALID 0
/// Classic lockdown pairing record (jitterbugpair, iloader, SideStore).
#define RS_PAIRING_LOCKDOWN 1
/// RemotePairing file (StikDebug on-device pairing: public_key/private_key/identifier).
#define RS_PAIRING_REMOTE 2
/// Fallback port of the remotepairing service when Bonjour finds nothing.
#define RS_RP_DEFAULT_PORT 49152

/// Which kind of pairing file this is (RS_PAIRING_*).
int rs_pairing_kind(const uint8_t *pairing, size_t pairing_len);

/// Parses a pairing file (either kind) with idevice without connecting. 0 = accepted.
int rs_pairing_check(const uint8_t *pairing, size_t pairing_len, char *err, size_t err_len);

/// Opens a tunnel to the device at `ip` (e.g. "10.7.0.1" with LocalDevVPN) and
/// connects to the DVT location simulation service. Lockdown pairing files use
/// CoreDeviceProxy on port 62078; remote pairing files use the remotepairing
/// service on `rp_port` (0 = RS_RP_DEFAULT_PORT). The same applies below.
int rs_session_open(const char *ip, uint16_t rp_port, const uint8_t *pairing, size_t pairing_len,
                    RSSession **out, char *err, size_t err_len);

int rs_session_set_location(RSSession *session, double latitude, double longitude,
                            char *err, size_t err_len);

int rs_session_clear_location(RSSession *session, char *err, size_t err_len);

/// Frees all handles. Does not clear the simulated location by itself.
void rs_session_close(RSSession *session);

/// Sets *mounted to 1 when a developer disk image is mounted, otherwise 0.
int rs_ddi_status(const char *ip, uint16_t rp_port, const uint8_t *pairing, size_t pairing_len,
                  int *mounted, char *err, size_t err_len);

/// Mounts a personalized developer disk image (iOS 17+).
int rs_ddi_mount(const char *ip, uint16_t rp_port, const uint8_t *pairing, size_t pairing_len,
                 const uint8_t *image, size_t image_len,
                 const uint8_t *trust_cache, size_t trust_cache_len,
                 const uint8_t *build_manifest, size_t build_manifest_len,
                 char *err, size_t err_len);

/// Lockdown heartbeat that keeps the network pairing session alive.
int rs_heartbeat_open(const char *ip, uint16_t rp_port, const uint8_t *pairing, size_t pairing_len,
                      RSHeartbeat **out, char *err, size_t err_len);

/// Waits for one "marco" from the device and answers with "polo".
/// `interval` is in/out: pass the last interval (start with 15).
int rs_heartbeat_tick(RSHeartbeat *heartbeat, uint64_t *interval, char *err, size_t err_len);

void rs_heartbeat_close(RSHeartbeat *heartbeat);

#ifdef __cplusplus
}
#endif

#endif
