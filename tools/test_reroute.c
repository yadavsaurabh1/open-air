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

// Checks divert/reroute.h with made-up packets and a made-up clock.
// cc -std=c11 -Wall -Wextra -I divert tools/test_reroute.c -o /tmp/test_reroute && /tmp/test_reroute

#include <assert.h>

#include "desync.h"

static uint32_t clockMs = 1000;
static uint32_t rrNow(void) { return clockMs; }

#include "reroute.h"

#define ME 0x0A055729u   // 10.5.87.41
#define DEAD 0x0DC85DC2u // 13.200.93.194, never answers
#define GOOD 0x8EFB9D77u // 142.251.157.119
#define PORT 1083

static unsigned char pk[64];

// a 40-byte IPv4 TCP packet
static unsigned char *tcp(uint32_t src, uint16_t sport, uint32_t dst, uint16_t dport, unsigned char flags) {
    memset(pk, 0, sizeof(pk));
    pk[0] = 0x45;
    putBE16(pk + 2, 40);
    pk[8] = 64;
    pk[9] = 6;
    putBE32(pk + 12, src);
    putBE32(pk + 16, dst);
    putBE16(pk + 20, sport);
    putBE16(pk + 22, dport);
    pk[32] = 5 << 4;
    pk[33] = flags;
    return pk;
}

#define SYN 0x02
#define ACK 0x10
#define SYNACK 0x12

static void someoneAnswers(void) { rrIn(tcp(GOOD, 443, ME, 50000, SYNACK), 40); }

static int out(uint32_t src, uint16_t sport, uint32_t dst, uint16_t dport, unsigned char flags) {
    return rrOut(tcp(src, sport, dst, dport, flags), 40);
}

static void reset(void) {
    memset(rrSyn, 0, sizeof(rrSyn));
    memset(rrBad, 0, sizeof(rrBad));
    memset(rrNat, 0, sizeof(rrNat));
    rrNBad = rrChanged = rrAnswered = 0;
    rrLastAnswer = 0;
    clockMs = 1000;
    rrPort = PORT;
}

int main(void) {
    // off: nothing is touched
    reset();
    rrPort = 0;
    someoneAnswers();
    assert(!out(ME, 50001, DEAD, 443, SYN));
    clockMs += 3000;
    assert(!out(ME, 50001, DEAD, 443, SYN));

    // a server that answers is never touched
    reset();
    someoneAnswers();
    assert(!out(ME, 50001, GOOD, 443, SYN));
    rrIn(tcp(GOOD, 443, ME, 50001, SYNACK), 40);
    clockMs += 3000;
    assert(!out(ME, 50002, GOOD, 443, SYN));
    assert(!out(ME, 50002, GOOD, 443, ACK));
    assert(rrNBad == 0);

    // no answer: the resent SYN is turned around to the proxy
    reset();
    someoneAnswers();
    assert(!out(ME, 50001, DEAD, 443, SYN));
    clockMs += 1000;
    assert(!out(ME, 50001, DEAD, 443, SYN)); // too soon to call
    clockMs += 2000;
    someoneAnswers();
    rrChanged = 0;
    assert(out(ME, 50001, DEAD, 443, SYN));
    assert(rrNBad == 1 && rrChanged);
    assert(getBE32(pk + 12) == DEAD && getBE32(pk + 16) == ME);
    assert(getBE16(pk + 20) == 50001 && getBE16(pk + 22) == PORT);
    assert(rrTarget(50001, DEAD, clockMs) == 443);
    assert(rrTarget(50001, GOOD, clockMs) == 0);

    // the rest of that connection follows, both ways
    assert(out(ME, 50001, DEAD, 443, ACK));
    assert(getBE16(pk + 22) == PORT && getBE32(pk + 16) == ME);
    assert(out(ME, PORT, DEAD, 50001, SYNACK));
    assert(getBE32(pk + 12) == DEAD && getBE32(pk + 16) == ME);
    assert(getBE16(pk + 20) == 443 && getBE16(pk + 22) == 50001);
    assert(!out(ME, PORT, GOOD, 50001, ACK)); // not a connection it turned around

    // a new connection to the same place goes to the proxy straight away
    assert(out(ME, 50010, DEAD, 443, SYN));
    assert(rrTarget(50010, DEAD, clockMs) == 443);
    // other ports on that address don't
    assert(!out(ME, 50011, DEAD, 80, SYN));

    // a later direct connection reusing a port is not caught by the old entry
    assert(!out(ME, 50001, GOOD, 443, SYN));
    assert(!out(ME, 50001, GOOD, 443, ACK));

    // the app gave up and tried again from a new port: that counts too
    reset();
    someoneAnswers();
    assert(!out(ME, 50020, DEAD, 5222, SYN));
    clockMs += 2000;
    someoneAnswers();
    assert(out(ME, 50021, DEAD, 5222, SYN));

    // nothing answers anywhere: the network is down, so nothing is marked
    reset();
    someoneAnswers();
    clockMs += 20000;
    assert(!out(ME, 50030, DEAD, 443, SYN));
    clockMs += 3000;
    assert(!out(ME, 50030, DEAD, 443, SYN));
    assert(rrNBad == 0);

    // never any answer since start: same
    reset();
    assert(!out(ME, 50031, DEAD, 443, SYN));
    clockMs += 3000;
    assert(!out(ME, 50031, DEAD, 443, SYN));
    assert(rrNBad == 0);

    // the place answers late: its SYN-ACK clears the wait
    reset();
    someoneAnswers();
    assert(!out(ME, 50040, DEAD, 443, SYN));
    rrIn(tcp(DEAD, 443, ME, 50040, SYNACK), 40);
    clockMs += 3000;
    assert(!out(ME, 50041, DEAD, 443, SYN));
    assert(rrNBad == 0);

    // local places never go to WARP
    reset();
    someoneAnswers();
    assert(!out(ME, 50050, 0xC0A80001u, 443, SYN));
    clockMs += 3000;
    someoneAnswers();
    assert(!out(ME, 50050, 0xC0A80001u, 443, SYN));

    // WARP couldn't reach it either: back to Unblock
    reset();
    someoneAnswers();
    out(ME, 50060, DEAD, 443, SYN);
    clockMs += 2000;
    someoneAnswers();
    assert(out(ME, 50060, DEAD, 443, SYN));
    rrForget(DEAD, 443);
    assert(rrNBad == 0);
    assert(!out(ME, 50061, DEAD, 443, SYN));

    // a place unused for long enough goes back to Unblock
    reset();
    someoneAnswers();
    out(ME, 50070, DEAD, 443, SYN);
    clockMs += 2000;
    someoneAnswers();
    assert(out(ME, 50070, DEAD, 443, SYN));
    clockMs += RR_KEEP_MS + 1;
    rrChanged = 0;
    assert(!out(ME, 50071, DEAD, 443, SYN));
    assert(rrNBad == 0 && rrChanged);

    // ... but use keeps it
    reset();
    someoneAnswers();
    out(ME, 50080, DEAD, 443, SYN);
    clockMs += 2000;
    someoneAnswers();
    assert(out(ME, 50080, DEAD, 443, SYN));
    for (int i = 0; i < 5; i++) {
        clockMs += RR_IDLE_MS - 1000;
        assert(out(ME, 50080, DEAD, 443, ACK));
    }
    assert(out(ME, 50081, DEAD, 443, SYN));

    // a full list makes room by dropping the place nearest to expiring
    reset();
    for (int i = 0; i < RR_BAD + 5; i++) {
        clockMs += 10;
        rrMark(DEAD + (uint32_t)i, 443, clockMs);
    }
    assert(rrNBad == RR_BAD);
    assert(rrFind(DEAD + RR_BAD + 4, 443) >= 0);

    // IPv6 and non-TCP pass
    reset();
    someoneAnswers();
    unsigned char v6[60] = {0x60};
    v6[6] = 6;
    assert(!rrOut(v6, sizeof(v6)));
    unsigned char *u = tcp(ME, 50090, DEAD, 443, SYN);
    u[9] = 17;
    assert(!rrOut(u, 40));

    puts("reroute tests passed");
    return 0;
}
