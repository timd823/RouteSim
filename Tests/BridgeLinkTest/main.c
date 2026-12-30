// Links the bridge against a native idevice-ffi build and runs the error paths
// that need no device. Used by scripts/test-bridge-linux.sh.
#include "RSBridge.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { printf("FAIL: %s\n", msg); failures++; } else { printf("ok: %s\n", msg); } } while (0)

int main(void) {
    rs_bridge_init(2);
    char err[512] = {0};
    RSSession *s = NULL;

    int rc = rs_session_open("not-an-ip", (const uint8_t *)"x", 1, &s, err, sizeof err);
    CHECK(rc != 0 && s == NULL, "rejects bad pairing/ip");
    printf("   -> %s\n", err);

    rc = rs_session_open("10.7.0.1", NULL, 0, &s, err, sizeof err);
    CHECK(rc != 0 && strstr(err, "missing") != NULL, "rejects missing pairing file");

    rc = rs_session_set_location(NULL, 1, 2, err, sizeof err);
    CHECK(rc != 0, "set without session fails");
    rc = rs_session_clear_location(NULL, err, sizeof err);
    CHECK(rc != 0, "clear without session fails");
    rs_session_close(NULL);
    rs_heartbeat_close(NULL);

    int mounted = 5;
    rc = rs_ddi_status("10.7.0.1", (const uint8_t *)"garbage", 7, &mounted, err, sizeof err);
    CHECK(rc != 0 && mounted == 0, "ddi status fails cleanly on bad pairing");
    printf("   -> %s\n", err);

    uint64_t iv = 15;
    rc = rs_heartbeat_tick(NULL, &iv, err, sizeof err);
    CHECK(rc != 0, "heartbeat without client fails");

    // With a structurally valid pairing file, unreachable devices must fail fast, not hang.
    const char *fake = getenv("RS_FAKE_PAIRING");
    if (fake) {
        FILE *f = fopen(fake, "rb");
        static uint8_t buf[65536];
        size_t n = f ? fread(buf, 1, sizeof buf, f) : 0;
        if (f) fclose(f);
        CHECK(n > 0, "read fake pairing file");
        CHECK(rs_pairing_check(buf, n, err, sizeof err) == 0, "idevice accepts valid pairing file");
        CHECK(rs_pairing_check((const uint8_t *)"garbage", 7, err, sizeof err) != 0, "idevice rejects garbage");
        const char *strfake = getenv("RS_FAKE_PAIRING_STRINGS");
        if (strfake) {
            FILE *g = fopen(strfake, "rb");
            static uint8_t sbuf[65536];
            size_t m = g ? fread(sbuf, 1, sizeof sbuf, g) : 0;
            if (g) fclose(g);
            rc = rs_pairing_check(sbuf, m, err, sizeof err);
            printf("   -> certs as <string>: rc=%d %s\n", rc, rc ? err : "accepted");
        }

        const char *hosts[] = {"127.0.0.1", "10.255.255.1"};
        for (int i = 0; i < 2; i++) {
            time_t t0 = time(NULL);
            s = NULL;
            rc = rs_session_open(hosts[i], buf, n, &s, err, sizeof err);
            long took = (long)(time(NULL) - t0);
            printf("   -> %s after %lds: %s\n", hosts[i], took, err);
            CHECK(rc != 0 && s == NULL, "unreachable device fails");
            CHECK(took <= 6, "fails within 6 s");

            RSHeartbeat *hb = NULL;
            t0 = time(NULL);
            rc = rs_heartbeat_open(hosts[i], buf, n, &hb, err, sizeof err);
            CHECK(rc != 0 && hb == NULL, "heartbeat to unreachable device fails");
            CHECK((long)(time(NULL) - t0) <= 6, "heartbeat fails within 6 s");

            mounted = 7;
            t0 = time(NULL);
            rc = rs_ddi_status(hosts[i], buf, n, &mounted, err, sizeof err);
            CHECK(rc != 0 && mounted == 0, "ddi status to unreachable device fails");
            CHECK((long)(time(NULL) - t0) <= 6, "ddi status fails within 6 s");
        }
    }

    printf(failures ? "BRIDGE TESTS FAILED\n" : "BRIDGE TESTS PASSED\n");
    return failures ? 1 : 0;
}
