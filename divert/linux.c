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
//                       [--other-decoy] [--udp-port LO-HI ...] [--udp-junk N] [--watch-stdin] [--debug 0|1|2]
// Needs root (the engine starts it through pkexec, or directly when it runs as root itself).

#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/netfilter.h>
#include <linux/netfilter/nfnetlink.h>
#include <linux/netfilter/nfnetlink_queue.h>
#include <linux/netlink.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "desync.h"

#define MARK 0x20000000u
#define TABLE "openair_divert"
#define CHAIN "OPENAIR_DIVERT"

static int g_queue = 3313;
static struct {
    unsigned lo, hi;
} g_udp[16];
static int g_nUdp = 0, g_udpJunk = 0;
static int g_watchStdin = 0;
static int g_nl = -1, g_raw4 = -1, g_raw6 = -1;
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

static int nftUp(int withUdp) {
    char ports[1024], match[1100], script[4096], mark[16], queue[16], udp[1536] = "";
    portList(ports, sizeof(ports), "-", ", ", 0, 0);
    if (opt.allPorts) snprintf(match, sizeof(match), "meta l4proto tcp");
    else snprintf(match, sizeof(match), "tcp dport { %s }", ports);
    snprintf(mark, sizeof(mark), "0x%x", MARK);
    snprintf(queue, sizeof(queue), "%d", g_queue);
    if (withUdp) nftUdp(udp, sizeof(udp), queue);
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
             "}\n",
             mark, mark, match, queue, udp);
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
    const char *skip[] = {"lo", "tun+", "wg+", "tailscale+", "ppp+", "zt+"};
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

// ---------------------------------------------------------------- sending

static int rawSocket(int family) {
    int s = socket(family, SOCK_RAW | SOCK_CLOEXEC, IPPROTO_RAW); // IPPROTO_RAW: we write the IP header
    if (s < 0) return -1;
    unsigned mark = MARK;
    if (setsockopt(s, SOL_SOCKET, SO_MARK, &mark, sizeof(mark)) != 0) {
        close(s);
        return -1;
    }
    return s;
}

static void emit(void *ctx, const char *what, unsigned char *packet, unsigned len, const Packet *k) {
    (void)ctx;
    ssize_t n;
    if (k->v6) {
        struct sockaddr_in6 to = {.sin6_family = AF_INET6};
        memcpy(&to.sin6_addr, packet + 24, 16);
        n = sendto(g_raw6, packet, len, 0, (struct sockaddr *)&to, sizeof(to));
    } else {
        struct sockaddr_in to = {.sin_family = AF_INET};
        memcpy(&to.sin_addr, packet + 16, 4);
        n = sendto(g_raw4, packet, len, 0, (struct sockaddr *)&to, sizeof(to));
    }
    if (n != (ssize_t)len) trace(1, "send %s failed: %s (len %u, v6 %d)", what, strerror(errno), len, k->v6);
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
    struct sockaddr_in to = {.sin_family = AF_INET};
    memcpy(&to.sin_addr, junk + 16, 4);
    if (sendto(g_raw4, junk, total, 0, (struct sockaddr *)&to, sizeof(to)) != (ssize_t)total) trace(1, "send junk failed: %s", strerror(errno));
}

// The first packet of a new UDP flow (the firewall rule sends up only that one): decoys go ahead
// of it, then it goes out as it is. IPv4 only, and not fragments.
static void udpDisguise(const unsigned char *p, unsigned len) {
    if (opt.passthru || g_udpJunk < 0 || len < 28 || (p[0] >> 4) != 4 || p[9] != 17 || (getBE16(p + 6) & 0x3FFF) != 0) return;
    unsigned ihl = (p[0] & 15u) * 4;
    if (ihl < 20 || len < ihl + 8 || privateV4(getBE32(p + 16)) || udpSkipped(getBE32(p + 16))) return;
    unsigned hdr = ihl + 8;
    trace(1, "new udp flow to port %u, disguised", getBE16(p + ihl + 2));
    for (int i = 0; i < UDP_DECOYS; i++) {
        unsigned char m[STUN_LEN];
        stunRequest(m);
        sendJunk(p, hdr, m, sizeof(m));
    }
}

static void handle(struct nlmsghdr *h) {
    int left = (int)h->nlmsg_len - (int)NLMSG_SPACE(sizeof(struct nfgenmsg));
    struct nlattr *a = (struct nlattr *)((unsigned char *)NLMSG_DATA(h) + NLMSG_ALIGN(sizeof(struct nfgenmsg)));
    uint32_t id = 0;
    int haveId = 0;
    unsigned char *payload = NULL;
    unsigned plen = 0;
    while (left >= (int)NLA_HDRLEN && a->nla_len >= NLA_HDRLEN && (int)a->nla_len <= left) {
        unsigned char *d = (unsigned char *)a + NLA_HDRLEN;
        switch (a->nla_type & NLA_TYPE_MASK) {
        case NFQA_PACKET_HDR:
            id = ntohl(((struct nfqnl_msg_packet_hdr *)d)->packet_id);
            haveId = 1;
            break;
        case NFQA_PAYLOAD:
            payload = d;
            plen = a->nla_len - NLA_HDRLEN;
            break;
        }
        left -= NLA_ALIGN(a->nla_len);
        a = (struct nlattr *)((unsigned char *)a + NLA_ALIGN(a->nla_len));
    }
    if (!haveId) return;
    int replaced = payload && desync(payload, plen, emit, NULL);
    if (payload && !replaced) {
        desyncOther(payload, plen, emit, NULL);
        udpDisguise(payload, plen);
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
        } else if (!used && !strcmp(argv[i], "--watch-stdin")) {
            g_watchStdin = 1;
            used = 1;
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
    g_raw4 = rawSocket(AF_INET);
    g_raw6 = rawSocket(AF_INET6);
    if (g_raw4 < 0) {
        fprintf(stderr, "openair-divert: could not open a raw socket: %s\n", strerror(errno));
        return 1;
    }
    if (!rulesUp()) {
        rulesDown();
        fprintf(stderr, "openair-divert: could not add the firewall rule (needs nft, or iptables with NFQUEUE)\n");
        return 1;
    }
    printf("openair-divert running (%s, queue %d)\n", g_useNft ? "nftables" : "iptables", g_queue);
    fflush(stdout);

    static unsigned char buf[MAXPACKET + 4096];
    struct pollfd fds[2] = {{.fd = g_nl, .events = POLLIN}, {.fd = 0, .events = POLLIN}};
    while (!g_stop) {
        int r = poll(fds, g_watchStdin ? 2 : 1, 1000);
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
