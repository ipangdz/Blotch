// The browser opens this program using its native-messaging API. Forward
// length-prefixed messages only between stdin/stdout and the user's socket.
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <libproc.h>
#include <unistd.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <errno.h>
static int relay(int in, int out) {
    unsigned char buf[8192];
    ssize_t n = read(in, buf, sizeof(buf));
    if (n <= 0)
        return 0;
    for (ssize_t i = 0; i < n;) {
        ssize_t written = write(out, buf + i, n - i);
        if (written < 0 && errno == EINTR)
            continue;
        if (written <= 0)
            return 0;
        i += written;
    }
    return 1;
}
int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    const char *home = getenv("HOME");
    if (!home ||
        snprintf(addr.sun_path, sizeof(addr.sun_path), "%s/Library/Application Support/Blotch/browser.sock",
                 home) >= (int)sizeof(addr.sun_path))
        return 1;
    if (argc == 3 && strcmp(argv[1], "--fixture") == 0) {
        int pid = atoi(argv[2]);
        if (pid < 1)
            return 1;
        if (snprintf(addr.sun_path, sizeof(addr.sun_path), "/tmp/dev.blotch.app.%d.sock", pid) >=
            (int)sizeof(addr.sun_path))
            return 1;
    }
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0 || connect(fd, (struct sockaddr *)&addr, sizeof(addr)))
        return 1;
    uid_t uid;
    gid_t gid;
    pid_t other;
    socklen_t len = sizeof(other);
    char here[PROC_PIDPATHINFO_MAXSIZE], app[PROC_PIDPATHINFO_MAXSIZE];
    if (getpeereid(fd, &uid, &gid) || uid != getuid() ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &other, &len) || proc_pidpath(other, app, sizeof(app)) <= 0 ||
        proc_pidpath(getpid(), here, sizeof(here)) <= 0)
        return 1;
    char *file = strrchr(here, '/');
    if (!file)
        return 1;
    *file = 0;
    if (strlcat(here, "/Blotch", sizeof(here)) >= sizeof(here) || strcmp(here, app))
        return 1;
    struct pollfd both[] = {{0, POLLIN, 0}, {fd, POLLIN, 0}};
    while (poll(both, 2, -1) > 0) {
        if (both[0].revents && !relay(0, fd))
            break;
        if (both[1].revents && !relay(fd, 1))
            break;
    }
    close(fd);
    return 0;
}
