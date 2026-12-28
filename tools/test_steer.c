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


// Tests for divert/steer.h with made-up packets and a made-up clock.
// cc -std=c11 -Wall -Wextra -I divert tools/test_steer.c -o /tmp/test_steer && /tmp/test_steer

#include "desync.h"

#define STEER_CTX int
static uint64_t g_now = 1000000;
static uint64_t steerNow(void) { return g_now; }
#include "steer.h"

static struct {
    unsigned char p[STEER_MTU];
    unsigned len;
} g_sent[256];
static int g_nSent, g_failed;

static void steerSend(unsigned char *p, unsigned len, int *ctx) {
    (void)ctx;
    memcpy(g_sent[g_nSent].p, p, len);
    g_sent[g_nSent++].len = len;
}

#define CHECK(what, ok) \
    do { \
        if (!(ok)) { \
            printf("FAILED: %s (line %d)\n", what, __LINE__); \
            g_failed++; \
        } \
    } while (0)

static const unsigned char ME[4] = {10, 5, 80, 20}, GAME[4] = {13, 200, 93, 194}, OTHER[4] = {8, 8, 8, 8};

static uint16_t udpSum(const unsigned char *p, unsigned len) {
    uint32_t s = 17 + (len - 20);
    for (unsigned i = 12; i < 20; i += 2) s += getBE16(p + i);
    for (unsigned i = 20; i + 1 < len; i += 2) s += getBE16(p + i);
    if ((len - 20) & 1) s += (uint32_t)p[len - 1] << 8;
    while (s >> 16) s = (s & 0xFFFF) + (s >> 16);
    return (uint16_t)~s;
}

static unsigned udp(unsigned char *p, const unsigned char *src, const unsigned char *dst, uint16_t sport, uint16_t dport, unsigned body) {
    unsigned len = 28 + body;
    memset(p, 0, len);
    p[0] = 0x45;
    putBE16(p + 2, (uint16_t)len);
    p[8] = 128;
    p[9] = 17;
    memcpy(p + 12, src, 4);
    memcpy(p + 16, dst, 4);
    putBE16(p + 20, sport);
    putBE16(p + 22, dport);
    putBE16(p + 24, (uint16_t)(8 + body));
    for (unsigned i = 0; i < body; i++) p[28 + i] = (unsigned char)(i * 7 + sport);
    putBE16(p + 26, udpSum(p, len));
    return len;
}

// the answer a router gives to the probe from `sport`, or to a decoy with body == STUN_LEN
static unsigned exceededBody(unsigned char *p, uint16_t sport, uint16_t dport, unsigned body) {
    memset(p, 0, 56);
    p[0] = 0x45;
    putBE16(p + 2, 56);
    p[9] = 1;
    memcpy(p + 16, ME, 4);
    p[20] = 11;
    udp(p + 28, ME, GAME, sport, dport, 0);
    putBE16(p + 28 + 24, (uint16_t)(8 + body));
    return 56;
}

static unsigned exceeded(unsigned char *p, uint16_t sport, uint16_t dport) {
    return exceededBody(p, sport, dport, STEER_PROBE_LEN);
}

static void reset(void) {
    memset(steerFlows, 0, sizeof(steerFlows));
    g_nSent = 0;
    g_now += 10000000;
}

static SteerFlow *flowOf(uint16_t sport, uint16_t dport) {
    uint32_t dst;
    memcpy(&dst, GAME, 4);
    return steerFind(dst, dport, sport);
}

int main(void) {
    unsigned char p[STEER_MTU], q[STEER_MTU];
    int ctx = 0;
    unsigned len;
    steerTtl = 5;
    opt.ttl = 4;

    // a new flow: the packet is kept, and every port sends two decoys and a probe
    reset();
    len = udp(p, ME, GAME, 50000, 7000, 40);
    CHECK("first packet is kept", steerOut(p, len, 20, &ctx, 1) == 1);
    CHECK("six ports, three packets each", g_nSent == STEER_TRIES * (UDP_DECOYS + 1));
    SteerFlow *f = flowOf(50000, 7000);
    CHECK("flow is known", f && f->port < 0 && f->tries[0] == 50000);
    int shape = 1;
    for (int i = 0; i < STEER_TRIES; i++) {
        for (int k = 0; k <= UDP_DECOYS; k++) {
            unsigned char *m = g_sent[i * (UDP_DECOYS + 1) + k].p;
            unsigned body = k < UDP_DECOYS ? STUN_LEN : STEER_PROBE_LEN;
            shape &= m[8] == (k < UDP_DECOYS ? 4 : 5) && getBE16(m + 20) == f->tries[i] && getBE16(m + 22) == 7000 && !memcmp(m + 16, GAME, 4) &&
                     g_sent[i * (UDP_DECOYS + 1) + k].len == 28 + body && getBE16(m + 24) == 8 + body && getBE16(m + 28 + 2) == body - STUN_LEN;
        }
        shape &= i == 0 || (f->tries[i] >= STEER_POOL_LO && f->tries[i] < STEER_POOL_LO + STEER_POOL_N);
        for (int j = 0; j < i; j++) shape &= f->tries[i] != f->tries[j];
    }
    CHECK("decoys at the decoy TTL, probes one hop further, each from its own port", shape);

    // a second packet waits too; nothing leaves before an answer
    g_nSent = 0;
    len = udp(p, ME, GAME, 50000, 7000, 12);
    CHECK("second packet is kept", steerOut(p, len, 20, &ctx, 0) == 1 && g_nSent == 0);

    // the decoys die one hop earlier and are answered first: those answers must not count
    g_now += 4000;
    CHECK("a decoy's answer is swallowed and ignored",
          steerIcmp(q, exceededBody(q, f->tries[1], 7000, STUN_LEN)) == 1 && steerIcmp(q, exceededBody(q, 50000, 7000, STUN_LEN)) == 1 &&
              f->port < 0 && f->lead < 0 && f->ms[1] < 0 && f->ms[0] < 0);
    steerTick();
    CHECK("still waiting for a probe's answer", f->port < 0 && g_nSent == 0);

    // spare port 3 answers after 17 ms; once the grace time is over the flow moves to it
    g_now += 13000;
    uint16_t spare = f->tries[3];
    CHECK("the answer is ours", steerIcmp(q, exceeded(q, spare, 7000)) == 1);
    steerTick();
    CHECK("waits for the flow's own port a little", f->port < 0 && g_nSent == 0);
    g_now += STEER_GRACE_US;
    steerTick();
    CHECK("moves to the spare port", f->port == 3 && g_nSent == 2);
    CHECK("kept packets leave in order from the spare port, checksums right",
          getBE16(g_sent[0].p + 20) == spare && g_sent[0].len == 68 && udpSum(g_sent[0].p, 68) == 0 && getBE16(g_sent[1].p + 20) == spare &&
              g_sent[1].len == 40 && udpSum(g_sent[1].p, 40) == 0);

    // later packets go out from the spare port
    len = udp(p, ME, GAME, 50000, 7000, 33);
    CHECK("later packet is rewritten", steerOut(p, len, 20, &ctx, 0) == 2 && getBE16(p + 20) == spare && udpSum(p, len) == 0);

    // the server's packets come back to the game's own port
    len = udp(p, GAME, ME, 7000, spare, 51);
    CHECK("incoming packet gets the game's port", steerIn(p, 20) == 1 && getBE16(p + 22) == 50000 && udpSum(p, len) == 0);
    len = udp(p, OTHER, ME, 7000, spare, 51);
    CHECK("someone else's packet to that port is left alone", steerIn(p, 20) == 0 && getBE16(p + 22) == spare);
    len = udp(p, GAME, ME, 7001, spare, 51);
    CHECK("another port of the server is left alone", steerIn(p, 20) == 0);

    // a late answer changes nothing and still stops here
    CHECK("late answer is swallowed", steerIcmp(q, exceeded(q, f->tries[1], 7000)) == 1 && f->port == 3);
    CHECK("an answer to nobody's probe passes", steerIcmp(q, exceeded(q, 1234, 7000)) == 0);
    g_now += STEER_WAIT_US + 60000;
    steerTick();
    CHECK("reported once", f->told == 1);

    // the flow's own port answers first: nothing is rewritten
    reset();
    len = udp(p, ME, GAME, 50001, 7000, 40);
    steerOut(p, len, 20, &ctx, 1);
    f = flowOf(50001, 7000);
    g_nSent = 0;
    g_now += 16000;
    steerIcmp(q, exceeded(q, 50001, 7000));
    CHECK("own port first: used at once", f->port == 0 && g_nSent == 1 && getBE16(g_sent[0].p + 20) == 50001 && !memcmp(g_sent[0].p, p, len));
    len = udp(p, ME, GAME, 50001, 7000, 9);
    memcpy(q, p, len);
    CHECK("own port: later packets untouched", steerOut(p, len, 20, &ctx, 0) == 2 && !memcmp(p, q, len));
    len = udp(p, GAME, ME, 7000, 50001, 9);
    CHECK("own port: incoming untouched", steerIn(p, 20) == 0);

    // a spare answers, then the own port inside the grace time: the own port wins
    reset();
    len = udp(p, ME, GAME, 50002, 7000, 40);
    steerOut(p, len, 20, &ctx, 1);
    f = flowOf(50002, 7000);
    g_now += 17000;
    steerIcmp(q, exceeded(q, f->tries[2], 7000));
    g_now += 1000;
    steerIcmp(q, exceeded(q, 50002, 7000));
    CHECK("near tie goes to the own port", f->port == 0);

    // the own port answers 7 ms after a spare, before the clock has looked: the spare still wins
    reset();
    len = udp(p, ME, GAME, 50009, 7435, 40);
    steerOut(p, len, 20, &ctx, 1);
    f = flowOf(50009, 7435);
    g_now += 27000;
    steerIcmp(q, exceeded(q, f->tries[1], 7435));
    g_now += 7000;
    steerIcmp(q, exceeded(q, 50009, 7435));
    CHECK("own port 7 ms behind loses, clock or no clock", f->port == 1 && f->ms[0] == 34 && f->ms[1] == 27);

    // a spare answers and the own port is much later: the spare stays
    reset();
    len = udp(p, ME, GAME, 50003, 7000, 40);
    steerOut(p, len, 20, &ctx, 1);
    f = flowOf(50003, 7000);
    g_now += 17000;
    steerIcmp(q, exceeded(q, f->tries[4], 7000));
    g_now += 9000;
    steerTick();
    g_now += 15000;
    steerIcmp(q, exceeded(q, 50003, 7000));
    CHECK("slow own port loses", f->port == 4 && f->ms[0] == 41 && f->ms[4] == 17);

    // no answers at all: the packets leave from the own port after the wait, in order
    reset();
    for (int i = 0; i < 6; i++) {
        len = udp(p, ME, GAME, 50004, 7000, 10 + (unsigned)i);
        CHECK("held or dropped while waiting", steerOut(p, len, 20, &ctx, i == 0) == 1);
    }
    f = flowOf(50004, 7000);
    g_nSent = 0;
    g_now += STEER_WAIT_US - 1000;
    steerTick();
    CHECK("still waiting", f->port < 0 && g_nSent == 0);
    g_now += 1000;
    steerTick();
    int order = g_nSent == STEER_HELD;
    for (int i = 0; i < STEER_HELD && order; i++) order = g_sent[i].len == 38 + (unsigned)i && getBE16(g_sent[i].p + 20) == 50004;
    CHECK("no answers: first four packets leave untouched, in order", f->port == 0 && order);

    // a flow already under way is never touched
    reset();
    len = udp(p, ME, GAME, 50005, 7000, 40);
    memcpy(q, p, len);
    CHECK("flow under way is left alone", steerOut(p, len, 20, &ctx, 0) == 0 && g_nSent == 0 && !memcmp(p, q, len) && !flowOf(50005, 7000));

    // EA's games: their port is never swapped, whoever it talks to, and nothing waits
    reset();
    int left = 1;
    for (int i = 0; i < 3; i++) {
        len = udp(p, ME, i == 2 ? OTHER : GAME, 3659, (uint16_t)(17500 + i), 40);
        memcpy(q, p, len);
        left &= steerOut(p, len, 20, &ctx, 1) == 0 && !memcmp(p, q, len) && !flowOf(3659, (uint16_t)(17500 + i));
    }
    CHECK("EA's port is left alone", left && g_nSent == 0);
    len = udp(p, ME, GAME, 50010, 3659, 40);
    CHECK("a server on that port is steered as usual", steerOut(p, len, 20, &ctx, 1) == 1);

    // a burst of new flows: only some get probes, the rest go on as before
    reset();
    int probed = 0;
    for (int i = 0; i < 40; i++) {
        len = udp(p, ME, GAME, (uint16_t)(40000 + i), 7000, 20);
        probed += steerOut(p, len, 20, &ctx, 1) == 1;
    }
    CHECK("a burst is capped", probed == STEER_PER_WINDOW);

    // a fragment never starts a probe
    reset();
    len = udp(p, ME, GAME, 50006, 7000, 40);
    p[6] = 0x20;
    CHECK("fragments are left alone", steerOut(p, len, 20, &ctx, 1) == 0);

    // an idle flow is forgotten, and its port goes back to being nobody's
    reset();
    len = udp(p, ME, GAME, 50007, 7000, 40);
    steerOut(p, len, 20, &ctx, 1);
    f = flowOf(50007, 7000);
    g_now += 17000;
    spare = f->tries[1];
    steerIcmp(q, exceeded(q, spare, 7000));
    g_now += 9000;
    steerTick();
    g_now += 1000000;
    steerTick();
    g_now += STEER_IDLE_US - 2000000;
    steerTick();
    CHECK("kept while recent", flowOf(50007, 7000) != NULL);
    g_now += 3000000;
    steerTick();
    len = udp(p, GAME, ME, 7000, spare, 5);
    CHECK("forgotten when idle", !flowOf(50007, 7000) && steerIn(p, 20) == 0);

    // switched off
    reset();
    steerTtl = 0;
    len = udp(p, ME, GAME, 50008, 7000, 40);
    CHECK("off means off", steerOut(p, len, 20, &ctx, 1) == 0 && g_nSent == 0);

    // the checksum update against a full recount, over many ports and odd lengths
    int sums = 1;
    srand(7);
    for (int i = 0; i < 20000 && sums; i++) {
        len = udp(p, ME, GAME, (uint16_t)rand(), (uint16_t)rand(), (unsigned)rand() % 200);
        steerSetPort(p, 20, rand() & 2, (uint16_t)rand());
        sums = udpSum(p, len) == 0;
    }
    CHECK("checksum update matches a full recount", sums);

    puts(g_failed ? "steer tests FAILED" : "steer tests passed");
    return g_failed != 0;
}
