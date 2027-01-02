// Stand-in for RSBridge.c in the iOS simulator. The "iPhone" is fake_iphone.py on the Mac: one
// TCP connection to it stands for the tunnel, with the same rules as the real services.
#include "RSBridge.h"
#include <arpa/inet.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#define E char *err, size_t err_len
#define PHONE_PORT 47900
#define ANSWER_SECONDS 5

struct RSSession { int fd; unsigned seq; int plain; int motion; int misses; };
struct RSHeartbeat { int x; };
struct RSPairHost { int x; };

static int fail(E, int code, const char *text) {
    if (err != NULL && err_len > 0) snprintf(err, err_len, "%s (code %d)", text, code);
    return code;
}

static int dial(int seconds) {
    int fd = socket(AF_INET, SOCK_STREAM, 0), on = 1;
    struct timeval t = {seconds, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, sizeof t);
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
    (void)on;
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(PHONE_PORT)};
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    char hello[6] = "";
    if (connect(fd, (struct sockaddr *)&a, sizeof a) != 0 || recv(fd, hello, 6, MSG_WAITALL) != 6) {
        close(fd);
        return -1;
    }
    return fd;
}

/// 0 = done, > 0 = error of the service, RS_ERR_NO_ANSWER, RS_ERR_TUNNEL.
static int ask(RSSession *s, const char *what, int seconds) {
    struct timeval t = {seconds, 0};
    setsockopt(s->fd, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t);
    char head[24];
    snprintf(head, sizeof head, "%u ", ++s->seq);
    if (send(s->fd, head, strlen(head), 0) < 0 || send(s->fd, what, strlen(what), 0) < 0 ||
        send(s->fd, "\n", 1, 0) < 0) return RS_ERR_TUNNEL;
    for (;;) {
        char line[64];
        size_t n = 0;
        while (n < sizeof line - 1) {
            ssize_t got = recv(s->fd, line + n, 1, 0);
            if (got == 0) return RS_ERR_TUNNEL;
            if (got < 0) return RS_ERR_NO_ANSWER;
            if (line[n] == '\n') break;
            n++;
        }
        line[n] = 0;
        unsigned seq = 0;
        int code = 0;
        // Late answers to earlier requests are skipped.
        if (sscanf(line, "%u %d", &seq, &code) == 2 && seq == s->seq) return code;
    }
}

void rs_bridge_init(uint64_t t) { (void)t; }

int rs_port_check(const char *ip, uint16_t port, int tunnel, unsigned ms) {
    (void)ip; (void)port; (void)tunnel; (void)ms;
    int fd = dial(2);
    if (fd < 0) return RS_PORT_REFUSED;
    close(fd);
    return RS_PORT_OK;
}
uint16_t rs_port_find(const char *ip, uint16_t a, uint16_t b, unsigned ms) { (void)ip; (void)a; (void)b; (void)ms; return 0; }
int rs_pairing_check(const uint8_t *p, size_t n, E) { (void)p; (void)err; (void)err_len; return n > 0 ? 0 : -1; }

int rs_session_open(const char *ip, uint16_t port, const uint8_t *p, size_t n, RSSession **out, E) {
    (void)ip; (void)port; (void)p; (void)n;
    *out = NULL;
    int fd = dial(8);
    if (fd < 0) return fail(err, err_len, -1, "remote pairing tunnel");
    RSSession *s = calloc(1, sizeof *s);
    s->fd = fd;
    *out = s;
    return 0;
}

static int tunnel_state(RSSession *s) {
    int rc = ask(s, "PING", 12);
    if (rc == RS_ERR_TUNNEL) return rc;
    if (rc != RS_ERR_NO_ANSWER) return 0;
    int fd = dial(2);
    if (fd < 0) return RS_ERR_SILENT;
    close(fd);
    return RS_ERR_TUNNEL;
}
int rs_session_alive(RSSession *s) { return s != NULL && tunnel_state(s) != RS_ERR_TUNNEL; }
int rs_session_is_lasting(const RSSession *s) { return s != NULL && s->motion && !s->plain; }

int rs_session_play(RSSession *s, const double *c, size_t count, double speed, double step, E) {
    size_t size = 64 + count * 48, n = 0;
    char *text = malloc(size);
    n += (size_t)snprintf(text, size, "PLAY %.4f %.4f", speed, step);
    for (size_t i = 0; i < count; i++) n += (size_t)snprintf(text + n, size - n, " %.7f,%.7f", c[2 * i], c[2 * i + 1]);
    int rc = ask(s, text, ANSWER_SECONDS);
    free(text);
    s->motion = 1;
    return rc == 0 ? 0 : fail(err, err_len, rc, "send speed");
}

int rs_session_set_location(RSSession *s, double la, double lo, int lasting, E) {
    char text[96];
    if (lasting && !s->plain && s->misses < 3) {
        snprintf(text, sizeof text, "SET lasting %.7f,%.7f", la, lo);
        int rc = ask(s, text, ANSWER_SECONDS);
        if (rc == 0) { s->motion = 1; s->misses = 0; return 0; }
        if (++s->misses < 3 && s->motion) {
            int state = tunnel_state(s);
            return fail(err, err_len, state == 0 ? RS_ERR_NO_ANSWER : state, "set location");
        }
    }
    snprintf(text, sizeof text, "SET plain %.7f,%.7f", la, lo);
    int rc = ask(s, text, ANSWER_SECONDS);
    if (rc == 0) { s->plain = 1; return 0; }
    int state = tunnel_state(s);
    if (state != 0) return fail(err, err_len, state, "tunnel");
    return fail(err, err_len, rc, "set location");
}
int rs_session_clear_location(RSSession *s, E) {
    int rc = ask(s, "CLEAR", ANSWER_SECONDS);
    return rc == 0 ? 0 : fail(err, err_len, rc, "clear");
}
void rs_session_close(RSSession *s) { if (s != NULL) { close(s->fd); free(s); } }
void rs_session_reset_services(RSSession *s) { if (s != NULL) { ask(s, "RESET", ANSWER_SECONDS); s->plain = 0; s->misses = 0; } }
int rs_session_image_mounted(RSSession *s, int *mounted, E) {
    int rc = ask(s, "IMAGE", 15);
    *mounted = rc == 0;
    return rc >= 0 ? 0 : fail(err, err_len, rc, "image mounter");
}
int rs_session_mount_image(RSSession *s, const uint8_t *a, size_t al, const uint8_t *b, size_t bl, const uint8_t *c, size_t cl, E) {
    (void)a; (void)b; (void)c;
    if (al < 1000000 || bl == 0 || cl == 0) return fail(err, err_len, 9, "image files");
    int rc = ask(s, "MOUNT", 60);
    return rc == 0 ? 0 : fail(err, err_len, rc, "mount developer disk image");
}
int rs_session_heartbeat(RSSession *s, RSHeartbeat **o, E) { (void)s; (void)err; (void)err_len; *o = calloc(1, sizeof **o); return 0; }
int rs_heartbeat_tick(RSHeartbeat *h, uint64_t *i, E) { (void)h; (void)i; (void)err; (void)err_len; sleep(5); return 0; }
void rs_heartbeat_close(RSHeartbeat *h) { free(h); }

// Pairing is not part of this test.
int rs_pair_host_create(const char *a, const char *b, RSPairHost **o, E) { (void)a; (void)b; (void)o; return fail(err, err_len, -1, "test"); }
uint16_t rs_pair_host_port(const RSPairHost *h) { (void)h; return 0; }
const char *rs_pair_host_service_id(const RSPairHost *h) { (void)h; return ""; }
const uint8_t *rs_pair_host_txt(const RSPairHost *h, size_t *l) { (void)h; *l = 0; return NULL; }
int rs_pair_host_run(RSPairHost *h, unsigned a, unsigned b, rs_pair_event_cb c, void *x, uint8_t **p, size_t *l, char *d, size_t dl, E) {
    (void)h; (void)a; (void)b; (void)c; (void)x; (void)p; (void)l; (void)d; (void)dl; return fail(err, err_len, -1, "test");
}
void rs_pair_host_cancel(RSPairHost *h) { (void)h; }
void rs_pair_host_free(RSPairHost *h) { free(h); }
void rs_pair_data_free(uint8_t *d, size_t l) { (void)l; free(d); }
