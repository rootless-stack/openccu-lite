/*
 * openccu-lite: libbindlo.so, an LD_PRELOAD shim for hmipserver.
 * Derived from vendor/openccu-lite/buildroot-external/package/lite-bindlo/src/bindlo.c
 * Copyright 2026 openccu-lite contributors. Apache-2.0.
 *
 * 1. BINDLO_PORTS=<p1,p2,...>: rewrites INADDR_ANY / in6addr_any bind() calls
 *    on listed TCP/UDP ports to loopback (127.0.0.1 / ::ffff:127.0.0.1).
 * 2. BINDLO_CONNECT_REDIRECT=<src>:<dst>: rewrites loopback connect() calls
 *    to <src> (e.g. 80 for /api/homematic.cgi session checks) to <dst> (8183)
 *    so hmipserver reaches occulited without requiring a port-80 host listener.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <syslog.h>

static int (*real_bind)(int, const struct sockaddr *, socklen_t);
static int (*real_connect)(int, const struct sockaddr *, socklen_t);

static int wanted(unsigned short port)
{
	const char *s = getenv("BINDLO_PORTS");
	char buf[128], *save = NULL;

	if (!s || !*s)
		return 0;
	strncpy(buf, s, sizeof(buf) - 1);
	buf[sizeof(buf) - 1] = 0;
	for (char *t = strtok_r(buf, ",", &save); t; t = strtok_r(NULL, ",", &save))
		if (atoi(t) == port)
			return 1;
	return 0;
}

static unsigned short redirect_port(unsigned short port)
{
	const char *s = getenv("BINDLO_CONNECT_REDIRECT");
	char buf[64], *colon;
	int src, dst;

	if (!s || !*s)
		return 0;
	strncpy(buf, s, sizeof(buf) - 1);
	buf[sizeof(buf) - 1] = 0;
	colon = strchr(buf, ':');
	if (!colon)
		return 0;
	*colon = 0;
	src = atoi(buf);
	dst = atoi(colon + 1);
	if (src > 0 && src <= 65535 && dst > 0 && dst <= 65535 && port == (unsigned short)src)
		return (unsigned short)dst;
	return 0;
}

static int is_ipv6_loopback_or_v4mapped(const struct in6_addr *a)
{
	static const unsigned char v4lo[16] = {
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 127, 0, 0, 1
	};
	return IN6_IS_ADDR_LOOPBACK(a) || memcmp(a->s6_addr, v4lo, 16) == 0;
}

int bind(int fd, const struct sockaddr *addr, socklen_t len)
{
	if (!real_bind)
		real_bind = (int (*)(int, const struct sockaddr *, socklen_t))dlsym(RTLD_NEXT, "bind");
	if (!real_bind)
		return -1;

	if (addr && addr->sa_family == AF_INET6 && len >= sizeof(struct sockaddr_in6)) {
		struct sockaddr_in6 a;
		memcpy(&a, addr, sizeof(a));
		if (IN6_IS_ADDR_UNSPECIFIED(&a.sin6_addr) && wanted(ntohs(a.sin6_port))) {
			inet_pton(AF_INET6, "::ffff:127.0.0.1", &a.sin6_addr);
			syslog(LOG_INFO, "bindlo: port %u bound to the loopback", ntohs(a.sin6_port));
			return real_bind(fd, (struct sockaddr *)&a, sizeof(a));
		}
	} else if (addr && addr->sa_family == AF_INET && len >= sizeof(struct sockaddr_in)) {
		struct sockaddr_in a;
		memcpy(&a, addr, sizeof(a));
		if (a.sin_addr.s_addr == htonl(INADDR_ANY) && wanted(ntohs(a.sin_port))) {
			a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
			syslog(LOG_INFO, "bindlo: port %u bound to the loopback", ntohs(a.sin_port));
			return real_bind(fd, (struct sockaddr *)&a, sizeof(a));
		}
	}
	return real_bind(fd, addr, len);
}

int connect(int fd, const struct sockaddr *addr, socklen_t len)
{
	unsigned short dst;

	if (!real_connect)
		real_connect = (int (*)(int, const struct sockaddr *, socklen_t))dlsym(RTLD_NEXT, "connect");
	if (!real_connect)
		return -1;

	if (addr && addr->sa_family == AF_INET && len >= sizeof(struct sockaddr_in)) {
		struct sockaddr_in a;
		memcpy(&a, addr, sizeof(a));
		if (a.sin_addr.s_addr == htonl(INADDR_LOOPBACK) &&
		    (dst = redirect_port(ntohs(a.sin_port))) != 0) {
			a.sin_port = htons(dst);
			return real_connect(fd, (struct sockaddr *)&a, sizeof(a));
		}
	} else if (addr && addr->sa_family == AF_INET6 && len >= sizeof(struct sockaddr_in6)) {
		struct sockaddr_in6 a;
		memcpy(&a, addr, sizeof(a));
		if (is_ipv6_loopback_or_v4mapped(&a.sin6_addr) &&
		    (dst = redirect_port(ntohs(a.sin6_port))) != 0) {
			a.sin6_port = htons(dst);
			return real_connect(fd, (struct sockaddr *)&a, sizeof(a));
		}
	}
	return real_connect(fd, addr, len);
}
