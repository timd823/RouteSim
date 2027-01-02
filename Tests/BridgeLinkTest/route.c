// The situation on an iPhone without Wi-Fi: the VPN is up, but the system sends connections to
// 10.7.0.1 out over mobile data. scripts/test-mobile-route.sh builds the network for it.
#include "RSBridge.h"
#include "idevice.h"
#include <arpa/inet.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { printf("FAIL: %s\n", msg); failures++; } else { printf("ok: %s\n", msg); } } while (0)

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

int main(void) {
    const char *ip = "10.7.0.1";
    const unsigned short service = 52107, other = 50000;
    rs_bridge_init(10);
    CHECK(rs_port_check(ip, service, 0, 1000) != RS_PORT_OK, "normal routing misses the device");
    CHECK(rs_port_check(ip, service, 1, 1000) == RS_PORT_OK, "the tunnel interface reaches it");
    CHECK(rs_port_check(ip, 49152, 1, 1000) == RS_PORT_REFUSED, "a closed port is recognised");
    CHECK(rs_port_check(ip, other, 1, 1000) == RS_PORT_OTHER_SERVICE, "another service is not taken for it");
    CHECK(rs_port_check("192.168.9.9", service, 1, 1000) == RS_PORT_NO_TUNNEL, "no tunnel for other networks");
    CHECK(rs_port_check("nonsense", service, 1, 1000) == RS_PORT_FAILED, "a bad address fails cleanly");

    double t0 = now();
    unsigned short found = rs_port_find(ip, 49152, 65535, 45000);
    printf("   -> found %u after %.1f s\n", found, now() - t0);
    CHECK(found == service, "the search finds the port");
    t0 = now();
    CHECK(rs_port_find(ip, 53000, 65535, 45000) == 0, "the search ends when there is nothing");
    printf("   -> after %.1f s\n", now() - t0);

    // The whole connection gets as far as the service, which then does not know the pairing.
    // Before, it already ended with "device not reachable".
    char err[256] = "";
    RSSession *session = NULL;
    RpPairingFileHandle *rp = NULL;
    uint8_t *pairing = NULL;
    uintptr_t len = 0;
    CHECK(rp_pairing_file_generate("RouteSimTest", &rp) == NULL &&
          rp_pairing_file_to_bytes(rp, &pairing, &len) == NULL, "generate rp pairing file");
    rp_pairing_file_free(rp);
    int rc = rs_session_open(ip, service, pairing, len, &session, err, sizeof err);
    printf("   -> %s\n", err);
    CHECK(rc != 0 && strstr(err, "not reachable") == NULL && strstr(err, "pairing:") == NULL,
          "a connection goes through the tunnel interface");
    idevice_data_free(pairing, len);
    printf(failures ? "ROUTE TESTS FAILED\n" : "ROUTE TESTS PASSED\n");
    return failures ? 1 : 0;
}
