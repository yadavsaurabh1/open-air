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

// openair-divert for Windows: catches outgoing packets through the WinDivert driver and hands each
// one to desync() (desync.h has what it does and why).
//
// A userspace proxy (ciadpi) can only approximate the decoy by juggling the socket TTL, which is why
// it is unreliable on Windows under load. Here the decoy is ordered ahead of the real packet in the
// packet path, so it is not a race. Everything that is not a watched ClientHello, or the first packet
// of a game's UDP flow, passes untouched.
//
// Usage: openair-divert [--ttl N] [--split N] [--fake copy|clean|sni] [--decoy-flaw sum|seq|sum,seq] [--port P ... | --all-ports]
//                       [--other-decoy] [--udp-port LO-HI ...] [--udp-junk N] [--udp-steer TTL]
//                       [--reroute PORT --warp HOST:PORT] [--debug 0|1|2]
// Needs administrator rights (the engine runs it elevated). WinDivert.dll and WinDivert64.sys must
// sit next to the exe.

#include <winsock2.h>
#include <windows.h>
#include "windivert.h"
#include "desync.h"

static volatile HANDLE g_handle = NULL;

// the time to live the engine gives a connection the user wants left alone (proxy/front.dart)
#define PLAIN_TTL 125

static void send1(const char *what, unsigned char *packet, UINT len, WINDIVERT_ADDRESS *addr) {
    if (!WinDivertSend(g_handle, packet, len, NULL, addr)) {
        trace(1, "send %s failed: %lu (len %u, v6 %u)", what, GetLastError(), len, (unsigned)addr->IPv6);
    }
}

#define STEER_CTX WINDIVERT_ADDRESS
static uint64_t steerNow(void) {
    static LARGE_INTEGER freq;
    LARGE_INTEGER t;
    if (!freq.QuadPart) QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&t);
    return (uint64_t)(t.QuadPart / freq.QuadPart) * 1000000u + (uint64_t)(t.QuadPart % freq.QuadPart) * 1000000u / (uint64_t)freq.QuadPart;
}
#include "steer.h"

static uint32_t rrNow(void) { return GetTickCount(); }
#include "reroute.h"

// a fragment's checksum can't be worked out from the fragment; steer.h has kept it right already
static void steerSend(unsigned char *p, unsigned len, WINDIVERT_ADDRESS *addr) {
    if ((getBE16(p + 6) & 0x3FFF) == 0) WinDivertHelperCalcChecksums(p, len, addr, 0);
    send1("steered", p, len, addr);
}

static CRITICAL_SECTION steerLock;

static DWORD WINAPI steerClock(LPVOID arg) {
    (void)arg;
    for (;;) {
        Sleep(4);
        EnterCriticalSection(&steerLock);
        steerTick();
        LeaveCriticalSection(&steerLock);
    }
    return 0;
}

// What comes in is here only for the faster route: answers to its probes, and packets for a flow
// it moved to another port.
static int steerInbound(unsigned char *p, UINT len, WINDIVERT_ADDRESS *addr) {
    unsigned ihl = (p[0] & 15u) * 4;
    if (steerTtl <= 0 || (p[0] >> 4) != 4 || ihl < 20 || len < ihl + 8) return 0;
    int mine = 0;
    EnterCriticalSection(&steerLock);
    if (p[9] == 1) {
        mine = steerIcmp(p, len);
    } else if (p[9] == 17 && (getBE16(p + 6) & 0x1FFF) == 0 && steerIn(p, ihl)) {
        steerSend(p, len, addr);
        mine = 1;
    }
    LeaveCriticalSection(&steerLock);
    return mine;
}

static void emit(void *ctx, const char *what, unsigned char *packet, unsigned len, const Packet *k) {
    (void)k;
    WINDIVERT_ADDRESS *addr = ctx;
    if (opt.badSum && !strcmp(what, "decoy")) {
        // finish() set the checksums; this one must stay wrong
        addr->IPChecksum = 1;
        addr->TCPChecksum = 1;
    } else {
        WinDivertHelperCalcChecksums(packet, len, addr, 0);
    }
    send1(what, packet, len, addr);
}

// Games over UDP: at the start of each new flow to a --udp-port range the decoys from desync.h
// go first. --udp-junk -1 turns them off.
static struct {
    unsigned short lo, hi;
} udpRanges[16];
static int nUdpRanges, udpJunk = 0;

static int udpOption(int i, int argc, char **argv) {
    if (i + 1 >= argc) return 0;
    const char *a = argv[i], *v = argv[i + 1];
    if (!strcmp(a, "--udp-port")) {
        char *end;
        unsigned long lo = strtoul(v, &end, 10), hi = *end == '-' ? strtoul(end + 1, NULL, 10) : lo;
        if (lo == 0 || hi < lo || hi > 65535 || nUdpRanges >= 16) return 0;
        udpRanges[nUdpRanges].lo = (unsigned short)lo;
        udpRanges[nUdpRanges++].hi = (unsigned short)hi;
    } else if (!strcmp(a, "--udp-junk")) {
        udpJunk = atoi(v);
    } else if (!strcmp(a, "--udp-steer")) {
        steerTtl = atoi(v);
    } else {
        return 0;
    }
    return 2;
}

static int udpWatched(unsigned short port) {
    for (int i = 0; i < nUdpRanges; i++) {
        if (port >= udpRanges[i].lo && port <= udpRanges[i].hi) return 1;
    }
    return 0;
}

// A flow is new when nothing went to it for 30 s. Four flows share a slot, and a new one takes the
// place of the one that has been quiet longest, so two busy flows can't keep pushing each other out.
static int newFlow(UINT32 dst, unsigned short dport, unsigned short sport) {
    static struct {
        UINT32 dst;
        unsigned short dport, sport;
        DWORD seen;
    } flows[512][4];
    DWORD now = GetTickCount();
    unsigned i = (dst ^ (dst >> 15) ^ ((unsigned)dport << 7) ^ sport) % 512;
    int oldest = 0;
    for (int k = 0; k < 4; k++) {
        if (flows[i][k].dst == dst && flows[i][k].dport == dport && flows[i][k].sport == sport) {
            int fresh = now - flows[i][k].seen >= 30000;
            flows[i][k].seen = now;
            return fresh;
        }
        if (now - flows[i][k].seen > now - flows[i][oldest].seen) oldest = k;
    }
    flows[i][oldest].dst = dst;
    flows[i][oldest].dport = dport;
    flows[i][oldest].sport = sport;
    flows[i][oldest].seen = now;
    return 1;
}

static void sendJunk(const unsigned char *packet, unsigned hdr, const void *body, unsigned n, const WINDIVERT_ADDRESS *addr) {
    static unsigned char junk[MAXPACKET];
    WINDIVERT_ADDRESS a = *addr;
    memcpy(junk, packet, hdr);
    memcpy(junk + hdr, body, n);
    unsigned total = hdr + n;
    if ((junk[0] >> 4) == 4) {
        ((PWINDIVERT_IPHDR)junk)->Length = htons((u_short)total);
        ((PWINDIVERT_IPHDR)junk)->TTL = (UINT8)opt.ttl;
    } else {
        ((PWINDIVERT_IPV6HDR)junk)->Length = htons((u_short)(total - 40));
        ((PWINDIVERT_IPV6HDR)junk)->HopLimit = (UINT8)opt.ttl;
    }
    ((PWINDIVERT_UDPHDR)(junk + hdr - 8))->Length = htons((u_short)(n + 8));
    WinDivertHelperCalcChecksums(junk, total, &a, 0);
    send1("junk", junk, total, &a);
}

static int udpDesync(unsigned char *packet, UINT len, WINDIVERT_ADDRESS *addr) {
    PWINDIVERT_IPHDR ip = NULL;
    PWINDIVERT_IPV6HDR ip6 = NULL;
    PWINDIVERT_UDPHDR udp = NULL;
    if (opt.passthru || !nUdpRanges || udpJunk < 0 || !WinDivertHelperParsePacket(packet, len, &ip, &ip6, NULL, NULL, NULL, NULL, &udp, NULL, NULL, NULL, NULL) || !udp) return 0;
    unsigned short dport = ntohs(udp->DstPort);
    if (!udpWatched(dport)) return 0;
    UINT32 dst = ip ? ip->DstAddr : ip6->DstAddr[3];
    if (ip ? privateV4(ntohl(ip->DstAddr)) || udpSkipped(ntohl(ip->DstAddr)) : privateV6((const unsigned char *)ip6->DstAddr)) return 0;
    int fresh = newFlow(dst, dport, ntohs(udp->SrcPort)), steered = 0;
    if (steerTtl > 0 && ip) {
        EnterCriticalSection(&steerLock);
        steered = steerOut(packet, len, (unsigned)((unsigned char *)udp - packet), addr, fresh);
        LeaveCriticalSection(&steerLock);
        if (steered == 1) return 1;
        if (steered == 2 && (getBE16(packet + 6) & 0x3FFF) == 0) WinDivertHelperCalcChecksums(packet, len, addr, 0);
    }
    if (!fresh) {
        if (steered == 2) send1("pass", packet, len, addr);
        return steered == 2;
    }

    unsigned hdr = (unsigned)((unsigned char *)udp - packet) + 8;
    trace(1, "new udp flow to port %u from %u, disguised", dport, ntohs(udp->SrcPort));
    for (int i = 0; i < UDP_DECOYS; i++) {
        unsigned char m[STUN_LEN];
        stunRequest(m);
        sendJunk(packet, hdr, m, sizeof(m), addr);
    }
    send1("pass", packet, len, addr);
    return 1;
}

// ---------------------------------------------------------------- the WARP backup for every program
// reroute.h decides; here a second handle at a higher priority catches the turned-around
// connections (by the places on WARP, and the proxy's own port), and a small proxy takes them
// through WARP's local SOCKS port. The main handle sees every SYN and SYN-ACK, so it can tell
// when a server doesn't answer.

static CRITICAL_SECTION rrLock;
static HANDLE rrHandle;
static struct sockaddr_in rrWarp;

static void rrInject(HANDLE h, unsigned char *p, UINT len, WINDIVERT_ADDRESS *addr) {
    addr->Outbound = 0;
    WinDivertHelperCalcChecksums(p, len, addr, 0);
    if (!WinDivertSend(h, p, len, NULL, addr)) trace(1, "send turned failed: %lu", GetLastError());
}

static DWORD WINAPI rrLoop(LPVOID arg);

// Under rrLock. The new handle is up before the old one stops taking packets, so none slip past.
static void rrRebuild(void) {
    rrChanged = 0;
    static char f[4096];
    int n = snprintf(f, sizeof(f), "outbound and !loopback and ip and tcp and (tcp.SrcPort == %u", rrPort);
    for (int i = 0; i < rrNBad && n < (int)sizeof(f) - 48; i++) {
        int seen = 0;
        for (int j = 0; j < i; j++) seen |= rrBad[j].dst == rrBad[i].dst;
        if (seen) continue;
        uint32_t a = rrBad[i].dst;
        n += snprintf(f + n, sizeof(f) - n, " or ip.DstAddr == %u.%u.%u.%u", a >> 24, (a >> 16) & 255, (a >> 8) & 255, a & 255);
    }
    snprintf(f + n, sizeof(f) - n, ")");
    HANDLE h = WinDivertOpen(f, WINDIVERT_LAYER_NETWORK, 1, 0);
    if (h == INVALID_HANDLE_VALUE) {
        trace(1, "backup filter refused: %lu", GetLastError());
        return;
    }
    HANDLE old = rrHandle;
    rrHandle = h;
    CloseHandle(CreateThread(NULL, 0, rrLoop, h, 0, NULL));
    if (old) WinDivertShutdown(old, WINDIVERT_SHUTDOWN_RECV);
}

static DWORD WINAPI rrLoop(LPVOID arg) {
    HANDLE h = arg;
    unsigned char *p = malloc(MAXPACKET);
    UINT len;
    WINDIVERT_ADDRESS addr;
    while (p) {
        if (!WinDivertRecv(h, p, MAXPACKET, &len, &addr)) {
            if (GetLastError() == ERROR_NO_DATA) break;
            continue;
        }
        EnterCriticalSection(&rrLock);
        int turned = rrOut(p, len);
        if (rrChanged) rrRebuild();
        LeaveCriticalSection(&rrLock);
        if (turned) {
            rrInject(h, p, len, &addr);
        } else if (!WinDivertSend(h, p, len, NULL, &addr)) {
            trace(1, "send pass failed: %lu", GetLastError());
        }
    }
    free(p);
    WinDivertClose(h);
    return 0;
}

static int rrRecvAll(SOCKET s, unsigned char *b, int n) {
    for (int got = 0; got < n;) {
        int r = recv(s, (char *)b + got, n - got, 0);
        if (r <= 0) return -1;
        got += r;
    }
    return 0;
}

// A connection to dst:port through WARP's SOCKS port, or INVALID_SOCKET.
static SOCKET rrViaWarp(uint32_t dst, uint16_t port) {
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) return s;
    u_long nb = 1;
    ioctlsocket(s, FIONBIO, &nb);
    connect(s, (struct sockaddr *)&rrWarp, sizeof(rrWarp));
    fd_set w;
    FD_ZERO(&w);
    FD_SET(s, &w);
    struct timeval tv = {2, 0};
    int err = 0, el = sizeof(err);
    if (select(0, NULL, &w, NULL, &tv) != 1 || getsockopt(s, SOL_SOCKET, SO_ERROR, (char *)&err, &el) || err) goto fail;
    nb = 0;
    ioctlsocket(s, FIONBIO, &nb);
    DWORD ms = 10000;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&ms, sizeof(ms));
    unsigned char b[32] = {5, 1, 0};
    if (send(s, (const char *)b, 3, 0) != 3 || rrRecvAll(s, b, 2) || b[1] != 0) goto fail;
    b[0] = 5, b[1] = 1, b[2] = 0, b[3] = 1;
    putBE32(b + 4, dst);
    putBE16(b + 8, port);
    if (send(s, (const char *)b, 10, 0) != 10 || rrRecvAll(s, b, 4) || b[1] != 0) goto fail;
    int rest = b[3] == 1 ? 6 : b[3] == 4 ? 18 : 0;
    if (b[3] == 3) {
        if (rrRecvAll(s, b, 1)) goto fail;
        rest = b[0] + 2;
    }
    if (!rest || rrRecvAll(s, b, rest)) goto fail;
    ms = 0;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&ms, sizeof(ms));
    return s;
fail:
    closesocket(s);
    return INVALID_SOCKET;
}

// Copies both ways until both sides have finished.
static void rrPipe(SOCKET a, SOCKET b) {
    char *buf = malloc(32768);
    int aOpen = 1, bOpen = 1;
    if (!buf) return;
    while (aOpen || bOpen) {
        fd_set r;
        FD_ZERO(&r);
        if (aOpen) FD_SET(a, &r);
        if (bOpen) FD_SET(b, &r);
        if (select(0, &r, NULL, NULL, NULL) <= 0) break;
        for (int side = 0; side < 2; side++) {
            SOCKET from = side ? b : a, to = side ? a : b;
            if (!(side ? bOpen : aOpen) || !FD_ISSET(from, &r)) continue;
            int n = recv(from, buf, 32768, 0);
            if (n < 0) goto done;
            if (n == 0) {
                shutdown(to, SD_SEND);
                if (side) bOpen = 0; else aOpen = 0;
                continue;
            }
            for (int sent = 0; sent < n;) {
                int m = send(to, buf + sent, n - sent, 0);
                if (m <= 0) goto done;
                sent += m;
            }
        }
    }
done:
    free(buf);
}

static DWORD WINAPI rrServe(LPVOID arg) {
    SOCKET c = (SOCKET)(uintptr_t)arg;
    struct sockaddr_in peer;
    int pl = sizeof(peer);
    uint16_t port = 0;
    uint32_t from = 0;
    if (!getpeername(c, (struct sockaddr *)&peer, &pl)) {
        from = ntohl(peer.sin_addr.s_addr);
        EnterCriticalSection(&rrLock);
        port = rrTarget(ntohs(peer.sin_port), from, rrNow());
        LeaveCriticalSection(&rrLock);
    }
    SOCKET w = port ? rrViaWarp(from, port) : INVALID_SOCKET;
    if (w == INVALID_SOCKET) {
        if (port) {
            EnterCriticalSection(&rrLock);
            rrForget(from, port);
            LeaveCriticalSection(&rrLock);
        }
        // a reset, so the app tries again at once rather than waiting out a timeout
        struct linger l = {1, 0};
        setsockopt(c, SOL_SOCKET, SO_LINGER, (const char *)&l, sizeof(l));
        closesocket(c);
        return 0;
    }
    int on = 1;
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, (const char *)&on, sizeof(on));
    setsockopt(w, IPPROTO_TCP, TCP_NODELAY, (const char *)&on, sizeof(on));
    rrPipe(c, w);
    closesocket(w);
    closesocket(c);
    return 0;
}

static DWORD WINAPI rrAccept(LPVOID arg) {
    SOCKET l = (SOCKET)(uintptr_t)arg;
    for (;;) {
        SOCKET c = accept(l, NULL, NULL);
        if (c == INVALID_SOCKET) continue;
        HANDLE t = CreateThread(NULL, 64 * 1024, rrServe, (LPVOID)(uintptr_t)c, STACK_SIZE_PARAM_IS_A_RESERVATION, NULL);
        if (t) CloseHandle(t); else closesocket(c);
    }
    return 0;
}

static void rrRun(const char *cmd) {
    STARTUPINFOA si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    si.cb = sizeof(si);
    char line[1024];
    snprintf(line, sizeof(line), "%s", cmd);
    if (!CreateProcessA(NULL, line, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) return;
    WaitForSingleObject(pi.hProcess, 10000);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
}

// The turned-around connections arrive as if from outside, so Windows' firewall must let them in
// to the proxy's port. One rule, made again at each start.
static DWORD WINAPI rrFirewall(LPVOID arg) {
    (void)arg;
    char exe[MAX_PATH], cmd[1024];
    if (!GetModuleFileNameA(NULL, exe, sizeof(exe))) return 0;
    rrRun("netsh advfirewall firewall delete rule name=\"OpenAir backup\"");
    snprintf(cmd, sizeof(cmd),
             "netsh advfirewall firewall add rule name=\"OpenAir backup\" dir=in action=allow protocol=TCP localport=%u program=\"%s\"",
             rrPort, exe);
    rrRun(cmd);
    return 0;
}

static int rrStart(void) {
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa)) return 0;
    SOCKET l = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET;
    a.sin_port = htons(rrPort);
    if (l == INVALID_SOCKET || bind(l, (struct sockaddr *)&a, sizeof(a)) || listen(l, SOMAXCONN)) {
        fprintf(stderr, "openair-divert: port %u is taken, so programs that skip the system proxy get no WARP backup\n", rrPort);
        if (l != INVALID_SOCKET) closesocket(l);
        return 0;
    }
    // netsh can take a few seconds, and the engine waits for the line saying this one is running
    CloseHandle(CreateThread(NULL, 0, rrFirewall, NULL, 0, NULL));
    InitializeCriticalSection(&rrLock);
    EnterCriticalSection(&rrLock);
    rrRebuild();
    LeaveCriticalSection(&rrLock);
    if (!rrHandle) {
        closesocket(l);
        return 0;
    }
    CloseHandle(CreateThread(NULL, 0, rrAccept, (LPVOID)(uintptr_t)l, 0, NULL));
    return 1;
}

static int rrOption(int i, int argc, char **argv) {
    if (i + 1 >= argc) return 0;
    if (!strcmp(argv[i], "--reroute")) {
        rrPort = (unsigned short)atoi(argv[i + 1]);
    } else if (!strcmp(argv[i], "--warp")) {
        char host[64];
        snprintf(host, sizeof(host), "%s", argv[i + 1]);
        char *colon = strrchr(host, ':');
        if (!colon) return 0;
        *colon = 0;
        unsigned a, b, c, d;
        if (sscanf(host, "%u.%u.%u.%u", &a, &b, &c, &d) != 4 || a > 255 || b > 255 || c > 255 || d > 255) return 0;
        rrWarp.sin_family = AF_INET;
        rrWarp.sin_port = htons((u_short)atoi(colon + 1));
        rrWarp.sin_addr.s_addr = htonl((a << 24) | (b << 16) | (c << 8) | d);
    } else {
        return 0;
    }
    return 2;
}

static BOOL WINAPI onBreak(DWORD type) {
    (void)type;
    HANDLE h = g_handle;
    if (h) WinDivertShutdown(h, WINDIVERT_SHUTDOWN_BOTH);
    return TRUE;
}

// `plain` leaves out what newer versions added, in case a driver turns the longer filter down.
static char *buildFilter(int plain) {
    static char filter[2048];
    // only a TLS ClientHello leaves the kernel; every other packet goes straight out
    int n = snprintf(filter, sizeof(filter),
                     "(outbound and !loopback and tcp and tcp.PayloadLength > 5 and tcp.Payload[0] == 0x16 and "
                     "tcp.Payload[1] == 0x03 and tcp.Payload[5] == 0x01");
    if (!opt.allPorts) {
        n += snprintf(filter + n, sizeof(filter) - n, " and (");
        for (int i = 0; i < opt.nports && n < (int)sizeof(filter) - 32; i++) {
            n += snprintf(filter + n, sizeof(filter) - n, "%stcp.DstPort == %u", i ? " or " : "", opt.ports[i]);
        }
        n += snprintf(filter + n, sizeof(filter) - n, ")");
    }
    n += snprintf(filter + n, sizeof(filter) - n, ")");
    if (opt.other && !plain) {
        // off the web ports, each connection's SYN and its outgoing data come up too, so the first
        // data can get its opener. Downloads are incoming and never pass through here.
        n += snprintf(filter + n, sizeof(filter) - n,
                      " or (outbound and !loopback and tcp and tcp.DstPort != 80 and tcp.DstPort != 443 and "
                      "((tcp.Syn and !tcp.Ack) or tcp.PayloadLength > 0))");
    }
    if (rrPort) {
        // every SYN out and SYN-ACK in, to tell a server that never answers
        n += snprintf(filter + n, sizeof(filter) - n,
                      " or (outbound and !loopback and ip and tcp.Syn and !tcp.Ack) or "
                      "(inbound and !loopback and ip and tcp.Syn and tcp.Ack)");
    }
    if (nUdpRanges) {
        // every packet to these ports comes up, but only a flow's first one is held back for junk
        n += snprintf(filter + n, sizeof(filter) - n, " or (outbound and !loopback and udp and (");
        for (int i = 0; i < nUdpRanges && n < (int)sizeof(filter) - 64; i++) {
            n += snprintf(filter + n, sizeof(filter) - n, "%s(udp.DstPort >= %u and udp.DstPort <= %u)", i ? " or " : "",
                          udpRanges[i].lo, udpRanges[i].hi);
        }
        n += snprintf(filter + n, sizeof(filter) - n, "))");
        if (steerTtl > 0) {
            snprintf(filter + n, sizeof(filter) - n,
                     " or (inbound and icmp and icmp.Type == 11) or (inbound and !loopback and udp and "
                     "udp.DstPort >= %u and udp.DstPort < %u)",
                     STEER_POOL_LO, STEER_POOL_LO + STEER_POOL_N);
        }
    }
    return filter;
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc;) {
        int used = commonOption(i, argc, argv);
        if (!used) used = udpOption(i, argc, argv);
        if (!used) used = rrOption(i, argc, argv);
        if (!used) {
            fprintf(stderr, "openair-divert: unknown argument %s\n", argv[i]);
            return 2;
        }
        i += used;
    }
    defaultPorts();
    if (rrPort && !rrWarp.sin_port) rrPort = 0;

    char *filter = buildFilter(0);
    trace(1, "filter: %s (ttl %d, split %d, fake %s)", filter, opt.ttl, opt.split, opt.fakeClean ? "clean" : "copy");

    HANDLE h = WinDivertOpen(filter, WINDIVERT_LAYER_NETWORK, 0, 0);
    if (h == INVALID_HANDLE_VALUE && GetLastError() == ERROR_INVALID_PARAMETER && opt.other) {
        fprintf(stderr, "openair-divert: the driver refused the full filter, going on without --other-decoy\n");
        opt.other = 0;
        h = WinDivertOpen(buildFilter(1), WINDIVERT_LAYER_NETWORK, 0, 0);
    }
    if (h == INVALID_HANDLE_VALUE) {
        DWORD e = GetLastError();
        fprintf(stderr, "openair-divert: WinDivertOpen failed: %lu%s\n", e,
                e == ERROR_ACCESS_DENIED ? " (needs administrator)" : (e == ERROR_FILE_NOT_FOUND ? " (WinDivert64.sys missing)" : ""));
        return 1;
    }
    g_handle = h;
    if (rrPort && !rrStart()) {
        // the main filter asked for every SYN; harmless, and reroute.h is off without a port
        rrPort = 0;
    }
    // the packets it holds are the start of someone's connection: don't let a busy PC delay them
    SetPriorityClass(GetCurrentProcess(), HIGH_PRIORITY_CLASS);
    srand(GetTickCount());
    InitializeCriticalSection(&steerLock);
    if (steerTtl > 0) CreateThread(NULL, 0, steerClock, NULL, 0, NULL);
    SetConsoleCtrlHandler(onBreak, TRUE);
    printf("openair-divert running\n");
    fflush(stdout);

    static unsigned char packet[MAXPACKET];
    UINT len;
    WINDIVERT_ADDRESS addr;
    while (1) {
        if (!WinDivertRecv(h, packet, sizeof(packet), &len, &addr)) {
            DWORD e = GetLastError();
            if (e == ERROR_NO_DATA) break; // shutdown, queue drained
            trace(1, "recv failed: %lu", e);
            continue;
        }
        if (!addr.Outbound) {
            if (rrPort) {
                EnterCriticalSection(&rrLock);
                rrIn(packet, len);
                LeaveCriticalSection(&rrLock);
            }
            if (!steerInbound(packet, len, &addr)) send1("pass", packet, len, &addr);
            continue;
        }
        if (len >= 20 && (packet[0] >> 4) == 4 && packet[8] == PLAIN_TTL) {
            send1("pass", packet, len, &addr);
            continue;
        }
        if (rrPort) {
            EnterCriticalSection(&rrLock);
            int turned = rrOut(packet, len);
            if (rrChanged) rrRebuild();
            LeaveCriticalSection(&rrLock);
            if (turned) {
                rrInject(h, packet, len, &addr);
                continue;
            }
        }
        if (udpDesync(packet, len, &addr)) continue;
        if (desync(packet, len, emit, &addr)) continue;
        desyncOther(packet, len, emit, &addr);
        send1("pass", packet, len, &addr);
    }
    WinDivertClose(h);
    return 0;
}
