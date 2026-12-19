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
// Usage: openair-divert [--ttl N] [--split N] [--fake copy|clean|sni] [--decoy-flaw sum|seq|sum,seq] [--port P ...]
//                       [--udp-port LO-HI ...] [--udp-sip 0|1] [--udp-junk N] [--debug 0|1|2]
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

// Games over UDP. Some filters let a new UDP flow run for a few packets, recognise the game, then
// drop the rest. At the start of each new flow to a --udp-port range this first sends what
// AmneziaWG's sip disguise sends (a SIP INVITE, a SIP 100 Trying, then random junk), at the decoy
// TTL: the filter files the flow as something else, and the junk dies before the game server.
static struct {
    unsigned short lo, hi;
} udpRanges[16];
static int nUdpRanges, udpJunk = 10, udpSip = 1;

static const char sipInvite[] =
    "INVITE sip:frank@sip.example.org SIP/2.0\r\nVia: SIP/2.0/UDP pc17.softphone.example.net;branch=z9hG4bKDk6oSnT2x97z8Byb\r\n"
    "Max-Forwards: 69\r\nTo: Frank <sip:frank@sip.example.org>\r\nFrom: Erin <sip:erin@softphone.example.net>;tag=55512208\r\n"
    "Call-ID: 28d53ecead8a400b@pc17.softphone.example.net\r\nCSeq: 660837 INVITE\r\nContact: <sip:erin@pc17.softphone.example.net>\r\n"
    "Content-Type: application/sdp\r\nContent-Length: 0\r\n\r\n";
static const char sipTrying[] =
    "SIP/2.0 100 Trying\r\nVia: SIP/2.0/UDP pc17.softphone.example.net;branch=z9hG4bKDk6oSnT2x97z8Byb\r\n"
    "To: Frank <sip:frank@sip.example.org>\r\nFrom: Erin <sip:erin@softphone.example.net>;tag=55512208\r\n"
    "Call-ID: 28d53ecead8a400b@pc17.softphone.example.net\r\nCSeq: 660837 INVITE\r\nContent-Length: 0\r\n\r\n";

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
    } else if (!strcmp(a, "--udp-sip")) {
        udpSip = atoi(v);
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

// A flow is new when nothing went to it for 30 s. A collision only costs an extra round of junk.
static int newFlow(UINT32 dst, unsigned short dport, unsigned short sport) {
    static struct {
        UINT32 dst;
        unsigned short dport, sport;
        DWORD seen;
    } flows[512];
    DWORD now = GetTickCount();
    unsigned i = (dst ^ (dst >> 15) ^ ((unsigned)dport << 7) ^ sport) % 512;
    int fresh = !(flows[i].dst == dst && flows[i].dport == dport && flows[i].sport == sport && now - flows[i].seen < 30000);
    flows[i].dst = dst;
    flows[i].dport = dport;
    flows[i].sport = sport;
    flows[i].seen = now;
    return fresh;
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
    if (opt.passthru || !nUdpRanges || !WinDivertHelperParsePacket(packet, len, &ip, &ip6, NULL, NULL, NULL, NULL, &udp, NULL, NULL, NULL, NULL) || !udp) return 0;
    unsigned short dport = ntohs(udp->DstPort);
    if (!udpWatched(dport)) return 0;
    UINT32 dst = ip ? ip->DstAddr : ip6->DstAddr[3];
    if (!newFlow(dst, dport, ntohs(udp->SrcPort))) return 0;

    unsigned hdr = (unsigned)((unsigned char *)udp - packet) + 8;
    trace(1, "new udp flow to port %u from %u: sip %d, junk %d", dport, ntohs(udp->SrcPort), udpSip, udpJunk);
    if (udpSip) {
        sendJunk(packet, hdr, sipInvite, sizeof(sipInvite) - 1, addr);
        sendJunk(packet, hdr, sipTrying, sizeof(sipTrying) - 1, addr);
    }
    unsigned char noise[224];
    for (int i = 0; i < udpJunk; i++) {
        unsigned n = 42 + (unsigned)(rand() % (224 - 42 + 1));
        for (unsigned j = 0; j < n; j++) noise[j] = (unsigned char)rand();
        sendJunk(packet, hdr, noise, n, addr);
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

static char *buildFilter(void) {
    static char filter[2048];
    // only a TLS ClientHello leaves the kernel; every other packet goes straight out
    int n = snprintf(filter, sizeof(filter),
                     "(outbound and tcp and tcp.PayloadLength > 5 and tcp.Payload[0] == 0x16 and "
                     "tcp.Payload[1] == 0x03 and tcp.Payload[5] == 0x01 and (");
    for (int i = 0; i < opt.nports && n < (int)sizeof(filter) - 32; i++) {
        n += snprintf(filter + n, sizeof(filter) - n, "%stcp.DstPort == %u", i ? " or " : "", opt.ports[i]);
    }
    n += snprintf(filter + n, sizeof(filter) - n, "))");
    if (nUdpRanges) {
        // every packet to these ports comes up, but only a flow's first one is held back for junk
        n += snprintf(filter + n, sizeof(filter) - n, " or (outbound and !loopback and udp and (");
        for (int i = 0; i < nUdpRanges && n < (int)sizeof(filter) - 64; i++) {
            n += snprintf(filter + n, sizeof(filter) - n, "%s(udp.DstPort >= %u and udp.DstPort <= %u)", i ? " or " : "",
                          udpRanges[i].lo, udpRanges[i].hi);
        }
        snprintf(filter + n, sizeof(filter) - n, "))");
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

    char *filter = buildFilter();
    trace(1, "filter: %s (ttl %d, split %d, fake %s)", filter, opt.ttl, opt.split, opt.fakeClean ? "clean" : "copy");

    HANDLE h = WinDivertOpen(filter, WINDIVERT_LAYER_NETWORK, 0, 0);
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
        if (udpDesync(packet, len, &addr)) continue;
        if (!desync(packet, len, emit, &addr)) send1("pass", packet, len, &addr);
    }
    WinDivertClose(h);
    return 0;
}
