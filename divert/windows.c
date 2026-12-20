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

// openair-divert for Windows: catches outgoing packets through the WinDivert driver and hands each
// one to desync() (desync.h has what it does and why).
//
// A userspace proxy (ciadpi) can only approximate the decoy by juggling the socket TTL, which is why
// it is unreliable on Windows under load. Here the decoy is ordered ahead of the real packet in the
// packet path, so it is not a race. Everything that is not a watched ClientHello, or the first packet
// of a game's UDP flow, passes untouched.
//
// Usage: openair-divert [--ttl N] [--split N] [--fake copy|clean|sni] [--decoy-flaw sum|seq|sum,seq] [--port P ... | --all-ports]
//                       [--other-decoy] [--udp-port LO-HI ...] [--udp-junk N] [--udp-steer TTL] [--debug 0|1|2]
// Needs administrator rights (the engine runs it elevated). WinDivert.dll and WinDivert64.sys must
// sit next to the exe.

#include <winsock2.h>
#include <windows.h>
#include "windivert.h"
#include "desync.h"

static volatile HANDLE g_handle = NULL;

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
        if (!used) {
            fprintf(stderr, "openair-divert: unknown argument %s\n", argv[i]);
            return 2;
        }
        i += used;
    }
    defaultPorts();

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
            if (!steerInbound(packet, len, &addr)) send1("pass", packet, len, &addr);
            continue;
        }
        if (udpDesync(packet, len, &addr)) continue;
        if (desync(packet, len, emit, &addr)) continue;
        desyncOther(packet, len, emit, &addr);
        send1("pass", packet, len, &addr);
    }
    WinDivertClose(h);
    return 0;
}
