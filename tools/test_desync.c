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


// Checks the opener that goes ahead of a connection that is neither TLS nor HTTP, with hand-made
// packets. Run: cc -std=c11 -I divert tools/test_desync.c -o /tmp/test_desync && /tmp/test_desync

#include "desync.h"
#include <assert.h>
static int emitted; static unsigned char last[MAXPACKET]; static unsigned lastLen;
static void emit(void *ctx, const char *what, unsigned char *p, unsigned len, const Packet *k) {
    (void)ctx; (void)what; (void)k; emitted++; memcpy(last, p, len); lastLen = len;
}
static unsigned mk(unsigned char *p, uint32_t dst, uint16_t sport, uint16_t dport, uint32_t seq, unsigned char flags, const char *data, unsigned n) {
    memset(p, 0, 40);
    p[0] = 0x45; putBE16(p + 2, (uint16_t)(40 + n)); p[8] = 64; p[9] = 6;
    putBE32(p + 12, 0x0A000005); putBE32(p + 16, dst);
    putBE16(p + 20, sport); putBE16(p + 22, dport); putBE32(p + 24, seq); p[32] = 5 << 4; p[33] = flags;
    if (n) memcpy(p + 40, data, n);
    return 40 + n;
}
int main(void) {
    unsigned char p[2048]; unsigned n;
    opt.other = 1; opt.ttl = 5;
    uint32_t srv = 0x08080808;
    // SYN, then the first data: one decoy, same length, opener then zeros, decoy TTL, same seq
    n = mk(p, srv, 5000, 17500, 1000, 0x02, NULL, 0); desyncOther(p, n, emit, NULL); assert(emitted == 0);
    char game[72]; memset(game, 0x41, sizeof(game));
    n = mk(p, srv, 5000, 17500, 1001, 0x18, game, 72); desyncOther(p, n, emit, NULL);
    assert(emitted == 1 && lastLen == n && last[8] == 5 && getBE32(last + 24) == 1001);
    assert(!memcmp(last + 40, "SSH-2.0-OpenSSH_9.6\r\n", 21) && last[40 + 21] == 0 && last[40 + 71] == 0);
    assert(p[40] == 0x41 && p[8] == 64); // the real packet is untouched
    // its second data packet: nothing
    n = mk(p, srv, 5000, 17500, 1073, 0x18, game, 72); desyncOther(p, n, emit, NULL); assert(emitted == 1);
    // the shortest data that gets a decoy: the opener and one zero
    n = mk(p, srv, 5001, 8086, 50, 0x02, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5001, 8086, 51, 0x18, game, 22); desyncOther(p, n, emit, NULL);
    assert(emitted == 2 && lastLen == 62 && !memcmp(last + 40, "SSH-2.0-OpenSSH_9.6\r\n", 21) && last[61] == 0);
    // shorter than that: nothing, the filter holds a connection whose decoy is only the opener
    n = mk(p, srv, 5009, 8086, 50, 0x02, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5009, 8086, 51, 0x18, game, 21); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5010, 8086, 50, 0x02, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5010, 8086, 51, 0x18, game, 8); desyncOther(p, n, emit, NULL);
    assert(emitted == 2);
    // HTTP, TLS, web ports, private addresses, no SYN seen, SYN-ACK: nothing
    n = mk(p, srv, 5002, 8080, 10, 0x02, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5002, 8080, 11, 0x18, "GET / HTTP/1.1\r\n", 16); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5003, 8443, 10, 0x02, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5003, 8443, 11, 0x18, "\x16\x03\x01\x00\x10\x01\x00\x00\x0c\x03\x03", 11); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5004, 443, 10, 0x02, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5004, 443, 11, 0x18, game, 72); desyncOther(p, n, emit, NULL);
    n = mk(p, 0xC0A80101, 5005, 9000, 10, 0x02, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, 0xC0A80101, 5005, 9000, 11, 0x18, game, 72); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5006, 9000, 11, 0x18, game, 72); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5007, 9000, 10, 0x12, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5007, 9000, 11, 0x18, game, 72); desyncOther(p, n, emit, NULL);
    assert(emitted == 2);
    // off: nothing
    opt.other = 0;
    n = mk(p, srv, 5008, 9000, 10, 0x02, NULL, 0); desyncOther(p, n, emit, NULL);
    n = mk(p, srv, 5008, 9000, 11, 0x18, game, 72); desyncOther(p, n, emit, NULL);
    assert(emitted == 2);
    // checksums of the decoy are right: IP header sums to 0xFFFF
    unsigned s = 0; for (int i = 0; i < 20; i += 2) s += getBE16(last + i); while (s >> 16) s = (s & 0xFFFF) + (s >> 16);
    assert(s == 0xFFFF);
    puts("all passed");
    return 0;
}
