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

// openair-divert for Linux: a firewall rule (nftables, or iptables where nft is missing) queues the
// first packets of each connection to a watched port; this reads them over netlink (NFQUEUE), hands
// each to desync() (desync.h has what it does and why), sends what it emits through raw sockets and
// drops the original. Its own packets carry a firewall mark so the rule lets them pass.
//
// The rule uses "bypass": if this program dies without cleaning up, packets go out untouched instead
// of being dropped. It removes the rule on SIGTERM/SIGINT, and with --watch-stdin when its input
// closes (the engine holds that pipe, so the rule goes when the engine does).
//
// Usage: openair-divert [--ttl N] [--split N] [--fake copy|clean|sni] [--port P ... | --all-ports] [--queue N]
//                       [--other-decoy] [--udp-port LO-HI ...] [--udp-junk N] [--udp-steer TTL]
//                       [--reroute PORT --warp HOST:PORT] [--watch-stdin] [--debug 0|1|2]
// Needs root (the engine starts it through pkexec, or directly when it runs as root itself).

#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/netfilter.h>
#include <linux/netfilter/nfnetlink.h>
#include <linux/netfilter/nfnetlink_queue.h>
#include <linux/netfilter_ipv4.h>
#include <linux/netlink.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "desync.h"

#define STEER_CTX int // nothing to carry: the raw sockets take the address from the packet
static uint64_t steerNow(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000u + (uint64_t)t.tv_nsec / 1000u;
}
#include "steer.h"

#define MARK 0x20000000u
#define PROBE_MARK 0x60000000u // ours too, and not to be seen by connection tracking
#define TABLE "openair_divert"
#define BACKUP_TABLE "openair_backup"
#define CHAIN "OPENAIR_DIVERT"

static int g_queue = 3313;
static struct {
    unsigned lo, hi;
} g_udp[16];
static int g_nUdp = 0, g_udpJunk = 0;
static int g_watchStdin = 0;
static int g_nl = -1, g_raw4 = -1, g_raw6 = -1, g_probe = -1;
static unsigned g_nlSeq = 0;
static int g_useNft = 0;
static volatile sig_atomic_t g_stop = 0;

static void onSignal(int sig) {
    (void)sig;
    g_stop = 1;
}

// ---------------------------------------------------------------- firewall rule

// Run a command, feeding it `input` if given. Returns its exit status (-1 if it could not run).
static int run(char *const argv[], const char *input) {
    int fds[2] = {-1, -1};
    if (input && pipe(fds) != 0) return -1;
    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        if (input) {
            dup2(fds[0], 0);
            close(fds[0]);
            close(fds[1]);
        }
        if (opt.debug < 2) {
            int null = open("/dev/null", O_WRONLY);
            if (null >= 0) {
                dup2(null, 1);
                dup2(null, 2);
            }
        }
        execvp(argv[0], argv);
        _exit(127);
    }
    if (input) {
        close(fds[0]);
        ssize_t left = (ssize_t)strlen(input);
        const char *p = input;
        while (left > 0) {
            ssize_t n = write(fds[1], p, (size_t)left);
            if (n <= 0) break;
            p += n;
            left -= n;
        }
        close(fds[1]);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

// The watched ports as ranges, "443, 5222-5223" for nft (sep "-", join ", ") or "443,5222:5223" for
// iptables multiport (sep ":", join ","). For iptables, `from` and `units` page through the list,
// since multiport takes at most 15 ports (a range counts as two). Returns the index to continue at.
static int portList(char *out, size_t size, const char *sep, const char *join, int from, int units) {
    unsigned short p[128];
    int n = opt.nports;
    memcpy(p, opt.ports, sizeof(p[0]) * (size_t)n);
    for (int i = 1; i < n; i++) {
        for (int j = i; j > 0 && p[j - 1] > p[j]; j--) {
            unsigned short t = p[j];
            p[j] = p[j - 1];
            p[j - 1] = t;
        }
    }
    size_t len = 0;
    int used = 0, i = from, first = 1;
    out[0] = 0;
    while (i < n) {
        int j = i;
        while (j + 1 < n && p[j + 1] <= p[j] + 1) j++;
        int cost = p[j] != p[i] ? 2 : 1;
        if (units && used + cost > units) break;
        used += cost;
        len += (size_t)snprintf(out + len, size - len, "%s%u", first ? "" : join, p[i]);
        if (p[j] != p[i]) len += (size_t)snprintf(out + len, size - len, "%s%u", sep, p[j]);
        first = 0;
        i = j + 1;
    }
    return i;
}

static void rulesDown(void) {
    char *nft[] = {"nft", "delete", "table", "inet", TABLE, NULL};
    run(nft, NULL);
    char *backup[] = {"nft", "delete", "table", "ip", BACKUP_TABLE, NULL};
    run(backup, NULL);
    const char *tools[] = {"iptables", "ip6tables"};
    for (int t = 0; t < 2; t++) {
        char *unhook[] = {(char *)tools[t], "-w", "-t", "mangle", "-D", "POSTROUTING", "-j", CHAIN, NULL};
        while (run(unhook, NULL) == 0) {}
        char *flush[] = {(char *)tools[t], "-w", "-t", "mangle", "-F", CHAIN, NULL};
        run(flush, NULL);
        char *drop[] = {(char *)tools[t], "-w", "-t", "mangle", "-X", CHAIN, NULL};
        run(drop, NULL);
    }
}

#define PRIVATE4 "10.0.0.0/8,127.0.0.0/8,172.16.0.0/12,192.168.0.0/16,169.254.0.0/16,100.64.0.0/10,224.0.0.0/3"
#define PRIVATE6 "fc00::/7,fe80::/10,ff00::/8,::1/128"

// The rule lines for the first packet of each new UDP flow to a --udp-port range.
static void nftUdp(char *out, size_t size, const char *queue) {
    size_t n = 0;
    out[0] = 0;
    for (int i = 0; i < g_nUdp && n < size; i++) {
        n += (size_t)snprintf(out + n, size - n, "    udp dport %u-%u ct original packets 1 queue num %s bypass\n", g_udp[i].lo,
                              g_udp[i].hi, queue);
    }
}

// The faster route (steer.h). A flow kept on its own port is seen once and then left to the kernel:
// its first real packet makes the connection tracking entry the rule above counts on. That is why
// the probes, which share its port, must not make one. A flow moved to a spare port never gets an
// entry of its own, so all its packets keep coming here to be rewritten, and what comes back to the
// spare port is caught on the way in.
static void nftSteer(char *out, size_t size, const char *queue) {
    snprintf(out, size,
             "  chain probes {\n"
             "    type filter hook output priority raw; policy accept;\n"
             "    meta mark & 0x%x == 0x%x notrack\n"
             "  }\n"
             "  chain pre {\n"
             "    type filter hook prerouting priority mangle; policy accept;\n"
             "    icmp type time-exceeded queue num %s bypass\n"
             "    meta nfproto ipv4 udp dport %u-%u queue num %s bypass\n"
             "  }\n",
             PROBE_MARK, PROBE_MARK, queue, STEER_POOL_LO, STEER_POOL_LO + STEER_POOL_N - 1, queue);
}

static int nftUp(int withUdp) {
    char ports[1024], match[1100], script[4096], mark[16], queue[16], udp[1536] = "", steer[768] = "";
    portList(ports, sizeof(ports), "-", ", ", 0, 0);
    if (opt.allPorts) snprintf(match, sizeof(match), "meta l4proto tcp");
    else snprintf(match, sizeof(match), "tcp dport { %s }", ports);
    snprintf(mark, sizeof(mark), "0x%x", MARK);
    snprintf(queue, sizeof(queue), "%d", g_queue);
    if (withUdp) nftUdp(udp, sizeof(udp), queue);
    if (steerTtl > 0) nftSteer(steer, sizeof(steer), queue);
    snprintf(script, sizeof(script),
             "table inet " TABLE " {\n"
             "  chain post {\n"
             "    type filter hook postrouting priority mangle; policy accept;\n"
             "    meta oiftype != ether return\n"
             "    meta mark & %s == %s return\n"
             "    ip daddr { " PRIVATE4 " } return\n"
             "    ip6 daddr { " PRIVATE6 " } return\n"
             "    %s ct original packets 1-6 queue num %s bypass\n"
             "%s"
             "  }\n"
             "%s"
             "}\n",
             mark, mark, match, queue, udp, steer);
    trace(1, "nft:\n%s", script);
    char *argv[] = {"nft", "-f", "-", NULL};
    return run(argv, script) == 0;
}

static int iptablesUp(const char *tool) {
    char mark[32], queue[16];
    snprintf(mark, sizeof(mark), "0x%x/0x%x", MARK, MARK);
    snprintf(queue, sizeof(queue), "%d", g_queue);
    char *create[] = {(char *)tool, "-w", "-t", "mangle", "-N", CHAIN, NULL};
    if (run(create, NULL) != 0) return 0;
    // a decoy sent into a VPN's tunnel would arrive as real data, so only physical links are touched
    const char *skip[] = {"lo", "tun+", "utun+", "wg+", "tailscale+", "ppp+", "zt+"};
    for (unsigned i = 0; i < sizeof(skip) / sizeof(*skip); i++) {
        char *rule[] = {(char *)tool, "-w", "-t", "mangle", "-A", CHAIN, "-o", (char *)skip[i], "-j", "RETURN", NULL};
        if (run(rule, NULL) != 0) return 0;
    }
    char *own[] = {(char *)tool, "-w", "-t", "mangle", "-A", CHAIN, "-m", "mark", "--mark", mark, "-j", "RETURN", NULL};
    if (run(own, NULL) != 0) return 0;
    char *local[] = {(char *)tool, "-w", "-t", "mangle", "-A", CHAIN, "-d", strcmp(tool, "ip6tables") ? PRIVATE4 : PRIVATE6,
                     "-j", "RETURN", NULL};
    if (run(local, NULL) != 0) return 0;
    if (opt.allPorts) {
        char *rule[] = {(char *)tool, "-w", "-t", "mangle", "-A", CHAIN, "-p", "tcp",
                        "-m", "connbytes", "--connbytes", "1:6", "--connbytes-dir", "original", "--connbytes-mode", "packets",
                        "-j", "NFQUEUE", "--queue-num", queue, "--queue-bypass", NULL};
        if (run(rule, NULL) != 0) return 0;
    }
    for (int at = 0; !opt.allPorts && at < opt.nports;) {
        char ports[256];
        at = portList(ports, sizeof(ports), ":", ",", at, 15);
        char *rule[] = {(char *)tool, "-w", "-t", "mangle", "-A", CHAIN, "-p", "tcp", "-m", "multiport", "--dports", ports,
                        "-m", "connbytes", "--connbytes", "1:6", "--connbytes-dir", "original", "--connbytes-mode", "packets",
                        "-j", "NFQUEUE", "--queue-num", queue, "--queue-bypass", NULL};
        if (run(rule, NULL) != 0) return 0;
    }
    for (int i = 0; i < g_nUdp && strcmp(tool, "ip6tables"); i++) {
        char range[32];
        snprintf(range, sizeof(range), "%u:%u", g_udp[i].lo, g_udp[i].hi);
        char *rule[] = {(char *)tool, "-w", "-t", "mangle", "-A", CHAIN, "-p", "udp", "--dport", range,
                        "-m", "connbytes", "--connbytes", "1:1", "--connbytes-dir", "original", "--connbytes-mode", "packets",
                        "-j", "NFQUEUE", "--queue-num", queue, "--queue-bypass", NULL};
        if (run(rule, NULL) != 0) trace(1, "%s did not take the UDP rule: games over UDP get no disguise", tool);
    }
    char *hook[] = {(char *)tool, "-w", "-t", "mangle", "-I", "POSTROUTING", "-j", CHAIN, NULL};
    return run(hook, NULL) == 0;
}

static int rulesUp(void) {
    rulesDown();
    if (nftUp(1)) {
        g_useNft = 1;
        return 1;
    }
    if (steerTtl > 0) {
        fprintf(stderr, "openair-divert: nft did not take the rules for the faster route, so it stays off\n");
        steerTtl = 0;
        rulesDown();
        if (nftUp(1)) {
            g_useNft = 1;
            return 1;
        }
    }
    if (g_nUdp) {
        rulesDown();
        if (nftUp(0)) {
            trace(1, "nft did not take the UDP rule: games over UDP get no disguise");
            g_useNft = 1;
            return 1;
        }
    }
    trace(1, "nft did not take the rule, trying iptables");
    rulesDown();
    if (!iptablesUp("iptables")) return 0;
    if (!iptablesUp("ip6tables")) trace(1, "ip6tables did not take the rule: IPv6 connections are left alone");
    return 1;
}

// ---------------------------------------------------------------- the WARP backup for every program
// With --reroute, nftables does the watching in a table of its own: a SYN sent again while the
// first has gone unanswered (the first is in `seen`, no longer in `recent`) puts that place in
// `warp` for ten minutes, and a server's SYN-ACK takes it off `seen`. New connections to a place in
// `warp` are redirected to the proxy below, which takes them through WARP's local SOCKS port. The
// connection that met the silence still fails; the app's next try gets through. A kernel or nft
// too old for these rules only loses the backup: the table is separate from Unblock's.

static unsigned short g_rrPort;
static struct sockaddr_in g_rrWarp;

static int backupUp(void) {
    char script[2048];
    snprintf(script, sizeof(script),
             "table ip " BACKUP_TABLE " {\n"
             "  set warp { type ipv4_addr . inet_service; flags timeout; timeout 10m; }\n"
             "  set seen { type ipv4_addr . inet_service; flags timeout; timeout 30s; }\n"
             "  set recent { type ipv4_addr . inet_service; flags timeout; timeout 1500ms; }\n"
             "  chain watch {\n"
             "    type filter hook output priority mangle; policy accept;\n"
             "    meta mark & 0x%x == 0x%x return\n"
             "    ip daddr { " PRIVATE4 " } return\n"
             "    tcp flags & (syn | ack) != syn return\n"
             "    ip daddr . tcp dport @seen ip daddr . tcp dport != @recent add @warp { ip daddr . tcp dport }\n"
             "    add @seen { ip daddr . tcp dport } add @recent { ip daddr . tcp dport }\n"
             "  }\n"
             "  chain answers {\n"
             "    type filter hook input priority mangle; policy accept;\n"
             "    tcp flags & (syn | ack) == syn | ack delete @seen { ip saddr . tcp sport }\n"
             "  }\n"
             "  chain turn {\n"
             "    type nat hook output priority -100; policy accept;\n"
             "    meta mark & 0x%x == 0x%x return\n"
             "    ip daddr { " PRIVATE4 " } return\n"
             "    ip daddr . tcp dport @warp redirect to :%u\n"
             "  }\n"
             "}\n",
             MARK, MARK, MARK, MARK, g_rrPort);
    trace(1, "nft:\n%s", script);
    char *argv[] = {"nft", "-f", "-", NULL};
    return run(argv, script) == 0;
}

static void backupForget(uint32_t dst, uint16_t port) {
    char elem[64];
    snprintf(elem, sizeof(elem), "{ %u.%u.%u.%u . %u }", dst >> 24, (dst >> 16) & 255, (dst >> 8) & 255, dst & 255, port);
    char *argv[] = {"nft", "delete", "element", "ip", BACKUP_TABLE, "warp", elem, NULL};
    run(argv, NULL);
    printf("backup: %u.%u.%u.%u:%u did not answer through WARP either, back to Unblock\n", dst >> 24, (dst >> 16) & 255,
           (dst >> 8) & 255, dst & 255, port);
    fflush(stdout);
}

// Each place once, the first time it goes through WARP after a quiet spell.
static void backupSay(uint32_t dst, uint16_t port) {
    static struct {
        uint32_t dst;
        uint16_t port;
        time_t at;
    } told[64];
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    time_t now = time(NULL);
    pthread_mutex_lock(&lock);
    int i = (int)((dst ^ port) % 64);
    int fresh = told[i].dst != dst || told[i].port != port || now - told[i].at > 600;
    told[i].dst = dst;
    told[i].port = port;
    told[i].at = now;
    pthread_mutex_unlock(&lock);
    if (!fresh) return;
    printf("backup: %u.%u.%u.%u:%u did not answer, sending it through WARP\n", dst >> 24, (dst >> 16) & 255, (dst >> 8) & 255,
           dst & 255, port);
    fflush(stdout);
}

static int recvAll(int s, unsigned char *b, size_t n) {
    for (size_t got = 0; got < n;) {
        ssize_t r = recv(s, b + got, n - got, 0);
        if (r <= 0) return -1;
        got += (size_t)r;
    }
    return 0;
}

static int viaWarp(uint32_t dst, uint16_t port) {
    int s = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (s < 0) return -1;
    struct timeval tv = {2, 0};
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    if (connect(s, (struct sockaddr *)&g_rrWarp, sizeof(g_rrWarp)) != 0) goto fail;
    tv.tv_sec = 10;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    unsigned char b[32] = {5, 1, 0};
    if (send(s, b, 3, MSG_NOSIGNAL) != 3 || recvAll(s, b, 2) || b[1] != 0) goto fail;
    b[0] = 5, b[1] = 1, b[2] = 0, b[3] = 1;
    putBE32(b + 4, dst);
    putBE16(b + 8, port);
    if (send(s, b, 10, MSG_NOSIGNAL) != 10 || recvAll(s, b, 4) || b[1] != 0) goto fail;
    size_t rest = b[3] == 1 ? 6 : b[3] == 4 ? 18 : 0;
    if (b[3] == 3) {
        if (recvAll(s, b, 1)) goto fail;
        rest = (size_t)b[0] + 2;
    }
    if (!rest || recvAll(s, b, rest)) goto fail;
    tv.tv_sec = 0;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    return s;
fail:
    close(s);
    return -1;
}

static void pipeBoth(int a, int b) {
    char *buf = malloc(32768);
    int open[2] = {1, 1};
    while (buf && (open[0] || open[1])) {
        struct pollfd p[2] = {{.fd = open[0] ? a : -1, .events = POLLIN}, {.fd = open[1] ? b : -1, .events = POLLIN}};
        if (poll(p, 2, -1) < 0) {
            if (errno == EINTR) continue;
            break;
        }
        for (int side = 0; side < 2; side++) {
            if (!open[side] || !(p[side].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            int from = side ? b : a, to = side ? a : b;
            ssize_t n = recv(from, buf, 32768, 0);
            if (n < 0) goto done;
            if (n == 0) {
                shutdown(to, SHUT_WR);
                open[side] = 0;
                continue;
            }
            for (ssize_t sent = 0; sent < n;) {
                ssize_t m = send(to, buf + sent, (size_t)(n - sent), MSG_NOSIGNAL);
                if (m <= 0) goto done;
                sent += m;
            }
        }
    }
done:
    free(buf);
}

static void *backupServe(void *arg) {
    int c = (int)(intptr_t)arg;
    struct sockaddr_in to;
    socklen_t tl = sizeof(to);
    if (getsockopt(c, SOL_IP, SO_ORIGINAL_DST, &to, &tl) != 0) {
        close(c);
        return NULL;
    }
    uint32_t dst = ntohl(to.sin_addr.s_addr);
    uint16_t port = ntohs(to.sin_port);
    int w = viaWarp(dst, port);
    if (w < 0) {
        backupForget(dst, port);
        struct linger l = {1, 0};
        setsockopt(c, SOL_SOCKET, SO_LINGER, &l, sizeof(l));
        close(c);
        return NULL;
    }
    backupSay(dst, port);
    int on = 1;
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
    setsockopt(w, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
    pipeBoth(c, w);
    close(w);
    close(c);
    return NULL;
}

static void *backupAccept(void *arg) {
    int l = (int)(intptr_t)arg;
    for (;;) {
        int c = accept4(l, NULL, NULL, SOCK_CLOEXEC);
        if (c < 0) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            usleep(100000);
            continue;
        }
        pthread_t t;
        pthread_attr_t at;
        pthread_attr_init(&at);
        pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
        pthread_attr_setstacksize(&at, 128 * 1024);
        if (pthread_create(&t, &at, backupServe, (void *)(intptr_t)c) != 0) close(c);
        pthread_attr_destroy(&at);
    }
    return NULL;
}

static void backupStart(void) {
    int l = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    int on = 1;
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(g_rrPort), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    if (l < 0 || setsockopt(l, SOL_SOCKET, SO_REUSEADDR, &on, sizeof(on)) || bind(l, (struct sockaddr *)&a, sizeof(a)) ||
        listen(l, SOMAXCONN)) {
        fprintf(stderr, "openair-divert: port %u is taken, so programs that skip the system proxy get no WARP backup\n", g_rrPort);
        if (l >= 0) close(l);
        return;
    }
    if (!backupUp()) {
        fprintf(stderr, "openair-divert: nft did not take the backup rules, so programs that skip the system proxy get no WARP backup\n");
        close(l);
        return;
    }
    pthread_t t;
    if (pthread_create(&t, NULL, backupAccept, (void *)(intptr_t)l) != 0) {
        close(l);
        return;
    }
    pthread_detach(t);
}

static int backupOption(int i, int argc, char **argv) {
    if (i + 1 >= argc) return 0;
    if (!strcmp(argv[i], "--reroute")) {
        g_rrPort = (unsigned short)atoi(argv[i + 1]);
        return 2;
    }
    if (!strcmp(argv[i], "--warp")) {
        char host[64];
        snprintf(host, sizeof(host), "%s", argv[i + 1]);
        char *colon = strrchr(host, ':');
        if (!colon) return 0;
        *colon = 0;
        g_rrWarp.sin_family = AF_INET;
        g_rrWarp.sin_port = htons((uint16_t)atoi(colon + 1));
        if (inet_pton(AF_INET, host, &g_rrWarp.sin_addr) != 1) return 0;
        return 2;
    }
    return 0;
}

// ---------------------------------------------------------------- NFQUEUE over netlink

typedef struct {
    unsigned char b[512];
    unsigned len;
} Msg;

static void msgStart(Msg *m, uint16_t type, uint16_t flags) {
    memset(m, 0, sizeof(*m));
    struct nlmsghdr *h = (struct nlmsghdr *)m->b;
    h->nlmsg_type = (uint16_t)((NFNL_SUBSYS_QUEUE << 8) | type);
    h->nlmsg_flags = (uint16_t)(NLM_F_REQUEST | flags);
    h->nlmsg_seq = ++g_nlSeq;
    struct nfgenmsg *g = (struct nfgenmsg *)(m->b + NLMSG_HDRLEN);
    g->nfgen_family = AF_UNSPEC;
    g->version = NFNETLINK_V0;
    g->res_id = htons((uint16_t)g_queue);
    m->len = NLMSG_HDRLEN + NLMSG_ALIGN(sizeof(*g));
}

static void msgAttr(Msg *m, uint16_t type, const void *data, uint16_t n) {
    struct nlattr *a = (struct nlattr *)(m->b + m->len);
    a->nla_type = type;
    a->nla_len = (uint16_t)(NLA_HDRLEN + n);
    memcpy((unsigned char *)a + NLA_HDRLEN, data, n);
    m->len += NLA_ALIGN(a->nla_len);
}

static int msgSend(Msg *m) {
    ((struct nlmsghdr *)m->b)->nlmsg_len = m->len;
    return send(g_nl, m->b, m->len, 0) == (ssize_t)m->len ? 0 : -1;
}

// Send a config message and wait for the kernel's answer. Returns 0 or the kernel's errno.
static int configure(Msg *m) {
    if (msgSend(m) != 0) return errno;
    unsigned char buf[4096];
    for (;;) {
        ssize_t n = recv(g_nl, buf, sizeof(buf), 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return errno;
        }
        int left = (int)n;
        for (struct nlmsghdr *h = (struct nlmsghdr *)buf; NLMSG_OK(h, left); h = NLMSG_NEXT(h, left)) {
            if (h->nlmsg_type == NLMSG_ERROR && h->nlmsg_seq == g_nlSeq) {
                return -((struct nlmsgerr *)NLMSG_DATA(h))->error;
            }
        }
    }
}

static int queueOpen(void) {
    g_nl = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_NETFILTER);
    if (g_nl < 0) return errno;
    struct sockaddr_nl local = {.nl_family = AF_NETLINK};
    if (bind(g_nl, (struct sockaddr *)&local, sizeof(local)) != 0) return errno;
    int big = 4 << 20;
    setsockopt(g_nl, SOL_SOCKET, SO_RCVBUFFORCE, &big, sizeof(big));

    Msg m;
    struct nfqnl_msg_config_cmd cmd = {.command = NFQNL_CFG_CMD_BIND, .pf = 0};
    msgStart(&m, NFQNL_MSG_CONFIG, NLM_F_ACK);
    msgAttr(&m, NFQA_CFG_CMD, &cmd, sizeof(cmd));
    int e = configure(&m);
    if (e) return e;

    struct nfqnl_msg_config_params params = {.copy_range = htonl(MAXPACKET), .copy_mode = NFQNL_COPY_PACKET};
    uint32_t flags = htonl(NFQA_CFG_F_FAIL_OPEN), maxlen = htonl(4096);
    msgStart(&m, NFQNL_MSG_CONFIG, NLM_F_ACK);
    msgAttr(&m, NFQA_CFG_PARAMS, &params, sizeof(params));
    msgAttr(&m, NFQA_CFG_QUEUE_MAXLEN, &maxlen, sizeof(maxlen));
    msgAttr(&m, NFQA_CFG_FLAGS, &flags, sizeof(flags));
    msgAttr(&m, NFQA_CFG_MASK, &flags, sizeof(flags));
    return configure(&m);
}

static void verdict(uint32_t id, uint32_t v) {
    Msg m;
    struct nfqnl_msg_verdict_hdr h = {.verdict = htonl(v), .id = htonl(id)};
    msgStart(&m, NFQNL_MSG_VERDICT, 0);
    msgAttr(&m, NFQA_VERDICT_HDR, &h, sizeof(h));
    if (msgSend(&m) != 0) trace(1, "verdict for %u failed: %s", id, strerror(errno));
}

// Let a packet go on with other bytes in it.
static void verdictWith(uint32_t id, const unsigned char *packet, unsigned len) {
    static unsigned char b[MAXPACKET + 128];
    Msg m;
    struct nfqnl_msg_verdict_hdr h = {.verdict = htonl(NF_ACCEPT), .id = htonl(id)};
    msgStart(&m, NFQNL_MSG_VERDICT, 0);
    msgAttr(&m, NFQA_VERDICT_HDR, &h, sizeof(h));
    struct nlattr a = {.nla_type = NFQA_PAYLOAD, .nla_len = (uint16_t)(NLA_HDRLEN + len)};
    unsigned total = m.len + NLA_ALIGN(a.nla_len);
    if (len > MAXPACKET - NLA_HDRLEN) return verdict(id, NF_ACCEPT);
    ((struct nlmsghdr *)m.b)->nlmsg_len = total;
    memcpy(b, m.b, m.len);
    memcpy(b + m.len, &a, sizeof(a));
    memcpy(b + m.len + NLA_HDRLEN, packet, len);
    memset(b + m.len + a.nla_len, 0, total - m.len - a.nla_len);
    if (send(g_nl, b, total, 0) != (ssize_t)total) trace(1, "verdict for %u failed: %s", id, strerror(errno));
}

// ---------------------------------------------------------------- sending

static int rawSocket(int family, unsigned mark) {
    int s = socket(family, SOCK_RAW | SOCK_CLOEXEC, IPPROTO_RAW); // IPPROTO_RAW: we write the IP header
    if (s < 0) return -1;
    if (setsockopt(s, SOL_SOCKET, SO_MARK, &mark, sizeof(mark)) != 0) {
        close(s);
        return -1;
    }
    return s;
}

static int g_oif; // the interface the last packet was leaving by

// What we send has to leave where the packet it belongs to was leaving. The routes alone may say
// otherwise: with rules on, the default one goes into OpenAir's own tunnel.
static int rawSend(int s, const unsigned char *packet, unsigned len) {
    int v6 = (packet[0] >> 4) == 6;
    struct sockaddr_in to4 = {.sin_family = AF_INET};
    struct sockaddr_in6 to6 = {.sin6_family = AF_INET6};
    if (v6) memcpy(&to6.sin6_addr, packet + 24, 16);
    else memcpy(&to4.sin_addr, packet + 16, 4);
    union {
        struct cmsghdr h;
        unsigned char b[CMSG_SPACE(sizeof(struct in6_pktinfo))];
    } c;
    memset(&c, 0, sizeof(c));
    struct iovec v = {(void *)packet, len};
    struct msghdr m = {.msg_name = v6 ? (void *)&to6 : (void *)&to4, .msg_namelen = v6 ? sizeof(to6) : sizeof(to4), .msg_iov = &v, .msg_iovlen = 1};
    if (g_oif > 0) {
        struct in_pktinfo i4 = {.ipi_ifindex = g_oif};
        struct in6_pktinfo i6 = {.ipi6_ifindex = (unsigned)g_oif};
        size_t n = v6 ? sizeof(i6) : sizeof(i4);
        c.h.cmsg_level = v6 ? IPPROTO_IPV6 : IPPROTO_IP;
        c.h.cmsg_type = v6 ? IPV6_PKTINFO : IP_PKTINFO;
        c.h.cmsg_len = CMSG_LEN(n);
        memcpy(CMSG_DATA(&c.h), v6 ? (void *)&i6 : (void *)&i4, n);
        m.msg_control = c.b;
        m.msg_controllen = CMSG_SPACE(n);
    }
    return sendmsg(s, &m, 0) == (ssize_t)len;
}

static void emit(void *ctx, const char *what, unsigned char *packet, unsigned len, const Packet *k) {
    (void)ctx;
    if (!rawSend(k->v6 ? g_raw6 : g_raw4, packet, len)) trace(1, "send %s failed: %s (len %u, v6 %d)", what, strerror(errno), len, k->v6);
}

static void steerSend(unsigned char *p, unsigned len, int *ctx) {
    (void)ctx;
    int probe = p[8] <= steerTtl; // a real packet leaves with far more hops to go
    if (!rawSend(probe ? g_probe : g_raw4, p, len)) trace(1, "send steered failed: %s (len %u)", strerror(errno), len);
}

// ---------------------------------------------------------------- main loop

// One junk datagram ahead of a UDP flow: the flow's own IPv4 and UDP headers, another body, the
// decoy TTL. A UDP checksum of zero means "none" on IPv4.
static void sendJunk(const unsigned char *packet, unsigned hdr, const void *body, unsigned n) {
    static unsigned char junk[MAXPACKET];
    unsigned ihl = hdr - 8, total = hdr + n;
    if (total > sizeof(junk)) return;
    memcpy(junk, packet, hdr);
    memcpy(junk + hdr, body, n);
    putBE16(junk + 2, (uint16_t)total);
    junk[8] = (unsigned char)opt.ttl;
    junk[10] = junk[11] = 0;
    putBE16(junk + 10, fold(sum16(junk, ihl, 0)));
    putBE16(junk + ihl + 4, (uint16_t)(n + 8));
    junk[ihl + 6] = junk[ihl + 7] = 0;
    if (!rawSend(g_raw4, junk, total)) trace(1, "send junk failed: %s", strerror(errno));
}

// The first packet of a new UDP flow (the firewall rule sends up only that one): decoys go ahead
// of it, then it goes out as it is. IPv4 only, and not fragments.
// 1 if the packet was sent from here, or is held back until its route is known.
static int udpDisguise(unsigned char *p, unsigned len) {
    if (opt.passthru || g_udpJunk < 0 || len < 28 || (p[0] >> 4) != 4 || p[9] != 17 || (getBE16(p + 6) & 0x3FFF) != 0) return 0;
    unsigned ihl = (p[0] & 15u) * 4;
    if (ihl < 20 || len < ihl + 8 || privateV4(getBE32(p + 16)) || udpSkipped(getBE32(p + 16))) return 0;
    uint16_t sport = getBE16(p + ihl);
    int none = 0, steered = steerOut(p, len, ihl, &none, 1);
    if (steered == 1) return 1;
    if (steered == 2) {
        if (getBE16(p + ihl) == sport) return 0;
        steerSend(p, len, &none);
        return 1;
    }
    unsigned hdr = ihl + 8;
    trace(1, "new udp flow to port %u, disguised", getBE16(p + ihl + 2));
    for (int i = 0; i < UDP_DECOYS; i++) {
        unsigned char m[STUN_LEN];
        stunRequest(m);
        sendJunk(p, hdr, m, sizeof(m));
    }
    return 0;
}

// What the prerouting rules sent up: answers to probes end here, and what arrives for a spare port
// goes on to the game's own.
static void incoming(uint32_t id, unsigned char *p, unsigned len) {
    unsigned ihl = len ? (p[0] & 15u) * 4 : 0;
    if (steerTtl > 0 && ihl >= 20 && len >= ihl + 8 && (p[0] >> 4) == 4) {
        if (p[9] == 1 && steerIcmp(p, len)) return verdict(id, NF_DROP);
        if (p[9] == 17 && (getBE16(p + 6) & 0x1FFF) == 0 && steerIn(p, ihl)) return verdictWith(id, p, len);
    }
    verdict(id, NF_ACCEPT);
}

static void handle(struct nlmsghdr *h) {
    int left = (int)h->nlmsg_len - (int)NLMSG_SPACE(sizeof(struct nfgenmsg));
    struct nlattr *a = (struct nlattr *)((unsigned char *)NLMSG_DATA(h) + NLMSG_ALIGN(sizeof(struct nfgenmsg)));
    uint32_t id = 0;
    int haveId = 0, hook = 0;
    unsigned char *payload = NULL;
    unsigned plen = 0;
    while (left >= (int)NLA_HDRLEN && a->nla_len >= NLA_HDRLEN && (int)a->nla_len <= left) {
        unsigned char *d = (unsigned char *)a + NLA_HDRLEN;
        switch (a->nla_type & NLA_TYPE_MASK) {
        case NFQA_PACKET_HDR:
            id = ntohl(((struct nfqnl_msg_packet_hdr *)d)->packet_id);
            hook = ((struct nfqnl_msg_packet_hdr *)d)->hook;
            haveId = 1;
            break;
        case NFQA_IFINDEX_OUTDEV: {
            uint32_t oif;
            memcpy(&oif, d, sizeof(oif));
            g_oif = (int)ntohl(oif);
            break;
        }
        case NFQA_PAYLOAD:
            payload = d;
            plen = a->nla_len - NLA_HDRLEN;
            break;
        }
        left -= NLA_ALIGN(a->nla_len);
        a = (struct nlattr *)((unsigned char *)a + NLA_ALIGN(a->nla_len));
    }
    if (!haveId) return;
    if (hook == NF_INET_PRE_ROUTING) return incoming(id, payload, plen);
    int replaced = payload && desync(payload, plen, emit, NULL);
    if (payload && !replaced) {
        desyncOther(payload, plen, emit, NULL);
        replaced = udpDisguise(payload, plen);
    }
    verdict(id, replaced ? NF_DROP : NF_ACCEPT);
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc;) {
        int used = commonOption(i, argc, argv);
        if (!used && !strcmp(argv[i], "--queue") && i + 1 < argc) {
            g_queue = atoi(argv[i + 1]);
            used = 2;
        } else if (!used && !strcmp(argv[i], "--udp-port") && i + 1 < argc) {
            char *end;
            unsigned long lo = strtoul(argv[i + 1], &end, 10), hi = *end == '-' ? strtoul(end + 1, NULL, 10) : lo;
            if (lo && hi >= lo && hi <= 65535 && g_nUdp < 16) {
                g_udp[g_nUdp].lo = (unsigned)lo;
                g_udp[g_nUdp++].hi = (unsigned)hi;
            }
            used = 2;
        } else if (!used && !strcmp(argv[i], "--udp-junk") && i + 1 < argc) {
            g_udpJunk = atoi(argv[i + 1]);
            used = 2;
        } else if (!used && !strcmp(argv[i], "--udp-steer") && i + 1 < argc) {
            steerTtl = atoi(argv[i + 1]);
            used = 2;
        } else if (!used && !strcmp(argv[i], "--watch-stdin")) {
            g_watchStdin = 1;
            used = 1;
        } else if (!used) {
            used = backupOption(i, argc, argv);
        }
        if (!used) {
            fprintf(stderr, "openair-divert: unknown argument %s\n", argv[i]);
            return 2;
        }
        i += used;
    }
    defaultPorts();

    struct sigaction sa = {.sa_handler = onSignal};
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    if (geteuid() != 0) {
        fprintf(stderr, "openair-divert: needs root\n");
        return 1;
    }
    int e = queueOpen();
    if (e) {
        fprintf(stderr, "openair-divert: could not open netfilter queue %d: %s%s\n", g_queue, strerror(e),
                e == EBUSY ? " (another program holds it)" : "");
        return 1;
    }
    g_raw4 = rawSocket(AF_INET, MARK);
    g_raw6 = rawSocket(AF_INET6, MARK);
    if (steerTtl > 0) g_probe = rawSocket(AF_INET, PROBE_MARK);
    if (g_probe < 0) steerTtl = 0;
    if (g_raw4 < 0) {
        fprintf(stderr, "openair-divert: could not open a raw socket: %s\n", strerror(errno));
        return 1;
    }
    if (!rulesUp()) {
        rulesDown();
        fprintf(stderr, "openair-divert: could not add the firewall rule (needs nft, or iptables with NFQUEUE)\n");
        return 1;
    }
    if (g_rrPort && g_rrWarp.sin_port) backupStart();
    printf("openair-divert running (%s, queue %d)\n", g_useNft ? "nftables" : "iptables", g_queue);
    fflush(stdout);

    static unsigned char buf[MAXPACKET + 4096];
    struct pollfd fds[2] = {{.fd = g_nl, .events = POLLIN}, {.fd = 0, .events = POLLIN}};
    while (!g_stop) {
        int r = poll(fds, g_watchStdin ? 2 : 1, steerBusy() ? 2 : 1000);
        steerTick();
        if (r < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (g_watchStdin && fds[1].revents) {
            char c[64];
            if (read(0, c, sizeof(c)) <= 0) break; // the engine went away
        }
        if (!(fds[0].revents & POLLIN)) continue;
        ssize_t n = recv(g_nl, buf, sizeof(buf), MSG_DONTWAIT);
        if (n < 0) {
            if (errno == ENOBUFS) trace(1, "queue overflowed; those packets went out untouched");
            continue;
        }
        int left = (int)n;
        for (struct nlmsghdr *h = (struct nlmsghdr *)buf; NLMSG_OK(h, left); h = NLMSG_NEXT(h, left)) {
            if ((h->nlmsg_type & 0xFF) == NFQNL_MSG_PACKET && (h->nlmsg_type >> 8) == NFNL_SUBSYS_QUEUE) handle(h);
        }
    }

    rulesDown();
    close(g_nl);
    printf("openair-divert stopped\n");
    return 0;
}
