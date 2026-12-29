/*
 * uds-pty-bridge.c — bridge a Unix domain stream socket to a local raw PTY.
 *
 * Allows openccu-rfd and openccu-hmipserver to run in separate containers from
 * multimacd without the host eq3_char_loop kernel module: multimacd listens on
 * AF_UNIX sockets under /run/occulite/mmd/, and this helper creates a local
 * /tmp/mmd_* PTY symlink inside the client container and relays raw frames.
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
#include <stdlib.h>
#include <string.h>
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

static int write_all(int fd, const unsigned char *buf, size_t len, int is_sock) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = is_sock
            ? send(fd, buf + off, len - off, MSG_NOSIGNAL)
            : write(fd, buf + off, len - off);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                struct pollfd p = { .fd = fd, .events = POLLOUT };
                if (poll(&p, 1, 500) > 0 && (p.revents & POLLOUT))
                    continue;
            }
            return -1;
        }
        if (n == 0)
            return -1;
        off += (size_t)n;
    }
    return 0;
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
        int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
        if (fd < 0) {
            perror("uds-pty-bridge: socket");
            return -1;
        }
        if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
            int flags = fcntl(fd, F_GETFL, 0);
            if (flags >= 0)
                fcntl(fd, F_SETFL, flags | O_NONBLOCK);
            return fd;
        }
        int err = errno;
        close(fd);
        if (err == ENOENT || err == ECONNREFUSED || err == EAGAIN) {
            usleep(500000);
            continue;
        }
        fprintf(stderr, "uds-pty-bridge: connect %s: %s\n", path, strerror(err));
        return -1;
    }
    fprintf(stderr, "uds-pty-bridge: timed out connecting to %s\n", path);
    return -1;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "Usage: %s <unix-socket-path> <pty-symlink-path>\n", argv[0]);
        return 2;
    }
    const char *sock_path = argv[1];
    const char *link_path = argv[2];

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    int sock_fd = connect_unix(sock_path);
    if (sock_fd < 0)
        return 1;

    int master_fd = -1, slave_fd = -1;
    char slave_name[256];
    if (openpty(&master_fd, &slave_fd, slave_name, NULL, NULL) < 0) {
        perror("uds-pty-bridge: openpty");
        close(sock_fd);
        return 1;
    }

    struct termios tio;
    if (tcgetattr(slave_fd, &tio) == 0) {
        cfmakeraw(&tio);
        tcsetattr(slave_fd, TCSANOW, &tio);
    }
    chmod(slave_name, 0660);

    int mflags = fcntl(master_fd, F_GETFL, 0);
    if (mflags >= 0)
        fcntl(master_fd, F_SETFL, mflags | O_NONBLOCK);

    unlink(link_path);
    if (symlink(slave_name, link_path) < 0) {
        perror("uds-pty-bridge: symlink");
        close(slave_fd);
        close(master_fd);
        close(sock_fd);
        return 1;
    }

    unsigned char buf[4096];
    int exit_code = 0;

    while (!g_stop) {
        struct pollfd pfds[2] = {
            { .fd = sock_fd,   .events = POLLIN },
            { .fd = master_fd, .events = POLLIN },
        };
        int n = poll(pfds, 2, 1000);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            perror("uds-pty-bridge: poll");
            exit_code = 1;
            break;
        }
        if (n == 0)
            continue;

        if (pfds[0].revents & POLLIN) {
            ssize_t r = read(sock_fd, buf, sizeof(buf));
            if (r == 0) {
                exit_code = 1;
                break;
            }
            if (r < 0) {
                if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                    exit_code = 1;
                    break;
                }
            } else if (write_all(master_fd, buf, (size_t)r, 0) < 0) {
                exit_code = 1;
                break;
            }
        }
        if (pfds[0].revents & (POLLERR | POLLHUP)) {
            exit_code = 1;
            break;
        }

        if (pfds[1].revents & POLLIN) {
            ssize_t r = read(master_fd, buf, sizeof(buf));
            if (r < 0) {
                if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                    exit_code = 1;
                    break;
                }
            } else if (r > 0) {
                if (write_all(sock_fd, buf, (size_t)r, 1) < 0) {
                    exit_code = 1;
                    break;
                }
            }
        }
        if (pfds[1].revents & POLLERR) {
            exit_code = 1;
            break;
        }
    }

    unlink(link_path);
    close(slave_fd);
    close(master_fd);
    close(sock_fd);
    return g_stop ? 0 : exit_code;
}
