// Links the bridge against a native idevice-ffi build and runs the error paths
// that need no device. Used by scripts/test-bridge-linux.sh.
#include "RSBridge.h"
#include "idevice.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <arpa/inet.h>
#include <pthread.h>
#include <sys/socket.h>
#include <unistd.h>

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { printf("FAIL: %s\n", msg); failures++; } else { printf("ok: %s\n", msg); } } while (0)

// MARK: Pairing by code

static struct {
    int connected, codes, wrong, failed, foreign;
    char last_code[16];
} ev;

static void on_event(int event, const char *detail, void *context) {
    (void)context;
    printf("   event %d: %s\n", event, event == RS_PAIR_EVENT_CODE ? "code" : detail);
    switch (event) {
    case RS_PAIR_EVENT_CONNECTED: ev.connected++; break;
    case RS_PAIR_EVENT_WRONG_CODE: ev.wrong++; break;
    case RS_PAIR_EVENT_ATTEMPT_FAILED: ev.failed++; break;
    case RS_PAIR_EVENT_FOREIGN: ev.foreign++; break;
    case RS_PAIR_EVENT_CODE: {
        ev.codes++;
        snprintf(ev.last_code, sizeof ev.last_code, "%s", detail);
        FILE *f = fopen(getenv("RS_CODE_FILE"), "w");
        if (f) { fputs(detail, f); fclose(f); }
        break;
    }
    }
}

typedef struct {
    RSPairHost *host;
    unsigned total, code;
    int rc;
    uint8_t *file;
    size_t file_len;
    char name[64], err[256];
} PairRun;

static void *pair_thread(void *arg) {
    PairRun *r = arg;
    r->rc = rs_pair_host_run(r->host, r->total, r->code, on_event, NULL, &r->file, &r->file_len,
                             r->name, sizeof r->name, r->err, sizeof r->err);
    return NULL;
}

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static int simulate(const RSPairHost *host, const char *mode) {
    char cmd[1024];
    unlink(getenv("RS_CODE_FILE"));
    snprintf(cmd, sizeof cmd, "'%s' %d '%s' %s", getenv("RS_PAIR_SIM"), rs_pair_host_port(host),
             getenv("RS_CODE_FILE"), mode);
    return system(cmd);
}

static int connect_silently(const RSPairHost *host) {
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(rs_pair_host_port(host))};
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    return connect(fd, (struct sockaddr *)&a, sizeof a) == 0 ? fd : -1;
}

static void test_pairing_by_code(void) {
    char err[256] = "";
    RSPairHost *host = NULL;
    CHECK(rs_pair_host_create(NULL, NULL, &host, err, sizeof err) != 0 && host == NULL, "pair: name is required");
    rs_pair_host_cancel(NULL);
    rs_pair_host_free(NULL);
    rs_pair_data_free(NULL, 0);

    CHECK(rs_pair_host_create("RouteSim", "10.7.0.1", &host, err, sizeof err) == 0 && host, "pair: host created");
    if (!host) { printf("   -> %s\n", err); return; }
    size_t txt_len = 0;
    const char *txt = (const char *)rs_pair_host_txt(host, &txt_len);
    char *copy = calloc(1, txt_len + 1);
    memcpy(copy, txt, txt_len);
    CHECK(rs_pair_host_port(host) != 0, "pair: listener has a port");
    // PairingVault.ownIdentifier recognizes files by this value.
    CHECK(strcmp(rs_pair_host_service_id(host), "73a32803-47f7-378b-9cac-486565a0e5b7") == 0,
          "pair: identity matches PairingVault.ownIdentifier");
    CHECK(strstr(copy, "authTag") && strstr(copy, "<string>RouteSim</string>"), "pair: TXT names RouteSim");
    free(copy);

    // Nobody connects: ends on its own.
    PairRun r = {.host = host, .total = 1, .code = 5};
    double t0 = now();
    pair_thread(&r);
    CHECK(r.rc == RS_PAIR_ERR_TIMEOUT && now() - t0 < 2, "pair: gives up after the total time");

    // Hang-up at the prompt, then a wrong code, then the right one - all in one run.
    memset(&ev, 0, sizeof ev);
    r = (PairRun){.host = host, .total = 60, .code = 20};
    pthread_t t;
    pthread_create(&t, NULL, pair_thread, &r);
    CHECK(simulate(host, "quit") == 0, "pair: sim quits at the prompt");
    CHECK(simulate(host, "wrong") == 0, "pair: sim enters a wrong code");
    CHECK(simulate(host, "ok") == 0, "pair: sim enters the right code");
    pthread_join(t, NULL);
    CHECK(r.rc == 0 && r.file_len > 0, "pair: succeeds after failed attempts");
    if (r.rc != 0) printf("   -> %s\n", r.err);
    CHECK(ev.connected == 3 && ev.codes == 3 && ev.failed == 1 && ev.wrong == 1, "pair: every attempt was reported");
    CHECK(strlen(ev.last_code) == 6 && strspn(ev.last_code, "0123456789") == 6, "pair: code has 6 digits");
    if (r.rc == 0) {
        CHECK(rs_pairing_kind(r.file, r.file_len) == RS_PAIRING_REMOTE, "pair: result is a remote pairing file");
        char *plist = calloc(1, r.file_len + 1);
        memcpy(plist, r.file, r.file_len);
        CHECK(strstr(plist, rs_pair_host_service_id(host)) != NULL, "pair: file carries the advertised identity");
        CHECK(strstr(plist, "alt_irk") != NULL, "pair: file knows the iPhone");
        free(plist);
    }
    rs_pair_data_free(r.file, r.file_len);
    rs_pair_host_free(host);

    // Something connects and says nothing; cancelling must still end it at once.
    rs_pair_host_create("RouteSim", NULL, &host, err, sizeof err);
    r = (PairRun){.host = host, .total = 60, .code = 20};
    pthread_create(&t, NULL, pair_thread, &r);
    int fd = connect_silently(host);
    usleep(300000);
    t0 = now();
    rs_pair_host_cancel(host);
    pthread_join(t, NULL);
    CHECK(fd >= 0 && r.rc == RS_PAIR_ERR_CANCELLED && now() - t0 < 1, "pair: cancel ends a silent connection");
    close(fd);
    // A cancel that came before the run must not get lost.
    t0 = now();
    pair_thread(&r);
    CHECK(r.rc == RS_PAIR_ERR_CANCELLED && now() - t0 < 0.5, "pair: early cancel is kept");
    rs_pair_host_free(host);

    // The same silent connection without a cancel: the total time still applies.
    rs_pair_host_create("RouteSim", NULL, &host, err, sizeof err);
    r = (PairRun){.host = host, .total = 2, .code = 20};
    t0 = now();
    pthread_create(&t, NULL, pair_thread, &r);
    fd = connect_silently(host);
    pthread_join(t, NULL);
    CHECK(r.rc == RS_PAIR_ERR_TIMEOUT && now() - t0 < 3, "pair: silent connection cannot outlast the limit");
    close(fd);
    rs_pair_host_free(host);

    // Guessing is limited.
    memset(&ev, 0, sizeof ev);
    rs_pair_host_create("RouteSim", NULL, &host, err, sizeof err);
    r = (PairRun){.host = host, .total = 60, .code = 20};
    pthread_create(&t, NULL, pair_thread, &r);
    for (int i = 0; i < 5; i++) simulate(host, "wrong");
    pthread_join(t, NULL);
    CHECK(r.rc == RS_PAIR_ERR_TOO_MANY_CODES && ev.wrong == 4, "pair: stops after five wrong codes");
    rs_pair_host_free(host);
}

int main(void) {
    rs_bridge_init(2);
    char err[512] = {0};
    RSSession *s = NULL;

    int rc = rs_session_open("not-an-ip", 0, (const uint8_t *)"x", 1, &s, err, sizeof err);
    CHECK(rc != 0 && s == NULL, "rejects bad pairing/ip");
    printf("   -> %s\n", err);

    rc = rs_session_open("10.7.0.1", 0, NULL, 0, &s, err, sizeof err);
    CHECK(rc != 0 && strstr(err, "missing") != NULL, "rejects missing pairing file");

    rc = rs_session_set_location(NULL, 1, 2, err, sizeof err);
    CHECK(rc != 0, "set without session fails");
    rc = rs_session_clear_location(NULL, err, sizeof err);
    CHECK(rc != 0, "clear without session fails");
    rs_session_close(NULL);
    rs_heartbeat_close(NULL);

    int mounted = 5;
    rc = rs_ddi_status("10.7.0.1", 0, (const uint8_t *)"garbage", 7, &mounted, err, sizeof err);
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
            rc = rs_session_open(hosts[i], 0, buf, n, &s, err, sizeof err);
            long took = (long)(time(NULL) - t0);
            printf("   -> %s after %lds: %s\n", hosts[i], took, err);
            CHECK(rc != 0 && s == NULL, "unreachable device fails");
            CHECK(took <= 6, "fails within 6 s");

            RSHeartbeat *hb = NULL;
            t0 = time(NULL);
            rc = rs_heartbeat_open(hosts[i], 0, buf, n, &hb, err, sizeof err);
            CHECK(rc != 0 && hb == NULL, "heartbeat to unreachable device fails");
            CHECK((long)(time(NULL) - t0) <= 6, "heartbeat fails within 6 s");

            mounted = 7;
            t0 = time(NULL);
            rc = rs_ddi_status(hosts[i], 0, buf, n, &mounted, err, sizeof err);
            CHECK(rc != 0 && mounted == 0, "ddi status to unreachable device fails");
            CHECK((long)(time(NULL) - t0) <= 6, "ddi status fails within 6 s");
        }
    }

    // Remote pairing (StikDebug on-device format), generated by idevice itself.
    {
        RpPairingFileHandle *rp = NULL;
        uint8_t *bytes = NULL;
        uintptr_t blen = 0;
        CHECK(rp_pairing_file_generate("RouteSimTest", &rp) == NULL && rp != NULL, "generate rp pairing file");
        CHECK(rp_pairing_file_to_bytes(rp, &bytes, &blen) == NULL && blen > 0, "serialize rp pairing file");
        rp_pairing_file_free(rp);
        CHECK(rs_pairing_kind(bytes, blen) == RS_PAIRING_REMOTE, "detects remote pairing file");
        CHECK(rs_pairing_check(bytes, blen, err, sizeof err) == 0, "accepts remote pairing file");
        CHECK(rs_pairing_kind((const uint8_t *)"junk", 4) == RS_PAIRING_INVALID, "junk is invalid");
        if (fake) {
            FILE *f = fopen(fake, "rb");
            static uint8_t lb[65536];
            size_t ln = f ? fread(lb, 1, sizeof lb, f) : 0;
            if (f) fclose(f);
            CHECK(rs_pairing_kind(lb, ln) == RS_PAIRING_LOCKDOWN, "detects lockdown pairing file");
        }
        const char *rphosts[] = {"127.0.0.1", "10.255.255.1"};
        for (int i = 0; i < 2; i++) {
            time_t t0 = time(NULL);
            s = NULL;
            rc = rs_session_open(rphosts[i], 0, bytes, blen, &s, err, sizeof err);
            long took = (long)(time(NULL) - t0);
            printf("   -> rp %s after %lds: %s\n", rphosts[i], took, err);
            CHECK(rc != 0 && s == NULL, "rp: unreachable device fails");
            CHECK(took <= 6, "rp: fails within 6 s");
            RSHeartbeat *hb = NULL;
            rc = rs_heartbeat_open(rphosts[i], 0, bytes, blen, &hb, err, sizeof err);
            CHECK(rc != 0 && hb == NULL, "rp: heartbeat fails cleanly");
            int m = 3;
            rc = rs_ddi_status(rphosts[i], 0, bytes, blen, &m, err, sizeof err);
            CHECK(rc != 0 && m == 0, "rp: ddi status fails cleanly");
        }
        // A port that accepts but never answers must time out, not hang forever.
        const char *silent = getenv("RS_SILENT_PORT");
        if (silent) {
            time_t t0 = time(NULL);
            s = NULL;
            rc = rs_session_open("127.0.0.1", (uint16_t)atoi(silent), bytes, blen, &s, err, sizeof err);
            long took = (long)(time(NULL) - t0);
            printf("   -> rp silent port after %lds: %s\n", took, err);
            CHECK(rc != 0 && s == NULL, "rp: silent device fails");
            CHECK(took <= 10, "rp: silent device times out within 10 s");
        }
        if (bytes) idevice_data_free(bytes, blen);
    }

    if (getenv("RS_PAIR_SIM") && getenv("RS_CODE_FILE")) {
        test_pairing_by_code();
    } else {
        CHECK(0, "RS_PAIR_SIM and RS_CODE_FILE are set");
    }

    printf(failures ? "BRIDGE TESTS FAILED\n" : "BRIDGE TESTS PASSED\n");
    return failures ? 1 : 0;
}
