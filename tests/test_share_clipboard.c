/* The device's clipboard as the helper in macOS sees it: through the real server, over its socket. */
#include "share.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#undef NDEBUG
#include <assert.h>

static char sock_path[100];

/* One GET, as the helper makes it. Returns the status; the body and the sequence number go out. */
static const char *lane = "clipboard";
static int get(const char *since, char *body, size_t cap, unsigned long *seq) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    strcpy(a.sun_path, sock_path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(connect(fd, (struct sockaddr *)&a, sizeof a) == 0);
    char buf[4096];
    int n = snprintf(buf, sizeof buf, "GET /.henge/%s?since=%s HTTP/1.1\r\nHost: 10.0.2.4\r\nConnection: close\r\n\r\n", lane, since);
    assert(write(fd, buf, (size_t)n) == n);
    size_t have = 0;
    ssize_t got;
    while ((got = read(fd, buf + have, sizeof buf - 1 - have)) > 0) {
        have += (size_t)got;
        buf[have] = 0;
        char *end = strstr(buf, "\r\n\r\n"), *len = strcasestr(buf, "Content-Length:");
        if (end && (!len || have >= (size_t)(end + 4 - buf) + strtoul(len + 15, NULL, 10))) break;
    }
    close(fd);
    buf[have] = 0;
    char *end = strstr(buf, "\r\n\r\n"), *s = strstr(buf, "X-Henge-Seq:");
    assert(end && s);
    *seq = strtoul(s + 12, NULL, 10);
    snprintf(body, cap, "%s", end + 4);
    return atoi(buf + 9);
}

int main(void) {
    char dir[] = "/tmp/hshXXXXXX", body[1024], since[32];
    assert(mkdtemp(dir));
    snprintf(sock_path, sizeof sock_path, "%s/s", dir);
    char agent[200];
    snprintf(agent, sizeof agent, "%s/agent.gz", dir);
    FILE *f = fopen(agent, "w");
    assert(f && fputs("abc", f) >= 0 && fclose(f) == 0);
    assert(hv_share_start(dir, sock_path, agent) == 0);
    unsigned long seq = 0;
    alarm(20); /* a request that should be answered at once but waits 25 s fails here */

    /* A helper that just started is answered at once, and has nothing to take. */
    assert(get("9223372036854775807", body, sizeof body, &seq) == 204 && seq > 1000000);

    /* Text set while it is away comes on the next request; only the request after that says it was taken. */
    hv_share_set_clipboard("ni\xc3\xb1o: \xc2\xbfqu\xc3\xa9 tal?\nl\xc3\xadnea 2");
    assert(!hv_share_clipboard_delivered());
    snprintf(since, sizeof since, "%lu", seq);
    assert(get(since, body, sizeof body, &seq) == 200 && !strcmp(body, "ni\xc3\xb1o: \xc2\xbfqu\xc3\xa9 tal?\nl\xc3\xadnea 2"));
    assert(!hv_share_clipboard_delivered());

    /* Set before a helper's first request (a Mac still logging in): not skipped. */
    hv_share_set_clipboard("early");
    assert(get("9223372036854775807", body, sizeof body, &seq) == 204);
    assert(!hv_share_clipboard_delivered());
    snprintf(since, sizeof since, "%lu", seq);
    assert(get(since, body, sizeof body, &seq) == 200 && !strcmp(body, "early"));

    /* A helper in a resumed Mac still has an older launch's number: it gets new text at once. */
    assert(get("5", body, sizeof body, &seq) == 200 && !strcmp(body, "early"));

    /* Asking for what comes after it is what says it was taken (that request then waits, so it is cut short here). */
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    strcpy(a.sun_path, sock_path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(connect(fd, (struct sockaddr *)&a, sizeof a) == 0);
    char req[200];
    int n = snprintf(req, sizeof req, "GET /.henge/clipboard?since=%lu HTTP/1.1\r\nHost: 10.0.2.4\r\n\r\n", seq);
    assert(write(fd, req, (size_t)n) == n);
    for (int i = 0; i < 100 && !hv_share_clipboard_delivered(); i++) usleep(20000);
    assert(hv_share_clipboard_delivered());
    hv_share_set_clipboard("next"); /* and the waiting request gets the next one */
    assert(!hv_share_clipboard_delivered());
    usleep(200000);
    ssize_t got = read(fd, body, sizeof body - 1);
    assert(got > 0);
    body[got] = 0;
    assert(strstr(body, "200 OK"));
    close(fd);

    /* Pictures: no helper for them yet, then one that takes the picture, and one that sends its own. */
    lane = "image";
    assert(hv_share_image_seen() == -1);
    assert(get("9223372036854775807", body, sizeof body, &seq) == 204 && hv_share_image_seen() >= 0);
    hv_share_set_image("\x89PNG-from-device", 16);
    assert(!hv_share_image_delivered());
    snprintf(since, sizeof since, "%lu", seq);
    assert(get(since, body, sizeof body, &seq) == 200 && !strcmp(body, "\x89PNG-from-device"));
    fd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(connect(fd, (struct sockaddr *)&a, sizeof a) == 0);
    n = snprintf(req, sizeof req, "PUT /.henge/image HTTP/1.1\r\nHost: 10.0.2.4\r\nContent-Length: 10\r\nConnection: close\r\n\r\n\x89PNG-guest");
    assert(write(fd, req, (size_t)n) == n);
    got = read(fd, body, sizeof body - 1);
    assert(got > 0 && !strncmp(body, "HTTP/1.1 204", 12));
    close(fd);
    size_t len = 0;
    char *png = hv_share_take_image(&len);
    assert(png && len == 10 && !memcmp(png, "\x89PNG-guest", 10));
    free(png);
    assert(hv_share_take_image(&len) == NULL);

    /* Requests to the helper: none from before it started, then in order, each once; and its answers, in order. */
    lane = "ask";
    assert(hv_share_ask_seen() == -1);
    hv_share_ask("shutdown");
    assert(get("9223372036854775807", body, sizeof body, &seq) == 204 && hv_share_ask_seen() >= 0);
    hv_share_ask("xcode scan");
    hv_share_ask("spotlight off");
    snprintf(since, sizeof since, "%lu", seq);
    assert(get(since, body, sizeof body, &seq) == 200 && !strcmp(body, "xcode scan"));
    snprintf(since, sizeof since, "%lu", seq);
    assert(get(since, body, sizeof body, &seq) == 200 && !strcmp(body, "spotlight off"));
    for (int i = 0; i < 12; i++) { /* more than are kept: the oldest are gone, the rest still come in order */
        char what[20];
        snprintf(what, sizeof what, "n%d", i);
        hv_share_ask(what);
    }
    snprintf(since, sizeof since, "%lu", seq);
    assert(get(since, body, sizeof body, &seq) == 200 && !strcmp(body, "n4"));
    for (int i = 0; i < 2; i++) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0);
        assert(connect(fd, (struct sockaddr *)&a, sizeof a) == 0);
        n = snprintf(req, sizeof req, "PUT /.henge/report HTTP/1.1\r\nHost: 10.0.2.4\r\nContent-Length: 7\r\nConnection: close\r\n\r\n{\"n\":%d}", i);
        assert(write(fd, req, (size_t)n) == n);
        got = read(fd, body, sizeof body - 1);
        assert(got > 0 && !strncmp(body, "HTTP/1.1 204", 12));
        close(fd);
    }
    char *report = hv_share_take_report();
    assert(report && !strcmp(report, "{\"n\":0}"));
    free(report);
    report = hv_share_take_report();
    assert(report && !strcmp(report, "{\"n\":1}"));
    free(report);
    assert(hv_share_take_report() == NULL);
    /* Which helper is offered, for one inside the Mac to see that it is an older one. */
    fd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(connect(fd, (struct sockaddr *)&a, sizeof a) == 0);
    n = snprintf(req, sizeof req, "GET /.henge/agent-id HTTP/1.1\r\nHost: 10.0.2.4\r\nConnection: close\r\n\r\n");
    assert(write(fd, req, (size_t)n) == n);
    size_t have = 0;
    while ((got = read(fd, body + have, sizeof body - 1 - have)) > 0) have += (size_t)got;
    body[have] = 0;
    assert(!strncmp(body, "HTTP/1.1 200", 12) && strstr(body, "\r\n\r\ne71fa2190541574b"));
    close(fd);
    unlink(agent);
    unlink(sock_path);
    rmdir(dir);
    puts("share clipboard ok");
    return 0;
}
