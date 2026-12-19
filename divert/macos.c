//    OpenAir
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.

// openair-divert for macOS. macOS gives no way to hold an outgoing packet and send another first
// (pf has no divert), so here openair-divert is the split proxy itself: a SOCKS5 proxy that, for a
// ClientHello on a watched port, sends the decoy (desync.h has what and why) through a raw socket
// and only then writes the real ClientHello, in two pieces. The proxy owns the connection, so the
// decoy always goes first; that is what ByeDPI can't do on macOS.
//
// The decoy needs the connection's next sequence numbers. macOS reports them through TCP_INFO
// (not in the public headers, but the kernel answers it for any socket). Raw sockets need root,
// which the engine has on macOS; without it the proxy still splits, just with no decoy.
//
// Usage: openair-divert [--listen ADDR] [--listen-port N] [--ttl N] [--split N] [--fake copy|clean|sni]
//                       [--port P ...] [--debug 0|1|2]

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stddef.h>
#include <sys/socket.h>
#include <unistd.h>
#include "desync.h"

#define TCP_INFO_PRIVATE 0x200

// The start of the kernel's struct tcp_info, as far as the sequence numbers.
struct tcpInfo {
    uint8_t state, options, sndWscale, rcvWscale;
    uint32_t flags, rto, sndMss, rcvMss, rttcur, srtt, rttvar, rttbest, sndSsthresh, sndCwnd, rcvSpace, sndWnd;
    uint32_t sndNxt, rcvNxt;
    unsigned char rest[512];
};

static const char *g_listen = "127.0.0.1";
static int g_listenPort = 1080;
static int g_raw = -1;

// ---------------------------------------------------------------- socket helpers

static int waitFor(int fd, short events, int ms) {
    struct pollfd p = {.fd = fd, .events = events};
    int r;
    while ((r = poll(&p, 1, ms)) < 0 && errno == EINTR) {}
    return r > 0;
}

static int readFull(int fd, void *buf, size_t n) {
    unsigned char *b = buf;
    while (n > 0) {
        if (!waitFor(fd, POLLIN, 10000)) return -1;
        ssize_t k = read(fd, b, n);
        if (k <= 0) return -1;
        b += k;
        n -= (size_t)k;
    }
    return 0;
}

static int writeAll(int fd, const void *buf, size_t n) {
    const unsigned char *b = buf;
    while (n > 0) {
        ssize_t k = write(fd, b, n);
        if (k < 0 && errno == EINTR) continue;
        if (k < 0 && errno == EAGAIN) {
            if (!waitFor(fd, POLLOUT, 10000)) return -1;
            continue;
        }
        if (k <= 0) return -1;
        b += k;
        n -= (size_t)k;
    }
    return 0;
}

static int connectWithin(const struct sockaddr *to, socklen_t len, int ms) {
    int s = socket(to->sa_family, SOCK_STREAM, 0);
    if (s < 0) return -1;
    int on = 1;
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
    int fl = fcntl(s, F_GETFL);
    fcntl(s, F_SETFL, fl | O_NONBLOCK);
    if (connect(s, to, len) != 0 && errno != EINPROGRESS) {
        close(s);
        return -1;
    }
    int err = 0;
    socklen_t el = sizeof(err);
    if (!waitFor(s, POLLOUT, ms) || getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &el) != 0 || err != 0) {
        close(s);
        return -1;
    }
    fcntl(s, F_SETFL, fl);
    return s;
}

// IPv4 addresses first: the decoy can only be sent on IPv4, and the DNS fix works on IPv4.
static int connectHost(const char *host, unsigned short port) {
    char service[8];
    snprintf(service, sizeof(service), "%u", port);
    struct addrinfo hints = {.ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM}, *list;
    if (getaddrinfo(host, service, &hints, &list) != 0) return -1;
    int s = -1;
    for (int family = 0; family < 2 && s < 0; family++) {
        for (struct addrinfo *a = list; a && s < 0; a = a->ai_next) {
            if ((a->ai_family == AF_INET) != (family == 0)) continue;
            s = connectWithin(a->ai_addr, a->ai_addrlen, 8000);
        }
    }
    freeaddrinfo(list);
    return s;
}

// ---------------------------------------------------------------- the decoy

// A connection leaving through a tunnel (WARP's, a VPN's) never meets the filter, and the program at
// the tunnel's end would take the decoy as real data and pass it on to the site.
static int throughTunnel(const struct sockaddr_in *local) {
    struct ifaddrs *list;
    int tunnel = 0;
    if (getifaddrs(&list) != 0) return 0;
    for (struct ifaddrs *a = list; a; a = a->ifa_next) {
        if (a->ifa_addr && a->ifa_addr->sa_family == AF_INET &&
            ((struct sockaddr_in *)a->ifa_addr)->sin_addr.s_addr == local->sin_addr.s_addr) {
            tunnel = (a->ifa_flags & IFF_POINTOPOINT) != 0;
            break;
        }
    }
    freeifaddrs(list);
    return tunnel;
}

static void sendDecoy(int up, const unsigned char *hello, unsigned n) {
    struct sockaddr_in local, peer;
    socklen_t ll = sizeof(local), pl = sizeof(peer);
    if (g_raw < 0 || getsockname(up, (struct sockaddr *)&local, &ll) != 0 || getpeername(up, (struct sockaddr *)&peer, &pl) != 0 ||
        local.sin_family != AF_INET || peer.sin_family != AF_INET) {
        return;
    }
    if (throughTunnel(&local)) {
        trace(2, "port %u goes through a tunnel: no decoy", ntohs(peer.sin_port));
        return;
    }
    struct tcpInfo ti;
    socklen_t tl = sizeof(ti);
    memset(&ti, 0, sizeof(ti));
    if (getsockopt(up, IPPROTO_TCP, TCP_INFO_PRIVATE, &ti, &tl) != 0 || tl < offsetof(struct tcpInfo, rest)) {
        trace(1, "TCP_INFO failed: %s", strerror(errno));
        return;
    }
    if (n > 1400) n = 1400;
    unsigned char p[40 + 1400];
    memset(p, 0, 40);
    p[0] = 0x45;
    putBE16(p + 6, 0x4000); // don't fragment
    p[8] = (unsigned char)opt.ttl;
    p[9] = 6;
    memcpy(p + 12, &local.sin_addr, 4);
    memcpy(p + 16, &peer.sin_addr, 4);
    unsigned char *t = p + 20;
    memcpy(t, &local.sin_port, 2);
    memcpy(t + 2, &peer.sin_port, 2);
    putBE32(t + 4, ti.sndNxt);
    putBE32(t + 8, ti.rcvNxt);
    t[12] = 5 << 4;
    t[13] = 0x18; // PSH, ACK
    putBE16(t + 14, 0xFFFF);
    memcpy(p + 40, hello, n);
    if (opt.fakeClean == 2) {
        if (!swapName(p + 40, n)) return;
    } else if (opt.fakeClean) {
        blankName(p + 40, n);
    }
    Packet k = {.v6 = 0, .len = 40 + n, .tcpOff = 20, .headerLen = 40, .dataLen = n};
    finish(p, &k, k.len);
    // a raw IPv4 header on macOS takes its length and fragment fields in host byte order
    uint16_t hlen = getBE16(p + 2), hoff = getBE16(p + 6);
    memcpy(p + 2, &hlen, 2);
    memcpy(p + 6, &hoff, 2);
    if (sendto(g_raw, p, k.len, 0, (struct sockaddr *)&peer, sizeof(peer)) != (ssize_t)k.len) {
        trace(1, "decoy failed: %s", strerror(errno));
    } else {
        trace(2, "decoy to port %u, seq %u, %u bytes", ntohs(peer.sin_port), ti.sndNxt, n);
    }
}

// The client's first bytes: a watched ClientHello gets the decoy and goes out in two writes.
static int sendFirst(int up, unsigned short port, const unsigned char *d, unsigned n) {
    if (!watched(port) || !isClientHello(d, n)) return writeAll(up, d, n);
    trace(2, "ClientHello to port %u, %u bytes", port, n);
    if (opt.decoy) sendDecoy(up, d, n);
    if (opt.split <= 0 || (unsigned)opt.split >= n) return writeAll(up, d, n);
    if (writeAll(up, d, (size_t)opt.split) != 0) return -1;
    return writeAll(up, d + opt.split, n - (size_t)opt.split);
}

// ---------------------------------------------------------------- SOCKS5

static void reply(int c, unsigned char code) {
    unsigned char r[10] = {5, code, 0, 1, 0, 0, 0, 0, 0, 0};
    writeAll(c, r, sizeof(r));
}

// Read a CONNECT request and connect upstream. Returns the upstream socket, or -1 (reply sent).
static int socksConnect(int c, unsigned short *port) {
    unsigned char b[262];
    if (readFull(c, b, 2) != 0 || b[0] != 5 || readFull(c, b + 2, b[1]) != 0) return -1;
    unsigned char noAuth[2] = {5, 0};
    if (writeAll(c, noAuth, 2) != 0) return -1;
    if (readFull(c, b, 4) != 0 || b[0] != 5) return -1;
    if (b[1] != 1) { // only CONNECT
        reply(c, 7);
        return -1;
    }
    char host[256];
    switch (b[3]) {
    case 1:
        if (readFull(c, b, 4) != 0) return -1;
        inet_ntop(AF_INET, b, host, sizeof(host));
        break;
    case 4:
        if (readFull(c, b, 16) != 0) return -1;
        inet_ntop(AF_INET6, b, host, sizeof(host));
        break;
    case 3:
        if (readFull(c, b, 1) != 0 || readFull(c, host, b[0]) != 0) return -1;
        host[b[0]] = 0;
        break;
    default:
        reply(c, 8);
        return -1;
    }
    if (readFull(c, b, 2) != 0) return -1;
    *port = getBE16(b);
    int up = connectHost(host, *port);
    if (up < 0) {
        trace(1, "could not connect to %s:%u", host, *port);
        reply(c, 5);
        return -1;
    }
    reply(c, 0);
    return up;
}

static void relay(int a, int b) {
    unsigned char buf[65536];
    struct pollfd p[2] = {{.fd = a, .events = POLLIN}, {.fd = b, .events = POLLIN}};
    int open[2] = {1, 1};
    while (open[0] || open[1]) {
        int r = poll(p, 2, -1);
        if (r < 0) {
            if (errno == EINTR) continue;
            return;
        }
        for (int i = 0; i < 2; i++) {
            if (!open[i] || !(p[i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            ssize_t n = read(p[i].fd, buf, sizeof(buf));
            if (n < 0) return;
            if (n == 0) {
                open[i] = 0;
                p[i].events = 0;
                p[i].fd = -1;
                shutdown(i ? a : b, SHUT_WR);
                continue;
            }
            if (writeAll(i ? a : b, buf, (size_t)n) != 0) return;
        }
    }
}

static void *serve(void *arg) {
    int c = (int)(intptr_t)arg;
    unsigned short port = 0;
    int up = socksConnect(c, &port);
    if (up >= 0) {
        // most protocols on watched ports speak first: the ClientHello arrives at once
        if (waitFor(c, POLLIN, 3000)) {
            unsigned char first[16384];
            ssize_t n = read(c, first, sizeof(first));
            if (n > 0 && sendFirst(up, port, first, (unsigned)n) == 0) relay(c, up);
        } else {
            relay(c, up);
        }
        close(up);
    }
    close(c);
    return NULL;
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc;) {
        int used = commonOption(i, argc, argv);
        if (!used && !strcmp(argv[i], "--listen") && i + 1 < argc) {
            g_listen = argv[i + 1];
            used = 2;
        } else if (!used && !strcmp(argv[i], "--listen-port") && i + 1 < argc) {
            g_listenPort = atoi(argv[i + 1]);
            used = 2;
        }
        if (!used) {
            fprintf(stderr, "openair-divert: unknown argument %s\n", argv[i]);
            return 2;
        }
        i += used;
    }
    defaultPorts();
    signal(SIGPIPE, SIG_IGN);

    g_raw = socket(AF_INET, SOCK_RAW, IPPROTO_RAW);
    if (g_raw >= 0) {
        int on = 1;
        setsockopt(g_raw, IPPROTO_IP, IP_HDRINCL, &on, sizeof(on));
    } else {
        fprintf(stderr, "openair-divert: no raw socket (%s), so no decoys, only the split\n", strerror(errno));
    }

    int ls = socket(AF_INET, SOCK_STREAM, 0);
    int on = 1;
    setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &on, sizeof(on));
    struct sockaddr_in at = {.sin_family = AF_INET, .sin_port = htons((uint16_t)g_listenPort)};
    if (inet_pton(AF_INET, g_listen, &at.sin_addr) != 1 || bind(ls, (struct sockaddr *)&at, sizeof(at)) != 0 || listen(ls, 256) != 0) {
        fprintf(stderr, "openair-divert: could not listen on %s:%d: %s\n", g_listen, g_listenPort, strerror(errno));
        return 1;
    }
    printf("openair-divert running (proxy on %s:%d%s)\n", g_listen, g_listenPort, g_raw >= 0 ? "" : ", no decoys");
    fflush(stdout);

    for (;;) {
        int c = accept(ls, NULL, NULL);
        if (c < 0) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            fprintf(stderr, "openair-divert: accept failed: %s\n", strerror(errno));
            return 1;
        }
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
        setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
        pthread_t t;
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
        if (pthread_create(&t, &attr, serve, (void *)(intptr_t)c) != 0) close(c);
        pthread_attr_destroy(&attr);
    }
}
