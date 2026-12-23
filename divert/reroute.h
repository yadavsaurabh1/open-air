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

// The WARP backup for every program, not only those that follow the system proxy. When a server
// doesn't answer a connection's SYN, the next SYN to it (the app's own resend, or a new attempt) is
// turned around to a small proxy in this helper, which carries the connection through WARP. Later
// connections to that place go there at once, until it has gone unused for a while. Connections
// that work are never touched, and Unblock stays the first try for everything.
//
// "Doesn't answer" needs some other server to have answered lately: with nothing answering at all
// the network is down, and WARP couldn't get through either. IPv4 only.
//
// The turning around: the app's packets to R:P leave as R:appPort -> local:rrPort and come in to
// the proxy; the proxy's answers to R:appPort come back in as R:P -> local:appPort. The app's port
// says which connection a packet belongs to. The includer recomputes checksums before sending.
//
// The includer defines rrNow() in milliseconds and includes desync.h first.

#define RR_SYNS 1024
#define RR_BAD 48
#define RR_WAIT_MS 1500u    // a SYN this old without an answer counts as no answer
#define RR_ALIVE_MS 15000u  // some server answered within this long: the network itself is up
#define RR_KEEP_MS 600000u  // a place stays on WARP this long after it was last used
#define RR_IDLE_MS 300000u  // a turned-around connection quiet this long is forgotten

static unsigned short rrPort; // the proxy's port, 0 when the backup is off

static struct {
    uint32_t dst, at;
    uint16_t dport;
} rrSyn[RR_SYNS];

static uint32_t rrLastAnswer;
static int rrAnswered;

static struct {
    uint32_t dst, until;
    uint16_t dport;
} rrBad[RR_BAD];
static int rrNBad;
static int rrChanged; // places came or went: the includer's packet filter needs them

static struct {
    uint32_t dst, seen;
    uint16_t dport;
} rrNat[65536]; // by the app's port

static void rrSay(const char *what, uint32_t dst, uint16_t dport) {
    printf("backup: %u.%u.%u.%u:%u %s\n", dst >> 24, (dst >> 16) & 255, (dst >> 8) & 255, dst & 255, dport, what);
    fflush(stdout);
}

static int rrFind(uint32_t dst, uint16_t dport) {
    for (int i = 0; i < rrNBad; i++)
        if (rrBad[i].dst == dst && rrBad[i].dport == dport) return i;
    return -1;
}

static int rrUsed(uint32_t dst, uint16_t dport, uint32_t now) {
    int i = rrFind(dst, dport);
    if (i < 0) return 0;
    if ((int32_t)(rrBad[i].until - now) <= 0) {
        rrBad[i] = rrBad[--rrNBad];
        rrChanged = 1;
        return 0;
    }
    rrBad[i].until = now + RR_KEEP_MS;
    return 1;
}

static void rrMark(uint32_t dst, uint16_t dport, uint32_t now) {
    if (rrFind(dst, dport) >= 0) return;
    int i = rrNBad < RR_BAD ? rrNBad++ : 0;
    if (i == 0 && rrNBad == RR_BAD) {
        for (int k = 1; k < RR_BAD; k++)
            if ((int32_t)(rrBad[k].until - rrBad[i].until) < 0) i = k;
    }
    rrBad[i].dst = dst;
    rrBad[i].dport = dport;
    rrBad[i].until = now + RR_KEEP_MS;
    rrChanged = 1;
    rrSay("did not answer, sending it through WARP", dst, dport);
}

// The proxy couldn't reach the place through WARP either: Unblock gets it back.
MAYBE_UNUSED static void rrForget(uint32_t dst, uint16_t dport) {
    int i = rrFind(dst, dport);
    if (i < 0) return;
    rrBad[i] = rrBad[--rrNBad];
    rrChanged = 1;
    rrSay("did not answer through WARP either, back to Unblock", dst, dport);
}

// The proxy asks which place a connection from appPort at `from` was meant for. The port, or 0.
MAYBE_UNUSED static uint16_t rrTarget(uint16_t appPort, uint32_t from, uint32_t now) {
    if (rrNat[appPort].dst != from || now - rrNat[appPort].seen >= RR_IDLE_MS) return 0;
    return rrNat[appPort].dport;
}

static unsigned rrSlot(uint32_t dst, uint16_t dport) {
    return (dst ^ (dst >> 13) ^ ((unsigned)dport * 2654435761u)) % RR_SYNS;
}

static int rrTcp(const unsigned char *p, unsigned len, Packet *k) {
    return (p[0] >> 4) == 4 && parseTcp(p, len, k);
}

// A packet coming in: a server's SYN-ACK says that server, and the network, are there.
static void rrIn(const unsigned char *p, unsigned len) {
    Packet k;
    if (!rrPort || !rrTcp(p, len, &k)) return;
    const unsigned char *t = p + k.tcpOff;
    if ((t[13] & 0x12) != 0x12) return;
    uint32_t now = rrNow(), src = getBE32(p + 12);
    uint16_t sport = getBE16(t);
    rrLastAnswer = now;
    rrAnswered = 1;
    unsigned s = rrSlot(src, sport);
    if (rrSyn[s].dst == src && rrSyn[s].dport == sport) rrSyn[s].dst = 0;
}

static void rrSwap(unsigned char *p) {
    unsigned char a[4];
    memcpy(a, p + 12, 4);
    memcpy(p + 12, p + 16, 4);
    memcpy(p + 16, a, 4);
}

// A packet going out. 1: it was turned around and must now be sent inbound (checksums still to
// do); 0: it goes on as it is.
static int rrOut(unsigned char *p, unsigned len) {
    Packet k;
    if (!rrPort || !rrTcp(p, len, &k)) return 0;
    unsigned char *t = p + k.tcpOff;
    uint32_t now = rrNow(), dst = getBE32(p + 16);
    uint16_t sport = getBE16(t), dport = getBE16(t + 2);

    if (sport == rrPort) {
        // the proxy answering the app
        if (rrNat[dport].dst != dst) return 0;
        rrNat[dport].seen = now;
        rrSwap(p);
        putBE16(t, rrNat[dport].dport);
        return 1;
    }
    if (privateV4(dst)) return 0;

    if ((t[13] & 0x12) == 0x02) {
        int turn = rrUsed(dst, dport, now);
        if (!turn) {
            unsigned s = rrSlot(dst, dport);
            if (rrSyn[s].dst == dst && rrSyn[s].dport == dport) {
                if (now - rrSyn[s].at >= RR_WAIT_MS && rrAnswered && now - rrLastAnswer < RR_ALIVE_MS) {
                    rrSyn[s].dst = 0;
                    rrMark(dst, dport, now);
                    turn = 1;
                }
            } else {
                rrSyn[s].dst = dst;
                rrSyn[s].dport = dport;
                rrSyn[s].at = now;
            }
        }
        if (!turn) {
            rrNat[sport].dst = 0; // this connection goes straight out
            return 0;
        }
        rrNat[sport].dst = dst;
        rrNat[sport].dport = dport;
        rrNat[sport].seen = now;
    } else if (rrNat[sport].dst != dst || rrNat[sport].dport != dport || now - rrNat[sport].seen >= RR_IDLE_MS) {
        return 0;
    } else {
        rrNat[sport].seen = now;
        rrUsed(dst, dport, now);
    }
    rrSwap(p);
    putBE16(t + 2, rrPort);
    return 1;
}
