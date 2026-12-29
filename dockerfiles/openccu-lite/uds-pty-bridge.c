/*
 * uds-pty-bridge.c — bridge a Unix domain stream socket to a local raw PTY.
 *
 * Allows openccu-rfd and openccu-hmipserver to run in separate containers from
 * multimacd without the host eq3_char_loop kernel module: multimacd listens on
 * AF_UNIX sockets under /var/run/mmd/, and this helper creates a local
 * /tmp/radio/mmd_* PTY symlink inside the client container and relays raw frames.
 *
 * Usage: uds-pty-bridge <unix-socket-path> <pty-symlink-path>
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pty.h>
#include <signal.h>
#include <stdio.h>
#include <time.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <termios.h>
#include <unistd.h>

static volatile sig_atomic_t g_stop = 0;

static void handle_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static int connect_unix(const char *path) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    if (strlen(path) >= sizeof(addr.sun_path)) {
        fprintf(stderr, "uds-pty-bridge: socket path too long: %s\n", path);
        return -1;
    }
    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, path);

    for (int attempt = 0; attempt < 60 && !g_stop; attempt++) {
        int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
        if (fd < 0) {
            perror("uds-pty-bridge: socket");
            return -1;
        }
        if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0)
            return fd;
        int err = errno;
        close(fd);
        if (err == ENOENT || err == ECONNREFUSED || err == EAGAIN) {
            usleep(500000);
            continue;
        }
        fprintf(stderr, "uds-pty-bridge: connect %s: %s\n", path, strerror(err));
        return -1;
    }
    if (!g_stop)
        fprintf(stderr, "uds-pty-bridge: timed out connecting to %s\n", path);
    return -1;
}

struct pending {
    unsigned char data[4096];
    size_t off, len;
    long long deadline;
};

static long long now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int transient(void) {
    return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR;
}

// One bounded buffer per direction. Stop reading a source until its previous
// block is delivered, but keep servicing the other direction independently.
static int relay(int master, int sock) {
    struct pending out[2] = {0};
    struct pollfd fds[2] = {{.fd = master}, {.fd = sock}};
    for (;;) {
        if (g_stop)
            return 0;
        for (int i = 0; i < 2; ++i) {
            if (out[i].len && now_ms() >= out[i].deadline) {
                errno = ETIMEDOUT;
                return -1;
            }
            fds[i].events = (out[i].len ? POLLOUT : 0) |
                            (out[1-i].len ? 0 : POLLIN);
            // HUP is reported even without requested events. Suppress it
            // while draining the final block to the opposite descriptor.
            fds[i].fd = fds[i].events ? (i ? sock : master) : -1;
        }
        if (poll(fds, 2, 100) < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        for (int i = 0; i < 2; ++i) {
            short events = fds[i].revents;
            struct pending *dst = &out[i], *src = &out[1-i];
            if (events & POLLNVAL) {
                errno = EBADF;
                return -1;
            }
            if ((events & POLLIN) && !src->len) {
                ssize_t n = read(fds[i].fd, src->data, sizeof(src->data));
                if (n > 0) {
                    src->off = 0;
                    src->len = (size_t)n;
                    src->deadline = now_ms() + 2000;
                } else if (n == 0 || !transient()) {
                    if (!i && (n == 0 || errno == EIO))
                        return 0;
                    if (n == 0)
                        errno = ECONNRESET;
                    return -1;
                }
            }
            if (events & (POLLERR | POLLHUP)) {
                if (src->len) {
                    // The peer cannot receive any more. Drain its last input.
                    dst->len = 0;
                    continue;
                }
                if (!i)
                    return 0;
                errno = ECONNRESET;
                return -1;
            }
            if ((events & POLLOUT) && dst->len) {
                ssize_t n = write(fds[i].fd, dst->data + dst->off, dst->len);
                if (n < 0 && transient())
                    continue;
                if (n <= 0) {
                    if (!i && errno == EIO)
                        return 0;
                    return -1;
                }
                dst->off += (size_t)n;
                dst->len -= (size_t)n;
            }
        }
    }
}

// Closing the master immediately after the final write discards unread
// slave input on Linux. Bound the wait if the application has stopped reading.
static void finish_input(const char *name) {
    int fd = open(name, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
    if (fd < 0)
        return;
    long long deadline = now_ms() + 2000;
    int count;
    do {
        usleep(10000);
        if (ioctl(fd, FIONREAD, &count) < 0 || !count)
            break;
    } while (!g_stop && now_ms() < deadline);
    close(fd);
}

static int serve(int master, const char *name, const char *path, const struct termios *raw) {
    while (!g_stop) {
        // Linux reports HUP until an application opens the slave. Connecting
        // earlier would start a protocol session before the serial consumer.
        struct pollfd p = {.fd = master, .events = POLLIN};
        if (poll(&p, 1, 0) < 0)
            return -1;
        if ((p.revents & POLLHUP) && !(p.revents & POLLIN)) {
            usleep(20000);
            continue;
        }
        int sock = connect_unix(path);
        if (sock < 0)
            return -1;
        int result = relay(master, sock);
        int err = errno;
        close(sock);
        if (result < 0 || g_stop) {
            if (!g_stop)
                finish_input(name);
            errno = err;
            return result;
        }

        // Like bmcond, clear unread bytes and restore raw mode between opens.
        int slave = open(name, O_RDWR | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
        if (slave < 0)
            return -1;
        result = tcsetattr(slave, TCSAFLUSH, raw);
        close(slave);
        if (result < 0)
            return -1;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "Usage: %s <unix-socket-path> <pty-symlink-path>\n", argv[0]);
        return 2;
    }
    struct sigaction sa = {.sa_handler = handle_signal};
    sigemptyset(&sa.sa_mask);
    if (sigaction(SIGTERM, &sa, NULL) || sigaction(SIGINT, &sa, NULL) ||
        signal(SIGPIPE, SIG_IGN) == SIG_ERR) {
        perror("uds-pty-bridge: signals");
        return 1;
    }
    int master, slave;
    char name[256];
    struct termios raw;
    if (openpty(&master, &slave, NULL, NULL, NULL) < 0 ||
        tcgetattr(slave, &raw) < 0) {
        perror("uds-pty-bridge: open PTY");
        return 1;
    }
    int err = ttyname_r(slave, name, sizeof(name));
    if (err) {
        fprintf(stderr, "uds-pty-bridge: ttyname: %s\n", strerror(err));
        return 1;
    }
    cfmakeraw(&raw);
    int flags = fcntl(master, F_GETFL);
    if (flags < 0 || fcntl(master, F_SETFL, flags | O_NONBLOCK) < 0 ||
        tcsetattr(slave, TCSANOW, &raw) < 0 || fchmod(slave, 0660) < 0) {
        perror("uds-pty-bridge: configure PTY");
        return 1;
    }
    close(slave);
    if (symlink(name, argv[2]) < 0) {
        perror("uds-pty-bridge: symlink");
        return 1;
    }
    int result = serve(master, name, argv[1], &raw);
    if (result < 0 && !g_stop)
        perror("uds-pty-bridge: relay");
    unlink(argv[2]);
    close(master);
    return result < 0 && !g_stop;
}
