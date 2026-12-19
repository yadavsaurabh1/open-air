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

// What openair-divert does to one outgoing packet, shared by its Windows and Linux builds.
//
// A filter that resets a connection by the server name reads the name out of the TLS ClientHello,
// the first thing a browser or game sends on a secure connection. For each outgoing ClientHello on
// a watched port this does two things the filter can't follow:
//
//   1. Sends a decoy copy of that packet with a short TTL and an allowed server name (--fake sni).
//      The decoy reaches the filter a couple of hops away, so the filter judges the connection by
//      the decoy and stops inspecting it, but the decoy dies before it reaches the server, so the
//      server never sees a duplicate. A decoy with the name blanked out (--fake clean) used to be
//      enough; the campus filter started dropping such connections in December 2026. The decoy can
//      also carry a flaw (--decoy-flaw), but filters that check checksums or sequence numbers then
//      ignore it, so it's off by default.
//   2. Sends the real packet as two TCP segments, the second before the first. The server puts them
//      back in order from their sequence numbers; a filter that reads only the first bytes of the
//      stream sees the tail first and misses the name.
//
// Everything here works on the packet's own bytes (IP header, TCP header, payload), so a platform
// only has to catch outgoing packets, hand them to desync() and send what it emits.

#ifndef OPENAIR_DESYNC_H
#define OPENAIR_DESYNC_H

#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAXPACKET 0xFFFF

#if defined(__GNUC__) || defined(__clang__)
#define MAYBE_UNUSED __attribute__((unused))
#else
#define MAYBE_UNUSED
#endif

static struct {
    int ttl;       // decoy TTL: past the filter, short of the server
    int split;     // split the real ClientHello after this many bytes
    int fakeClean; // 0 copy: send it as-is; 1 clean: blank its name region; 2 sni: swap in an allowed name
    int decoy;
    int reverse;   // send the second segment before the first
    int passthru;  // let everything through untouched (for testing)
    int debug;
    unsigned short ports[128];
    int nports;
    int badSum;    // decoy flaws, so a decoy that reaches the server is dropped there
    int oldSeq;
} opt = {4, 3, 0, 1, 1, 0, 0, {0}, 0, 0, 0};

static void trace(int level, const char *fmt, ...) {
    if (opt.debug < level) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fputc('\n', stderr);
    fflush(stderr);
}

// The options both builds share. Returns how many arguments it used at argv[i], 0 if none.
static int commonOption(int i, int argc, char **argv) {
    const char *a = argv[i];
    int more = i + 1 < argc;
    if (!strcmp(a, "--ttl") && more) {
        opt.ttl = atoi(argv[i + 1]);
    } else if (!strcmp(a, "--split") && more) {
        opt.split = atoi(argv[i + 1]);
    } else if (!strcmp(a, "--debug") && more) {
        opt.debug = atoi(argv[i + 1]);
    } else if (!strcmp(a, "--fake") && more) {
        opt.fakeClean = !strcmp(argv[i + 1], "clean") ? 1 : !strcmp(argv[i + 1], "sni") ? 2 : 0;
    } else if (!strcmp(a, "--decoy-flaw") && more) {
        opt.badSum = strstr(argv[i + 1], "sum") != NULL;
        opt.oldSeq = strstr(argv[i + 1], "seq") != NULL;
    } else if (!strcmp(a, "--port") && more) {
        if (opt.nports < (int)(sizeof(opt.ports) / sizeof(opt.ports[0]))) opt.ports[opt.nports++] = (unsigned short)atoi(argv[i + 1]);
    } else if (!strcmp(a, "--passthru")) {
        opt.passthru = 1;
        return 1;
    } else if (!strcmp(a, "--no-decoy")) {
        opt.decoy = 0;
        return 1;
    } else if (!strcmp(a, "--forward")) {
        opt.reverse = 0;
        return 1;
    } else {
        return 0;
    }
    return 2;
}

static void defaultPorts(void) {
    if (opt.nports == 0) opt.ports[opt.nports++] = 443;
}

static int watched(unsigned short port) {
    for (int i = 0; i < opt.nports; i++) {
        if (opt.ports[i] == port) return 1;
    }
    return 0;
}

static uint16_t getBE16(const unsigned char *p) {
    return (uint16_t)((p[0] << 8) | p[1]);
}
static void putBE16(unsigned char *p, uint16_t v) {
    p[0] = (unsigned char)(v >> 8);
    p[1] = (unsigned char)v;
}
static uint32_t getBE32(const unsigned char *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}
static void putBE32(unsigned char *p, uint32_t v) {
    p[0] = (unsigned char)(v >> 24);
    p[1] = (unsigned char)(v >> 16);
    p[2] = (unsigned char)(v >> 8);
    p[3] = (unsigned char)v;
}

// Where things sit in one TCP packet.
typedef struct {
    int v6;
    unsigned len;       // the IP packet, without any link-layer padding after it
    unsigned tcpOff;    // start of the TCP header
    unsigned headerLen; // everything before the payload
    unsigned dataLen;
    unsigned short dstPort;
} Packet;

// IPv4 (not a fragment) or IPv6 (TCP straight after the fixed header) carrying TCP.
static int parseTcp(const unsigned char *p, unsigned len, Packet *k) {
    if (len < 40) return 0;
    if ((p[0] >> 4) == 4) {
        unsigned ihl = (p[0] & 15u) * 4;
        unsigned total = getBE16(p + 2);
        if (ihl < 20 || p[9] != 6 || (getBE16(p + 6) & 0x3FFF) != 0) return 0;
        if (total < len) len = total;
        k->v6 = 0;
        k->tcpOff = ihl;
    } else if ((p[0] >> 4) == 6) {
        unsigned total = 40u + getBE16(p + 4);
        if (p[6] != 6) return 0;
        if (total < len) len = total;
        k->v6 = 1;
        k->tcpOff = 40;
    } else {
        return 0;
    }
    if (len < k->tcpOff + 20) return 0;
    unsigned doff = (p[k->tcpOff + 12] >> 4) * 4u;
    if (doff < 20 || len < k->tcpOff + doff) return 0;
    k->len = len;
    k->headerLen = k->tcpOff + doff;
    k->dataLen = len - k->headerLen;
    k->dstPort = getBE16(p + k->tcpOff + 2);
    return 1;
}

static uint32_t sum16(const unsigned char *p, unsigned n, uint32_t s) {
    for (; n > 1; p += 2, n -= 2) s += (uint32_t)((p[0] << 8) | p[1]);
    if (n) s += (uint32_t)(p[0] << 8);
    return s;
}

static uint16_t fold(uint32_t s) {
    while (s >> 16) s = (s & 0xFFFF) + (s >> 16);
    return (uint16_t)~s;
}

// Set the length field and recompute the IPv4 header and TCP checksums of a packet `len` bytes long.
static void finish(unsigned char *p, const Packet *k, unsigned len) {
    unsigned tcpLen = len - k->tcpOff;
    uint32_t s;
    if (k->v6) {
        putBE16(p + 4, (uint16_t)(len - 40));
        s = sum16(p + 8, 32, 0);
    } else {
        putBE16(p + 2, (uint16_t)len);
        p[10] = p[11] = 0;
        putBE16(p + 10, fold(sum16(p, k->tcpOff, 0)));
        s = sum16(p + 12, 8, 0);
    }
    s += 6 + tcpLen; // pseudo-header: protocol and TCP length
    unsigned char *t = p + k->tcpOff;
    t[16] = t[17] = 0;
    putBE16(t + 16, fold(sum16(t, tcpLen, s)));
}

// A TLS handshake record (0x16) carrying a ClientHello (0x01), TLS 1.0-1.3 record version 0x03xx.
static int isClientHello(const unsigned char *d, unsigned len) {
    return len >= 6 && d[0] == 0x16 && d[1] == 0x03 && d[5] == 0x01;
}

// Blank the bytes after the first few, so the decoy still looks like a ClientHello to the filter
// but carries no readable server name. Used with --fake clean.
static void blankName(unsigned char *d, unsigned len) {
    for (unsigned i = 11; i < len; i++) d[i] = 0x20;
}

// Swap the server name for an allowed one of the same length (www...google.com, or www...g.co for
// short names like 9gag.com), so the decoy is a whole, ordinary ClientHello the filter lets
// through. Some filters drop a connection whose first ClientHello is blanked. Used with --fake sni.
// Returns 0 when there is no name to swap (a connection to a bare address, or a name under 6
// letters): then no decoy is sent, since a blanked one would get the connection dropped.
static int swapName(unsigned char *d, unsigned len) {
    unsigned p = 5 + 4 + 2 + 32; // record header, handshake header, version, random
    if (p + 1 > len) return 0;
    p += 1 + d[p]; // session id
    if (p + 2 > len) return 0;
    p += 2 + getBE16(d + p); // cipher suites
    if (p + 1 > len) return 0;
    p += 1 + d[p]; // compression methods
    if (p + 2 > len) return 0;
    unsigned end = p + 2 + getBE16(d + p);
    if (end > len) end = len;
    for (p += 2; p + 4 <= end;) {
        unsigned type = getBE16(d + p), elen = getBE16(d + p + 2);
        if (type == 0 && p + 9 <= end) { // server_name: list length, name type, name length, name
            unsigned nlen = getBE16(d + p + 7);
            unsigned char *name = d + p + 9;
            const char *tail = nlen >= 12 ? ".google.com" : ".g.co";
            unsigned tl = (unsigned)strlen(tail);
            if (name + nlen > d + end || nlen < tl + 1) return 0;
            for (unsigned i = 0; i < nlen - tl; i++) name[i] = 'w';
            memcpy(name + nlen - tl, tail, tl);
            return 1;
        }
        p += 4 + elen;
    }
    return 0;
}

// A packet in buf carrying payload [from, to) of the original, its sequence number moved on by `from`.
static unsigned segment(unsigned char *buf, const unsigned char *packet, const Packet *k, unsigned from, unsigned to) {
    unsigned len = k->headerLen + (to - from);
    memcpy(buf, packet, k->headerLen);
    memcpy(buf + k->headerLen, packet + k->headerLen + from, to - from);
    putBE32(buf + k->tcpOff + 4, getBE32(packet + k->tcpOff + 4) + from);
    finish(buf, k, len);
    return len;
}

// Sends one packet the platform's way. `what` names it in debug output.
typedef void (*Emit)(void *ctx, const char *what, unsigned char *packet, unsigned len, const Packet *k);

// For a watched ClientHello: emit the decoy and the real packet's segments and return 1, so the
// caller drops the original. Anything else returns 0 and should go out unchanged.
MAYBE_UNUSED static int desync(unsigned char *packet, unsigned len, Emit emit, void *ctx) {
    static unsigned char fake[MAXPACKET], seg1[MAXPACKET], seg2[MAXPACKET];
    Packet k;
    if (opt.passthru || !parseTcp(packet, len, &k) || k.dataLen == 0 || !watched(k.dstPort)) return 0;
    const unsigned char *data = packet + k.headerLen;
    if (!isClientHello(data, k.dataLen)) return 0;
    trace(2, "ClientHello to port %u, %u bytes", k.dstPort, k.dataLen);

    if (opt.decoy) {
        memcpy(fake, packet, k.len);
        fake[k.v6 ? 7 : 8] = (unsigned char)opt.ttl; // IPv6 hop limit at offset 7, IPv4 TTL at offset 8
        int send = 1;
        if (opt.fakeClean == 2) send = swapName(fake + k.headerLen, k.dataLen);
        else if (opt.fakeClean) blankName(fake + k.headerLen, k.dataLen);
        if (send) {
            if (opt.oldSeq) putBE32(fake + k.tcpOff + 4, getBE32(packet + k.tcpOff + 4) - 10000);
            finish(fake, &k, k.len);
            if (opt.badSum) fake[k.tcpOff + 17] ^= 0x01;
            emit(ctx, "decoy", fake, k.len, &k);
        }
    }

    if (opt.split <= 0 || (unsigned)opt.split >= k.dataLen) {
        unsigned n = segment(seg1, packet, &k, 0, k.dataLen); // not splitting: the decoy did the work
        emit(ctx, "whole", seg1, n, &k);
        return 1;
    }
    unsigned a = segment(seg1, packet, &k, 0, (unsigned)opt.split);
    unsigned b = segment(seg2, packet, &k, (unsigned)opt.split, k.dataLen);
    if (opt.reverse) {
        emit(ctx, "seg2", seg2, b, &k);
        emit(ctx, "seg1", seg1, a, &k);
    } else {
        emit(ctx, "seg1", seg1, a, &k);
        emit(ctx, "seg2", seg2, b, &k);
    }
    return 1;
}

#endif
