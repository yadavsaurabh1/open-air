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

// The faster route for games over UDP. The network upstream spreads flows over paths of different
// length and keeps each flow on the path its addresses and ports landed it on. So before a new
// flow's first packet leaves, a probe that dies a few hops out goes from the flow's own port and
// from a few spare ones. The port whose probe is answered first is on the shortest path. The flow
// uses that port from then on, and its packets are rewritten both ways. IPv4 only.
//
// The includer defines STEER_CTX (what travels with a packet), steerSend() and steerNow() in
// microseconds, and includes desync.h first.

#define STEER_TRIES 6
#define STEER_HELD 4
#define STEER_MTU 1600
#define STEER_FLOWS 256
#define STEER_POOL_LO 61000
#define STEER_POOL_N 1000
#define STEER_WAIT_US 150000u
#define STEER_GRACE_US 2000u
#define STEER_IDLE_US 300000000ull
// a probe is a STUN request with one attribute, so its answer can be told from a decoy's by length
#define STEER_PROBE_LEN (STUN_LEN + 8)
#define STEER_PER_WINDOW 12
#define STEER_WINDOW_US 2000000u
// EA's games use this one port for everyone: EA's check of the connection, the other player and the
// relay. It has to look the same to all of them, so it is never swapped.
#define STEER_EA_PORT 3659

static int steerTtl = 0;

typedef struct {
    int used;
    uint32_t dst;
    uint16_t dport, sport;
    uint16_t tries[STEER_TRIES]; // tries[0] is the flow's own port
    int port;                    // index of the port in use, -1 while the probes are out
    int lead;                    // the spare port that answered first, -1 if none yet
    uint64_t began, leadAt, seen;
    int ms[STEER_TRIES];
    int told, nHeld;
    struct {
        unsigned len;
        STEER_CTX ctx;
        unsigned char p[STEER_MTU];
    } held[STEER_HELD];
} SteerFlow;

static SteerFlow steerFlows[STEER_FLOWS];

static void steerSend(unsigned char *p, unsigned len, STEER_CTX *ctx);

// Changes a port and keeps the UDP checksum right without reading the whole datagram.
static void steerSetPort(unsigned char *p, unsigned ihl, unsigned at, uint16_t port) {
    uint16_t old = getBE16(p + ihl + at), sum = getBE16(p + ihl + 6);
    putBE16(p + ihl + at, port);
    if (!sum) return;
    uint32_t s = (uint16_t)~sum + (uint16_t)~old + port;
    s = (s & 0xFFFF) + (s >> 16);
    s = (s & 0xFFFF) + (s >> 16);
    sum = (uint16_t)~s;
    putBE16(p + ihl + 6, sum ? sum : 0xFFFF);
}

static SteerFlow *steerFind(uint32_t dst, uint16_t dport, uint16_t sport) {
    for (int i = 0; i < STEER_FLOWS; i++) {
        SteerFlow *f = &steerFlows[i];
        if (f->used && f->dst == dst && f->dport == dport && f->sport == sport) return f;
    }
    return NULL;
}

static void steerProbe(const unsigned char *p, unsigned ihl, uint16_t sport, int probe, STEER_CTX *ctx) {
    static const unsigned char software[8] = {0x80, 0x22, 0, 4, 'o', 'a', 'i', 'r'};
    unsigned char m[60 + 8 + STEER_PROBE_LEN];
    unsigned body = probe ? STEER_PROBE_LEN : STUN_LEN, total = ihl + 8 + body;
    STEER_CTX c = *ctx;
    memcpy(m, p, ihl + 8);
    putBE16(m + 2, (uint16_t)total);
    m[6] &= 0x40;
    m[7] = 0;
    m[8] = (unsigned char)(probe ? steerTtl : opt.ttl);
    putBE16(m + ihl, sport);
    putBE16(m + ihl + 4, (uint16_t)(8 + body));
    putBE16(m + ihl + 6, 0);
    stunRequest(m + ihl + 8);
    if (probe) {
        m[ihl + 8 + 3] = sizeof(software);
        memcpy(m + ihl + 8 + STUN_LEN, software, sizeof(software));
    }
    steerSend(m, total, &c);
}

static void steerUse(SteerFlow *f, int i) {
    f->port = i;
    f->seen = steerNow();
    for (int k = 0; k < f->nHeld; k++) {
        unsigned char *p = f->held[k].p;
        if (f->tries[i] != f->sport) steerSetPort(p, (p[0] & 15u) * 4, 0, f->tries[i]);
        steerSend(p, f->held[k].len, &f->held[k].ctx);
    }
    f->nHeld = 0;
}

static int steerRoom(uint64_t now) {
    static uint64_t since;
    static int n;
    if (now - since > STEER_WINDOW_US) {
        since = now;
        n = 0;
    }
    return n++ < STEER_PER_WINDOW;
}

static int steerSpare(const SteerFlow *f, int n) {
    for (;;) {
        uint16_t port = (uint16_t)(STEER_POOL_LO + rand() % STEER_POOL_N);
        int taken = port == f->sport;
        for (int i = 1; i < n && !taken; i++) taken = f->tries[i] == port;
        for (int i = 0; i < STEER_FLOWS && !taken; i++) {
            const SteerFlow *o = &steerFlows[i];
            taken = o->used && o != f && o->dst == f->dst && o->dport == f->dport && o->port >= 0 && o->tries[o->port] == port;
        }
        if (!taken) return port;
    }
}

// An outgoing UDP packet. 0: not a steered flow, carry on as before. 1: kept here, nothing more to
// do. 2: a steered flow, the packet now has the port to use and still has to be sent.
static int steerOut(unsigned char *p, unsigned len, unsigned ihl, STEER_CTX *ctx, int fresh) {
    if (steerTtl <= 0) return 0;
    uint32_t dst;
    memcpy(&dst, p + 16, 4);
    uint16_t sport = getBE16(p + ihl), dport = getBE16(p + ihl + 2);
    if (sport == STEER_EA_PORT) return 0;
    uint64_t now = steerNow();
    SteerFlow *f = steerFind(dst, dport, sport);
    if (f && f->port < 0) {
        if (f->nHeld < STEER_HELD && len <= STEER_MTU) {
            memcpy(f->held[f->nHeld].p, p, len);
            f->held[f->nHeld].len = len;
            f->held[f->nHeld++].ctx = *ctx;
        }
        return 1;
    }
    if (f) {
        f->seen = now;
        if (f->tries[f->port] != sport) steerSetPort(p, ihl, 0, f->tries[f->port]);
        return 2;
    }
    if (!fresh || len > STEER_MTU || (getBE16(p + 6) & 0x3FFF) != 0 || !steerRoom(now)) return 0;
    for (int i = 0; i < STEER_FLOWS && !f; i++) {
        if (!steerFlows[i].used) f = &steerFlows[i];
    }
    if (!f) return 0;

    f->used = 1;
    f->dst = dst;
    f->dport = dport;
    f->sport = sport;
    f->port = f->lead = -1;
    f->began = f->seen = now;
    f->told = 0;
    f->tries[0] = sport;
    for (int i = 0; i < STEER_TRIES; i++) {
        if (i) f->tries[i] = (uint16_t)steerSpare(f, i);
        f->ms[i] = -1;
    }
    memcpy(f->held[0].p, p, len);
    f->held[0].len = len;
    f->held[0].ctx = *ctx;
    f->nHeld = 1;
    for (int i = 0; i < STEER_TRIES; i++) {
        for (int k = 0; k < UDP_DECOYS; k++) steerProbe(p, ihl, f->tries[i], 0, ctx);
        steerProbe(p, ihl, f->tries[i], 1, ctx);
    }
    return 1;
}

// An incoming ICMP "time exceeded". 1 if it answers one of the probes; it stops here then.
static int steerIcmp(const unsigned char *p, unsigned len) {
    unsigned ihl = (p[0] & 15u) * 4;
    if (len < ihl + 8 + 28 || p[9] != 1 || p[ihl] != 11) return 0;
    const unsigned char *q = p + ihl + 8;
    unsigned qh = (q[0] & 15u) * 4;
    if ((q[0] >> 4) != 4 || q[9] != 17 || qh < 20 || len < ihl + 8 + qh + 8) return 0;
    uint32_t dst;
    memcpy(&dst, q + 16, 4);
    uint16_t sport = getBE16(q + qh), dport = getBE16(q + qh + 2);
    int probe = getBE16(q + qh + 4) == 8 + STEER_PROBE_LEN;
    uint64_t now = steerNow();
    for (int n = 0; n < STEER_FLOWS; n++) {
        SteerFlow *f = &steerFlows[n];
        if (!f->used || f->dst != dst || f->dport != dport) continue;
        for (int i = 0; i < STEER_TRIES; i++) {
            if (f->tries[i] != sport) continue;
            if (!probe) return 1; // a decoy's answer, from one hop short
            if (f->ms[i] < 0) f->ms[i] = (int)((now - f->began) / 1000);
            if (f->port < 0) {
                // the flow's own port wins a near tie: nothing has to be rewritten then
                if (i == 0) {
                    steerUse(f, f->lead >= 0 && now - f->leadAt >= STEER_GRACE_US ? f->lead : 0);
                } else if (f->lead < 0) {
                    f->lead = i;
                    f->leadAt = now;
                }
            }
            return 1;
        }
    }
    return 0;
}

// An incoming UDP packet. 1 if it belongs to a flow on a spare port and now carries the game's own.
static int steerIn(unsigned char *p, unsigned ihl) {
    uint32_t src;
    memcpy(&src, p + 12, 4);
    uint16_t sport = getBE16(p + ihl), dport = getBE16(p + ihl + 2);
    for (int i = 0; i < STEER_FLOWS; i++) {
        SteerFlow *f = &steerFlows[i];
        if (!f->used || f->port <= 0 || f->dst != src || f->dport != sport || f->tries[f->port] != dport) continue;
        f->seen = steerNow();
        steerSetPort(p, ihl, 2, f->sport);
        return 1;
    }
    return 0;
}

static void steerTell(const SteerFlow *f) {
    const unsigned char *a = (const unsigned char *)&f->dst;
    char times[STEER_TRIES * 8] = "";
    int any = 0, n = 0;
    for (int i = 0; i < STEER_TRIES; i++) {
        any |= f->ms[i] >= 0;
        n += f->ms[i] < 0 ? snprintf(times + n, sizeof(times) - n, " -") : snprintf(times + n, sizeof(times) - n, " %d", f->ms[i]);
    }
    if (!any) {
        printf("route to %u.%u.%u.%u:%u: no probe was answered, left on port %u\n", a[0], a[1], a[2], a[3], f->dport, f->sport);
    } else if (f->port == 0) {
        printf("route to %u.%u.%u.%u:%u: kept port %u, probe answers in ms:%s\n", a[0], a[1], a[2], a[3], f->dport, f->sport, times);
    } else {
        printf("route to %u.%u.%u.%u:%u: port %u instead of %u, probe answers in ms:%s\n", a[0], a[1], a[2], a[3], f->dport,
               f->tries[f->port], f->sport, times);
    }
    fflush(stdout);
}

// 1 while a flow still waits for its route or for its line in the log.
MAYBE_UNUSED static int steerBusy(void) {
    for (int i = 0; i < STEER_FLOWS; i++) {
        if (steerFlows[i].used && !steerFlows[i].told) return 1;
    }
    return 0;
}

// Call every few milliseconds: settles flows whose probes are out, and forgets idle ones.
static void steerTick(void) {
    uint64_t now = steerNow();
    for (int i = 0; i < STEER_FLOWS; i++) {
        SteerFlow *f = &steerFlows[i];
        if (!f->used) continue;
        if (f->port < 0) {
            if (f->lead >= 0 && now - f->leadAt >= STEER_GRACE_US) {
                steerUse(f, f->lead);
            } else if (now - f->began >= STEER_WAIT_US) {
                steerUse(f, f->lead >= 0 ? f->lead : 0);
            }
        } else if (!f->told && now - f->began >= STEER_WAIT_US + 50000) {
            steerTell(f);
            f->told = 1;
        } else if (now - f->seen > STEER_IDLE_US) {
            f->used = 0;
        }
    }
}
