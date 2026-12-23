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
//
//    Works based on this file, AI rewrites included, stay under this license and must keep
//    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

// openair-divert as a SOCKS5 proxy, for macOS and Android.
//
// macOS gives no way to hold an outgoing packet and send another first (pf has no divert), so there
// openair-divert is the split proxy itself: for a ClientHello on a watched port it sends the decoy
// (desync.h has what and why) through a raw socket and only then writes the real ClientHello, in two
// pieces. The proxy owns the connection, so the decoy always goes first; that is what ByeDPI can't
// do on macOS.
//
// The decoy needs the connection's next sequence numbers. macOS reports them through TCP_INFO
// (not in the public headers, but the kernel answers it for any socket). Raw sockets need root,
// which the engine has on macOS; without it the proxy still splits, just with no decoy.
//
// Android has no root, and ByeDPI does the disguising there. With --upstream (ByeDPI's SOCKS port)
// this proxy sends nothing of its own and only decides, per connection, between that and WARP.
//
// Usage: openair-divert [--listen ADDR] [--listen-port N] [--ttl N] [--split N] [--fake copy|clean|sni]
//                       [--port P ... | --all-ports] [--upstream HOST:PORT] [--fallback HOST:PORT [--memo FILE] [--stall SECONDS]]
//                       [--udp-junk N]   (-1 for no decoys ahead of a new UDP flow)
//                       [--udp-steer TTL]   (try a few ports for each new UDP flow, see race.h)
//                       [--debug 0|1|2]
//
// With --fallback (WARP's local SOCKS port), a connection Unblock can't open goes through WARP
// instead, without the app noticing: see handle().

#define _GNU_SOURCE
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
#include <time.h>
#include <unistd.h>
#include "desync.h"
#include "race.h"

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
static struct sockaddr_in g_fallback;
static int g_haveFallback;
static struct sockaddr_in g_upstream;
static int g_haveUpstream;
// how long something the app sent may go unanswered on Unblock before the place counts as blocked
static int g_stallMs = 10000;

// macOS, while a tunnel holds the default route (the engine's own, for every program): the
// interface our connections leave by, or they would come straight back in through the tunnel.
static unsigned g_outIf;

static void leaveBy(int s, const struct sockaddr *to) {
#ifdef __APPLE__
    if (!g_outIf) return;
    if (to->sa_family == AF_INET) {
        if ((ntohl(((const struct sockaddr_in *)to)->sin_addr.s_addr) >> 24) == 127) return;
        setsockopt(s, IPPROTO_IP, IP_BOUND_IF, &g_outIf, sizeof(g_outIf));
    } else if (to->sa_family == AF_INET6) {
        if (IN6_IS_ADDR_LOOPBACK(&((const struct sockaddr_in6 *)to)->sin6_addr)) return;
        setsockopt(s, IPPROTO_IPV6, IPV6_BOUND_IF, &g_outIf, sizeof(g_outIf));
    }
#else
    (void)s, (void)to;
#endif
}

// ---------------------------------------------------------------- socket helpers

static int waitFor(int fd, short events, int ms) {
    struct pollfd p = {.fd = fd, .events = events};
    int r;
    while ((r = poll(&p, 1, ms)) < 0 && errno == EINTR) {}
    return r > 0;
}

static int readWithin(int fd, void *buf, size_t n, int ms) {
    unsigned char *b = buf;
    while (n > 0) {
        if (!waitFor(fd, POLLIN, ms)) return -1;
        ssize_t k = read(fd, b, n);
        if (k <= 0) return -1;
        b += k;
        n -= (size_t)k;
    }
    return 0;
}
static int readFull(int fd, void *buf, size_t n) {
    return readWithin(fd, buf, n, 10000);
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
#ifdef SO_NOSIGPIPE
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
#endif
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
    leaveBy(s, to);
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

// IPv4 addresses first: the decoy can only be sent on IPv4, and the DNS fix works on IPv4. With WARP
// to fall back on, an address that doesn't answer gets less patience.
// Set when the last connectHost failed because the name didn't resolve: that says the network or
// DNS is down, not that the filter blocks the place.
static __thread int t_noName;

static int connectHost(const char *host, unsigned short port) {
    // with a backup waiting, long enough for one lost SYN to be sent again and no longer
    int ms = g_haveFallback ? 1500 : 8000;
    char service[8];
    snprintf(service, sizeof(service), "%u", port);
    struct addrinfo hints = {.ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM}, *list;
    t_noName = 0;
    if (getaddrinfo(host, service, &hints, &list) != 0) {
        t_noName = 1;
        return -1;
    }
    int s = -1;
    for (int family = 0; family < 2 && s < 0; family++) {
        for (struct addrinfo *a = list; a && s < 0; a = a->ai_next) {
            if ((a->ai_family == AF_INET) != (family == 0)) continue;
            s = connectWithin(a->ai_addr, a->ai_addrlen, ms);
        }
    }
    freeaddrinfo(list);
    return s;
}

// ---------------------------------------------------------------- the decoy

#ifdef __APPLE__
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

// `other`: the first data is not a ClientHello, so the decoy is the SSH-style opener.
static void sendDecoy(int up, const unsigned char *hello, unsigned n, int other) {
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
    if (other) {
        otherPayload(p + 40, n);
    } else if (opt.fakeClean == 2) {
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

#else
static void sendDecoy(int up, const unsigned char *hello, unsigned n, int other) {
    (void)up, (void)hello, (void)n, (void)other;
}
#endif

static int privateUp(int up) {
    struct sockaddr_storage a;
    socklen_t len = sizeof(a);
    if (getpeername(up, (struct sockaddr *)&a, &len) != 0) return 0;
    if (a.ss_family == AF_INET) return privateV4(ntohl(((struct sockaddr_in *)&a)->sin_addr.s_addr));
    if (a.ss_family != AF_INET6) return 0;
    const unsigned char *b = ((struct sockaddr_in6 *)&a)->sin6_addr.s6_addr;
    static const unsigned char loop[16] = {[15] = 1};
    return (b[0] & 0xFE) == 0xFC || (b[0] == 0xFE && (b[1] & 0xC0) == 0x80) || !memcmp(b, loop, 16);
}

// The client's first bytes: a watched ClientHello gets the decoy and goes out in two writes.
static int sendFirst(int up, unsigned short port, const unsigned char *d, unsigned n) {
    if (g_haveUpstream || !watched(port) || privateUp(up)) return writeAll(up, d, n);
    if (!isClientHello(d, n)) {
        if (opt.other && opt.decoy && n >= OTHER_MIN && port != 80 && port != 443 && !isHttpRequest(d, n)) {
            trace(2, "first data to port %u, %u bytes: opener ahead of it", port, n);
            sendDecoy(up, d, n, 1);
        }
        return writeAll(up, d, n);
    }
    trace(2, "ClientHello to port %u, %u bytes", port, n);
    if (opt.decoy) sendDecoy(up, d, n, 0);
    if (opt.split <= 0 || (unsigned)opt.split >= n) return writeAll(up, d, n);
    if (writeAll(up, d, (size_t)opt.split) != 0) return -1;
    return writeAll(up, d + opt.split, n - (size_t)opt.split);
}

// ---------------------------------------------------------------- SOCKS5

static void reply(int c, unsigned char code) {
    unsigned char r[10] = {5, code, 0, 1, 0, 0, 0, 0, 0, 0};
    writeAll(c, r, sizeof(r));
}

typedef struct {
    char host[256];
    unsigned short port;
} Target;

// Read a request. Returns 0 for CONNECT, 1 for UDP ASSOCIATE, or -1 with the reply sent.
static int socksRequest(int c, Target *t) {
    unsigned char b[262];
    if (readFull(c, b, 2) != 0 || b[0] != 5 || readFull(c, b + 2, b[1]) != 0) return -1;
    unsigned char noAuth[2] = {5, 0};
    if (writeAll(c, noAuth, 2) != 0) return -1;
    if (readFull(c, b, 4) != 0 || b[0] != 5) return -1;
    if (b[1] != 1 && b[1] != 3) { // CONNECT and UDP ASSOCIATE
        reply(c, 7);
        return -1;
    }
    int udp = b[1] == 3;
    switch (b[3]) {
    case 1:
        if (readFull(c, b, 4) != 0) return -1;
        inet_ntop(AF_INET, b, t->host, sizeof(t->host));
        break;
    case 4:
        if (readFull(c, b, 16) != 0) return -1;
        inet_ntop(AF_INET6, b, t->host, sizeof(t->host));
        break;
    case 3:
        if (readFull(c, b, 1) != 0 || readFull(c, t->host, b[0]) != 0) return -1;
        t->host[b[0]] = 0;
        break;
    default:
        reply(c, 8);
        return -1;
    }
    if (readFull(c, b, 2) != 0) return -1;
    t->port = getBE16(b);
    return udp;
}

// ---------------------------------------------------------------- UDP

// Games play their matches over UDP. Ahead of the first packet to each new place go the decoys
// from desync.h. The socket is ours, so setting its TTL needs no root.
static int g_udpJunk = 0;

// DNS, NTP and QUIC are what they say they are, and local places don't cross the filter.
static int udpDisguised(const struct sockaddr_in *to) {
    unsigned short port = ntohs(to->sin_port);
    uint32_t a = ntohl(to->sin_addr.s_addr);
    return g_udpJunk >= 0 && port != 53 && port != 123 && port != 443 && port != 853 && !privateV4(a) && !udpSkipped(a);
}

static int sameAddress(const struct sockaddr_in *a, const struct sockaddr_in *b) {
    return a->sin_addr.s_addr == b->sin_addr.s_addr && a->sin_port == b->sin_port;
}

static void disguise(int out, const struct sockaddr_in *to) {
    int ttl = 64, low = opt.ttl;
    socklen_t len = sizeof(ttl);
    getsockopt(out, IPPROTO_IP, IP_TTL, &ttl, &len);
    if (setsockopt(out, IPPROTO_IP, IP_TTL, &low, sizeof(low)) != 0) return;
    for (int i = 0; i < UDP_DECOYS; i++) {
        unsigned char m[STUN_LEN];
        stunRequest(m);
        sendto(out, m, sizeof(m), 0, (const struct sockaddr *)to, sizeof(*to));
    }
    setsockopt(out, IPPROTO_IP, IP_TTL, &ttl, sizeof(ttl));
    trace(1, "new udp flow to %s:%u, disguised", inet_ntoa(to->sin_addr), ntohs(to->sin_port));
}

static void leaveByUdp(int s) {
    struct sockaddr_in any = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(0x08080808)};
    leaveBy(s, (struct sockaddr *)&any);
}

// the places a faster route was found for, each with the socket that goes that way
#define UDP_ROUTES 8
typedef struct {
    struct sockaddr_in to;
    int fd;
} UdpRoute;

// One UDP association: datagrams from the app go out of one socket of ours, answers go back. With
// --udp-steer a place can get a socket of its own. It lasts as long as the app keeps the TCP
// connection that asked for it. IPv4 only.
static void handleUdp(int c) {
    UdpRoute route[UDP_ROUTES];
    int nRoute = 0, stun = 0;
    struct sockaddr_in seen[128];
    int nSeen = 0, next = 0;
    long sent = 0, got = 0;
    int in = socket(AF_INET, SOCK_DGRAM, 0), out = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in at = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t len = sizeof(at);
    if (in < 0 || out < 0 || bind(in, (struct sockaddr *)&at, sizeof(at)) != 0 || getsockname(in, (struct sockaddr *)&at, &len) != 0) {
        reply(c, 1);
        goto done;
    }
    leaveByUdp(out);
    unsigned char ok[10] = {5, 0, 0, 1, 127, 0, 0, 1};
    memcpy(ok + 8, &at.sin_port, 2);
    if (writeAll(c, ok, sizeof(ok)) != 0) goto done;

    struct sockaddr_in app = {0};
    static __thread unsigned char buf[65536 + 10];
    struct pollfd p[3 + UDP_ROUTES] = {{c, POLLIN, 0}, {in, POLLIN, 0}, {out, POLLIN, 0}};
    for (;;) {
        int r = poll(p, (nfds_t)(3 + nRoute), 5 * 60 * 1000);
        if (r == 0 || (r < 0 && errno != EINTR) || (p[0].revents & (POLLIN | POLLHUP | POLLERR))) break;
        if (r < 0) continue;
        if (p[1].revents & POLLIN) {
            struct sockaddr_in from;
            len = sizeof(from);
            ssize_t n = recvfrom(in, buf, sizeof(buf), 0, (struct sockaddr *)&from, &len);
            // RSV RSV FRAG ATYP ADDR PORT DATA; fragments and anything but IPv4 are dropped
            if (n >= 10 && buf[2] == 0 && buf[3] == 1) {
                app = from;
                struct sockaddr_in to = {.sin_family = AF_INET};
                memcpy(&to.sin_addr, buf + 4, 4);
                memcpy(&to.sin_port, buf + 8, 2);
                int known = 0;
                for (int i = 0; i < nSeen && !known; i++) known = sameAddress(&seen[i], &to);
                if (!known) {
                    seen[next] = to;
                    next = (next + 1) % 128;
                    if (nSeen < 128) nSeen++;
                    stun |= raceIsStun(buf + 10, (size_t)(n - 10));
                    int routed = 0;
                    for (int i = 0; i < nRoute; i++) routed |= sameAddress(&route[i].to, &to);
                    if (!routed && udpDisguised(&to)) {
                        int fd = stun || nRoute == UDP_ROUTES ? -1 : race(out, &to, leaveByUdp);
                        if (fd < 0) {
                            disguise(out, &to);
                        } else if (fd != out) {
                            route[nRoute] = (UdpRoute){to, fd};
                            p[3 + nRoute++] = (struct pollfd){fd, POLLIN, 0};
                        }
                    }
                }
                int via = out;
                for (int i = 0; i < nRoute; i++) {
                    if (sameAddress(&route[i].to, &to)) via = route[i].fd;
                }
                sent++;
                sendto(via, buf + 10, (size_t)(n - 10), 0, (struct sockaddr *)&to, sizeof(to));
            }
        }
        for (int i = 0; i <= nRoute; i++) {
            // a route found just now has no answer yet
            int fd = i ? route[i - 1].fd : out;
            if (!(p[2 + i].revents & POLLIN)) continue;
            struct sockaddr_in from;
            len = sizeof(from);
            ssize_t n = recvfrom(fd, buf + 10, sizeof(buf) - 10, 0, (struct sockaddr *)&from, &len);
            if (n >= 0 && app.sin_port) {
                got++;
                memset(buf, 0, 4);
                buf[3] = 1;
                memcpy(buf + 4, &from.sin_addr, 4);
                memcpy(buf + 8, &from.sin_port, 2);
                sendto(in, buf, (size_t)n + 10, 0, (struct sockaddr *)&app, sizeof(app));
            }
        }
    }
done:
    if (sent > 3 && nSeen) {
        char a[32];
        inet_ntop(AF_INET, &seen[0].sin_addr, a, sizeof(a));
        trace(got ? 2 : 1, "udp to %s:%u and %d more: %ld sent, %ld back", a, ntohs(seen[0].sin_port), nSeen - 1, sent, got);
    }
    if (in >= 0) close(in);
    if (out >= 0) close(out);
    for (int i = 0; i < nRoute; i++) close(route[i].fd);
}

// ---------------------------------------------------------------- falling back to WARP

// Where Unblock couldn't get through but WARP could. Connections there try WARP first until the
// entry runs out, then Unblock gets another go, in case the filter has changed its mind.
#define MEMO_SLOTS 1024
#define MEMO_SECONDS (30 * 60)
// A failure the app saw (a connection cut or left hanging part way) costs it a retry every time
// Unblock gets another go, so those places stay on WARP for a day.
#define MEMO_LONG (24 * 60 * 60)

static struct {
    char host[256];
    time_t until;
} g_memo[MEMO_SLOTS];
static pthread_mutex_t g_memoLock = PTHREAD_MUTEX_INITIALIZER;
static const char *g_memoFile;

static unsigned memoSlot(const char *host) {
    unsigned h = 2166136261u;
    for (const char *p = host; *p; p++) h = (h ^ (unsigned char)*p) * 16777619u;
    return h % MEMO_SLOTS;
}

static void saveMemo(void);

// A day-long entry that is still being used stays: going back to Unblock there would cost the app
// another failure, so that only happens once the place has gone unused for a day.
static int memoHas(const char *key) {
    unsigned i = memoSlot(key);
    time_t now = time(NULL);
    if (strcmp(g_memo[i].host, key) || g_memo[i].until <= now) return 0;
    time_t left = g_memo[i].until - now;
    if (left > MEMO_SECONDS && left < MEMO_LONG - 3600) {
        g_memo[i].until = now + MEMO_LONG;
        saveMemo();
    }
    return 1;
}

// The web ports carry everything, so one bad site says nothing about the next. On any other port a
// failure the app saw is most likely the filter knowing the protocol, whichever server it is.
static const char *portKey(const Target *t, char *buf, size_t size) {
    if (t->port == 80 || t->port == 443) return NULL;
    snprintf(buf, size, ":%u", t->port);
    return buf;
}

static int remembered(const Target *t) {
    char buf[16];
    const char *port = portKey(t, buf, sizeof(buf));
    pthread_mutex_lock(&g_memoLock);
    int hit = memoHas(t->host) || (port && memoHas(port));
    pthread_mutex_unlock(&g_memoLock);
    return hit;
}

static void saveMemo(void) {
    if (!g_memoFile) return;
    char tmp[1100];
    snprintf(tmp, sizeof(tmp), "%s.new", g_memoFile);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    time_t now = time(NULL);
    for (int i = 0; i < MEMO_SLOTS; i++)
        if (g_memo[i].until > now) fprintf(f, "%lld %s\n", (long long)g_memo[i].until, g_memo[i].host);
    fclose(f);
    rename(tmp, g_memoFile);
}

static void loadMemo(void) {
    FILE *f = g_memoFile ? fopen(g_memoFile, "r") : NULL;
    if (!f) return;
    long long until;
    char host[256];
    time_t now = time(NULL);
    while (fscanf(f, "%lld %255s", &until, host) == 2) {
        if (until <= now || until > now + MEMO_LONG) continue;
        unsigned i = memoSlot(host);
        snprintf(g_memo[i].host, sizeof(g_memo[i].host), "%s", host);
        g_memo[i].until = (time_t)until;
    }
    fclose(f);
}

static void memoSet(const char *key, int seconds) {
    unsigned i = memoSlot(key);
    time_t until = time(NULL) + seconds;
    int same = !strcmp(g_memo[i].host, key);
    if (seconds && !(same && g_memo[i].until >= until)) {
        snprintf(g_memo[i].host, sizeof(g_memo[i].host), "%s", key);
        g_memo[i].until = until;
    } else if (!seconds && same) {
        g_memo[i].until = 0;
    }
}

// Send this place through WARP for the next `seconds`, or forget it with 0.
static void remember(const Target *t, int seconds) {
    char buf[16];
    const char *port = portKey(t, buf, sizeof(buf));
    pthread_mutex_lock(&g_memoLock);
    memoSet(t->host, seconds);
    if (seconds > MEMO_SECONDS && port) memoSet(port, seconds);
    if (seconds != MEMO_SECONDS) saveMemo();
    pthread_mutex_unlock(&g_memoLock);
}

static int parseAddress(const char *s, struct sockaddr_in *to) {
    char host[64];
    const char *colon = strrchr(s, ':');
    if (!colon || colon - s >= (long)sizeof(host)) return 0;
    memcpy(host, s, (size_t)(colon - s));
    host[colon - s] = 0;
    to->sin_family = AF_INET;
    to->sin_port = htons((uint16_t)atoi(colon + 1));
    return inet_pton(AF_INET, host, &to->sin_addr) == 1 && to->sin_port != 0;
}

// Local and campus places never go to WARP: they don't cross the filter, and WARP can't reach them.
static int localTarget(const Target *t) {
    struct in_addr a;
    // 198.18.0.0/15 is where a local VPN keeps its own made-up addresses
    if (inet_pton(AF_INET, t->host, &a) == 1) return privateV4(ntohl(a.s_addr)) || (ntohl(a.s_addr) >> 17) == (0xC6120000u >> 17);
    size_t n = strlen(t->host);
    return !strcmp(t->host, "localhost") || (n > 6 && !strcmp(t->host + n - 6, ".local"));
}

// A connection to the target through a local SOCKS port: WARP's, or ByeDPI's. Names go as names, so
// WARP looks them up itself, past the filter.
// `ms`: how long the proxy gets to reach the place and say so.
static int connectThrough(const struct sockaddr_in *via, const Target *t, int ms) {
    int s = connectWithin((const struct sockaddr *)via, sizeof(*via), 2000);
    if (s < 0) return -1;
    unsigned char b[300];
    size_t n = 0;
    struct in_addr v4;
    struct in6_addr v6;
    unsigned char hello[3] = {5, 1, 0};
    if (writeAll(s, hello, 3) != 0 || readFull(s, b, 2) != 0 || b[1] != 0) goto fail;
    b[n++] = 5;
    b[n++] = 1;
    b[n++] = 0;
    if (inet_pton(AF_INET, t->host, &v4) == 1) {
        b[n++] = 1;
        memcpy(b + n, &v4, 4);
        n += 4;
    } else if (inet_pton(AF_INET6, t->host, &v6) == 1) {
        b[n++] = 4;
        memcpy(b + n, &v6, 16);
        n += 16;
    } else {
        size_t len = strlen(t->host);
        b[n++] = 3;
        b[n++] = (unsigned char)len;
        memcpy(b + n, t->host, len);
        n += len;
    }
    putBE16(b + n, t->port);
    n += 2;
    if (writeAll(s, b, n) != 0 || readWithin(s, b, 4, ms) != 0 || b[1] != 0) goto fail;
    size_t rest = b[3] == 1 ? 6 : b[3] == 4 ? 18 : 0;
    if (b[3] == 3) {
        if (readFull(s, b, 1) != 0) goto fail;
        rest = (size_t)b[0] + 2;
    }
    if (!rest || readFull(s, b, rest) != 0) goto fail;
    return s;
fail:
    close(s);
    return -1;
}

enum { UNBLOCK, WARP };
static const char *pathName[] = {"Unblock", "WARP"};

static int openPath(int path, const Target *t) {
    if (path == WARP) return connectThrough(&g_fallback, t, 10000);
    // with a backup waiting, Unblock gets long enough for one lost SYN to be sent again and no longer
    return g_haveUpstream ? connectThrough(&g_upstream, t, g_haveFallback ? 2500 : 10000) : connectHost(t->host, t->port);
}


// Sends the app's first message on the path and reads the server's first answer into ans. Returns
// its length, 0 if the server closed first, -1 on a reset or no answer in time. A TLS server
// answers a hello at once, so that gets 5 seconds. HTTP may keep a request waiting (long polling)
// and gets no limit. Anything else gets the stall time on Unblock: a filter that knows a game's
// protocol may just leave it hanging.
static ssize_t tryFirst(int path, int up, const Target *t, const unsigned char *first, unsigned n,
                        unsigned char *ans, size_t size) {
    int sent = path == WARP ? writeAll(up, first, n) : sendFirst(up, t->port, first, n);
    if (sent != 0) return -1;
    int wait = isClientHello(first, n) ? 5000 : path == WARP || isHttpRequest(first, n) ? -1 : g_stallMs;
    if (!waitFor(up, POLLIN, wait)) return -1;
    ssize_t m = read(up, ans, size);
    return m < 0 ? -1 : m;
}

// Whether the answer is the server's own: a TLS hello must get a TLS handshake back, not the
// filter's block page or an alert, and nothing may be the block page.
static int goodAnswer(const unsigned char *first, unsigned n, const unsigned char *ans, ssize_t m) {
    if (m <= 0) return 0;
    if (isClientHello(first, n)) return m >= 2 && ans[0] == 0x16 && ans[1] == 0x03;
    return !memmem(ans, (size_t)m, "Web Page Blocked", 16);
}

static long long nowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}


// Copies both ways until both sides are done. Returns 1 if the server's side (b) broke off with a
// reset, and counts what it sent in *fromB. With `watch`, a place where something the app sent
// goes that long without any answer is remembered for WARP: some filters stop delivering instead
// of resetting, and the connection can't be moved, but the app's next one can.
static int relay(int a, int b, long long *fromB, const Target *watch) {
    unsigned char buf[65536];
    struct pollfd p[2] = {{.fd = a, .events = POLLIN}, {.fd = b, .events = POLLIN}};
    int open[2] = {1, 1};
    long long waiting = 0;
    while (open[0] || open[1]) {
        int r = poll(p, 2, watch ? 1000 : -1);
        if (r < 0) {
            if (errno == EINTR) continue;
            return 0;
        }
        if (watch && waiting && nowMs() - waiting >= g_stallMs) {
            trace(1, "%s:%u: no answer on Unblock for %d s, sending it through WARP next time", watch->host, watch->port,
                  g_stallMs / 1000);
            remember(watch, MEMO_LONG);
            watch = NULL;
        }
        for (int i = 0; i < 2; i++) {
            if (!open[i] || !(p[i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            ssize_t n = read(p[i].fd, buf, sizeof(buf));
            if (n < 0) return i == 1 && (errno == ECONNRESET || errno == ETIMEDOUT);
            if (n == 0) {
                open[i] = 0;
                p[i].events = 0;
                p[i].fd = -1;
                shutdown(i ? a : b, SHUT_WR);
                continue;
            }
            if (i == 1 && fromB) *fromB += n;
            if (i == 1) waiting = 0;
            else if (!waiting) waiting = nowMs();
            if (writeAll(i ? a : b, buf, (size_t)n) != 0) return 0;
        }
    }
    return 0;
}

// One connection. Without a fallback: connect, send the first message with the decoy, relay. With
// one, Unblock goes first (WARP for places that needed it before), and if the connection fails or
// the server's first answer isn't its own, WARP gets the same first message. The app only ever sees
// the path that worked.
static void handle(int c, const Target *t) {
    int fallback = g_haveFallback && !localTarget(t);
    int path = fallback && remembered(t) ? WARP : UNBLOCK;
    int up = openPath(path, t), tries = 1, noName = 0;
    if (up >= 0 && path == UNBLOCK && !g_haveUpstream && privateUp(up)) fallback = 0;
    if (up < 0 && fallback) {
        trace(1, "%s:%u: %s did not connect, trying %s", t->host, t->port, pathName[path], pathName[!path]);
        noName = path == UNBLOCK && !g_haveUpstream && t_noName;
        path = !path;
        up = openPath(path, t);
        tries = 2;
    }
    if (up < 0) {
        trace(1, "could not connect to %s:%u", t->host, t->port);
        reply(c, 5);
        return;
    }
    reply(c, 0);
    trace(2, "%s:%u: connected through %s", t->host, t->port, pathName[path]);

    // a ClientHello arrives at once; on a protocol where the server speaks first, just relay
    struct pollfd pf[2] = {{c, POLLIN, 0}, {up, POLLIN, 0}};
    if (!(poll(pf, 2, 3000) > 0 && (pf[0].revents & POLLIN) && !pf[1].revents)) {
        trace(2, "%s:%u: the app sent nothing first", t->host, t->port);
        relay(c, up, NULL, NULL);
        close(up);
        return;
    }
    static __thread unsigned char first[16384], ans[16384];
    ssize_t n = read(c, first, sizeof(first));
    if (n <= 0) {
        close(up);
        return;
    }
    // a ClientHello too big for one packet (the post-quantum ones are) can arrive in pieces: the
    // server answers nothing until it has all of it
    if (isClientHello(first, (unsigned)n)) {
        ssize_t want = 5 + ((first[3] << 8) | first[4]);
        while (n < want && n < (ssize_t)sizeof(first) && waitFor(c, POLLIN, 2000)) {
            ssize_t k = read(c, first + n, sizeof(first) - (size_t)n);
            if (k <= 0) break;
            n += k;
        }
    }
    if (!fallback) {
        if (sendFirst(up, t->port, first, (unsigned)n) == 0) relay(c, up, NULL, NULL);
        close(up);
        return;
    }

    long long asked = nowMs();
    ssize_t m = tryFirst(path, up, t, first, (unsigned)n, ans, sizeof(ans));
    int good = goodAnswer(first, (unsigned)n, ans, m);
    trace(2, "%s:%u: %s first message of %zd bytes, %s answered %zd bytes in %lld ms", t->host, t->port,
          isClientHello(first, (unsigned)n) ? "TLS" : "other", n, pathName[path], m, nowMs() - asked);
    if (!good && tries == 1) {
        trace(1, "%s:%u: %s failed (%s), trying %s", t->host, t->port, pathName[path],
              m < 0 ? "reset or no answer" : m == 0 ? "closed" : "not the server's answer", pathName[!path]);
        close(up);
        path = !path;
        tries = 2;
        up = openPath(path, t);
        if (up < 0) return;
        m = tryFirst(path, up, t, first, (unsigned)n, ans, sizeof(ans));
        good = goodAnswer(first, (unsigned)n, ans, m);
    }
    if (good && tries == 2 && !noName) remember(t, path == WARP ? MEMO_SECONDS : 0);
    if (m <= 0 || writeAll(c, ans, (size_t)m) != 0) {
        close(up);
        return;
    }

    // a connection the filter cuts once it's under way can't be moved, but the next one can. TLS is
    // left out of the stall watch: its clients send things nobody answers.
    long long since = nowMs(), got = m;
    int cut = relay(c, up, &got, path == UNBLOCK && !isClientHello(first, (unsigned)n) ? t : NULL);
    trace(2, "%s:%u: %s on %s after %lld s, %lld bytes from the server", t->host, t->port, cut ? "cut off" : "ended",
          pathName[path], (nowMs() - since) / 1000, got);
    if (cut && path == UNBLOCK && nowMs() - since < 20000 && got < (1 << 20)) {
        trace(1, "%s:%u: cut off early on Unblock, sending it through WARP next time", t->host, t->port);
        remember(t, MEMO_LONG);
    }
    close(up);
}

static void *serve(void *arg) {
    int c = (int)(intptr_t)arg;
    Target t;
    int kind = socksRequest(c, &t);
    if (kind == 0) handle(c, &t);
    else if (kind == 1) handleUdp(c);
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
        } else if (!used && !strcmp(argv[i], "--fallback") && i + 1 < argc) {
            if (!parseAddress(argv[i + 1], &g_fallback)) {
                fprintf(stderr, "openair-divert: --fallback wants an IPv4 address and port, like 127.0.0.1:1090\n");
                return 2;
            }
            g_haveFallback = 1;
            used = 2;
        } else if (!used && !strcmp(argv[i], "--upstream") && i + 1 < argc) {
            if (!parseAddress(argv[i + 1], &g_upstream)) {
                fprintf(stderr, "openair-divert: --upstream wants an IPv4 address and port, like 127.0.0.1:1080\n");
                return 2;
            }
            g_haveUpstream = 1;
            used = 2;
        } else if (!used && !strcmp(argv[i], "--udp-junk") && i + 1 < argc) {
            g_udpJunk = atoi(argv[i + 1]);
            used = 2;
        } else if (!used && !strcmp(argv[i], "--udp-steer") && i + 1 < argc) {
            raceTtl = atoi(argv[i + 1]);
            used = 2;
        } else if (!used && !strcmp(argv[i], "--out-if") && i + 1 < argc) {
            g_outIf = if_nametoindex(argv[i + 1]);
            used = 2;
        } else if (!used && !strcmp(argv[i], "--stall") && i + 1 < argc) {
            g_stallMs = atoi(argv[i + 1]) * 1000;
            used = 2;
        } else if (!used && !strcmp(argv[i], "--memo") && i + 1 < argc) {
            g_memoFile = argv[i + 1];
            used = 2;
        }
        if (!used) {
            fprintf(stderr, "openair-divert: unknown argument %s\n", argv[i]);
            return 2;
        }
        i += used;
    }
    defaultPorts();
    loadMemo();
    signal(SIGPIPE, SIG_IGN);

    if (!g_haveUpstream) g_raw = socket(AF_INET, SOCK_RAW, IPPROTO_RAW);
    if (g_haveUpstream) {
    } else if (g_raw >= 0) {
        int on = 1;
        setsockopt(g_raw, IPPROTO_IP, IP_HDRINCL, &on, sizeof(on));
        struct sockaddr_in any = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(0x08080808)};
        leaveBy(g_raw, (struct sockaddr *)&any);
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
    printf("openair-divert running (proxy on %s:%d%s%s)\n", g_listen, g_listenPort,
           g_haveUpstream ? ", through the split proxy" : g_raw >= 0 ? "" : ", no decoys",
           g_haveFallback ? ", WARP for what Unblock can't open" : "");
    fflush(stdout);

    for (;;) {
        int c = accept(ls, NULL, NULL);
        if (c < 0) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            fprintf(stderr, "openair-divert: accept failed: %s\n", strerror(errno));
            return 1;
        }
#ifdef SO_NOSIGPIPE
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
#endif
        setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
        pthread_t t;
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
        if (pthread_create(&t, &attr, serve, (void *)(intptr_t)c) != 0) close(c);
        pthread_attr_destroy(&attr);
    }
}
