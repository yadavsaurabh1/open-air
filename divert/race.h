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

// The faster route for games over UDP, for the proxy on macOS and Android (steer.h does the same to
// packets on Windows and Linux). A flow here leaves from a socket of ours, so nothing has to be
// rewritten: a few sockets each send a probe that dies a few hops out, and the one whose probe is
// answered first is on the shortest path. The flow uses that socket from then on. IPv4 only.
//
// The answers are ICMP errors. macOS hands them to an unprivileged ICMP socket, Linux and Android
// to the sending socket's error queue, so neither needs root.
//
// The includer includes desync.h first.

#include <poll.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#ifdef __linux__
#include <linux/errqueue.h>
#endif

#define RACE_TRIES 6
#define RACE_WAIT_US 150000
#define RACE_GRACE_US 2000
#define RACE_PROBE_LEN (STUN_LEN + 8) // longer than a decoy, so their answers can be told apart
#define RACE_PER_WINDOW 12
#define RACE_WINDOW_US 2000000ll
#define RACE_REST_US 60000000ll

static int raceTtl = 0;

static long long raceNow(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000000ll + t.tv_nsec / 1000;
}

// Torrents open many flows at once and gain nothing here, and a network whose routers don't answer
// would only add a wait to every flow.
static pthread_mutex_t raceLock = PTHREAD_MUTEX_INITIALIZER;
static long long raceSince = -RACE_WINDOW_US, raceRest = 0;
static int raceCount = 0;

static int raceRoom(long long now) {
    pthread_mutex_lock(&raceLock);
    if (now - raceSince > RACE_WINDOW_US) {
        raceSince = now;
        raceCount = 0;
    }
    int ok = now >= raceRest && raceCount < RACE_PER_WINDOW;
    if (ok) raceCount++;
    pthread_mutex_unlock(&raceLock);
    return ok;
}

// A program asking a STUN server for its public address (calls do) tells others the answer, so all
// of its traffic has to keep leaving from the one socket.
static int raceIsStun(const unsigned char *b, size_t n) {
    return n >= STUN_LEN && b[0] < 2 && getBE32(b + 4) == 0x2112a442;
}

static uint16_t racePort(int s) {
    struct sockaddr_in a = {0};
    socklen_t len = sizeof(a);
    return getsockname(s, (struct sockaddr *)&a, &len) == 0 ? ntohs(a.sin_port) : 0;
}

static int raceSend(int s, const struct sockaddr_in *to) {
    static const unsigned char software[8] = {0x80, 0x22, 0, 4, 'o', 'a', 'i', 'r'};
    unsigned char m[RACE_PROBE_LEN];
    int ttl = 64, low = opt.ttl, probe = raceTtl;
    socklen_t len = sizeof(ttl);
    getsockopt(s, IPPROTO_IP, IP_TTL, &ttl, &len);
    if (setsockopt(s, IPPROTO_IP, IP_TTL, &low, sizeof(low)) != 0) return 0;
    for (int i = 0; i < UDP_DECOYS; i++) {
        stunRequest(m);
        sendto(s, m, STUN_LEN, 0, (const struct sockaddr *)to, sizeof(*to));
    }
    stunRequest(m);
    m[3] = sizeof(software);
    memcpy(m + STUN_LEN, software, sizeof(software));
    setsockopt(s, IPPROTO_IP, IP_TTL, &probe, sizeof(probe));
    ssize_t n = sendto(s, m, sizeof(m), 0, (const struct sockaddr *)to, sizeof(*to));
    setsockopt(s, IPPROTO_IP, IP_TTL, &ttl, sizeof(ttl));
    return n == (ssize_t)sizeof(m);
}

#ifdef __linux__
// 1 if this socket's probe was answered
static int raceAnswer(int s) {
    int yes = 0;
    for (;;) {
        unsigned char body[RACE_PROBE_LEN + 8], extra[256];
        struct iovec v = {body, sizeof(body)};
        struct msghdr h = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = extra, .msg_controllen = sizeof(extra)};
        ssize_t n = recvmsg(s, &h, MSG_ERRQUEUE | MSG_DONTWAIT);
        if (n < 0) return yes;
        for (struct cmsghdr *c = CMSG_FIRSTHDR(&h); c; c = CMSG_NXTHDR(&h, c)) {
            if (c->cmsg_level != IPPROTO_IP || c->cmsg_type != IP_RECVERR) continue;
            struct sock_extended_err e;
            memcpy(&e, CMSG_DATA(c), sizeof(e));
            if (e.ee_origin == SO_EE_ORIGIN_ICMP && e.ee_type == 11 && n == RACE_PROBE_LEN) yes = 1;
        }
    }
}
#else
// the port whose probe this ICMP message answers, or 0
static uint16_t raceAnswer(const unsigned char *p, size_t n, const struct sockaddr_in *to) {
    if (n >= 20 && (p[0] >> 4) == 4) {
        size_t ihl = (p[0] & 15u) * 4;
        if (n < ihl) return 0;
        p += ihl;
        n -= ihl;
    }
    if (n < 8 + 28 || p[0] != 11) return 0;
    const unsigned char *q = p + 8;
    size_t qh = (q[0] & 15u) * 4;
    if (qh < 20 || n < 8 + qh + 8 || q[9] != 17 || memcmp(q + 16, &to->sin_addr, 4) != 0) return 0;
    if (getBE16(q + qh + 2) != ntohs(to->sin_port) || getBE16(q + qh + 4) != 8 + RACE_PROBE_LEN) return 0;
    return getBE16(q + qh);
}
#endif

static void raceTell(const struct sockaddr_in *to, const uint16_t *port, const int *ms, int tries, int won) {
    const unsigned char *a = (const unsigned char *)&to->sin_addr;
    char times[RACE_TRIES * 8] = "", line[192];
    int n = 0;
    for (int i = 0; i < tries; i++) {
        n += ms[i] < 0 ? snprintf(times + n, sizeof(times) - n, " -") : snprintf(times + n, sizeof(times) - n, " %d", ms[i]);
    }
    n = snprintf(line, sizeof(line), "route to %u.%u.%u.%u:%u: ", a[0], a[1], a[2], a[3], ntohs(to->sin_port));
    if (won < 0) snprintf(line + n, sizeof(line) - n, "no probe was answered, left on port %u", port[0]);
    else if (won == 0) snprintf(line + n, sizeof(line) - n, "kept port %u, probe answers in ms:%s", port[0], times);
    else snprintf(line + n, sizeof(line) - n, "port %u instead of %u, probe answers in ms:%s", port[won], port[0], times);
    printf("%s\n", line);
    fflush(stdout);
}

// Picks the socket for a new flow to `to`: `own` or a new one on a shorter path, which the caller
// then has to close. `bindIt` readies a new socket (its interface). The decoys have been sent from
// the socket that comes back. -1: no race was run, nothing was sent.
static int race(int own, const struct sockaddr_in *to, void (*bindIt)(int)) {
    long long began = raceNow();
    if (raceTtl <= 0 || !raceRoom(began)) return -1;
    int s[RACE_TRIES], ms[RACE_TRIES], tries = 0, lead = -1, answered = 0;
    uint16_t port[RACE_TRIES];
    long long leadAt = 0;
    struct sockaddr_in any = {.sin_family = AF_INET};
    if (!racePort(own) && bind(own, (struct sockaddr *)&any, sizeof(any)) != 0) return -1;
#ifndef __linux__
    int icmp = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP);
    if (icmp < 0) return -1;
    bindIt(icmp);
#endif
    for (int i = 0; i < RACE_TRIES; i++) {
        int f = i ? socket(AF_INET, SOCK_DGRAM, 0) : own;
        if (f < 0) break;
        if (i) {
            bindIt(f);
            if (bind(f, (struct sockaddr *)&any, sizeof(any)) != 0) {
                close(f);
                break;
            }
        }
        s[tries] = f;
        port[tries] = racePort(f);
        ms[tries++] = -1;
    }
#ifdef __linux__
    int on = 1, off = 0;
    for (int i = 0; i < tries; i++) setsockopt(s[i], IPPROTO_IP, IP_RECVERR, &on, sizeof(on));
#endif
    began = raceNow();
    for (int i = 0; i < tries; i++) raceSend(s[i], to);
    while (answered < tries) {
        long long now = raceNow(), left = began + RACE_WAIT_US - now;
        if (lead >= 0 && leadAt + RACE_GRACE_US - now < left) left = leadAt + RACE_GRACE_US - now;
        if (left <= 0) break;
#ifdef __linux__
        struct pollfd p[RACE_TRIES];
        for (int i = 0; i < tries; i++) p[i] = (struct pollfd){.fd = ms[i] < 0 ? s[i] : -1};
        if (poll(p, (nfds_t)tries, (int)((left + 999) / 1000)) <= 0) continue;
        now = raceNow();
        for (int i = 0; i < tries; i++) {
            if (!(p[i].revents & POLLERR) || !raceAnswer(s[i])) continue;
#else
        struct pollfd p = {.fd = icmp, .events = POLLIN};
        if (poll(&p, 1, (int)((left + 999) / 1000)) <= 0) continue;
        unsigned char b[1500];
        ssize_t n = recv(icmp, b, sizeof(b), 0);
        now = raceNow();
        uint16_t from = n > 0 ? raceAnswer(b, (size_t)n, to) : 0;
        for (int i = 0; from && i < tries; i++) {
            if (port[i] != from || ms[i] >= 0) continue;
#endif
            ms[i] = (int)((now - began) / 1000);
            answered++;
            if (lead < 0) {
                lead = i;
                leadAt = now;
            } else if (i == 0) {
                lead = 0; // a near tie goes to the flow's own socket
            }
        }
    }
#ifdef __linux__
    for (int i = 0; i < tries; i++) {
        setsockopt(s[i], IPPROTO_IP, IP_RECVERR, &off, sizeof(off));
        raceAnswer(s[i]);
        int e;
        socklen_t len = sizeof(e);
        getsockopt(s[i], SOL_SOCKET, SO_ERROR, &e, &len);
    }
#else
    close(icmp);
#endif
    if (lead < 0) {
        pthread_mutex_lock(&raceLock);
        raceRest = raceNow() + RACE_REST_US;
        pthread_mutex_unlock(&raceLock);
    }
    raceTell(to, port, ms, tries, lead);
    int won = lead > 0 ? lead : 0;
    for (int i = 1; i < tries; i++) {
        if (i != won) close(s[i]);
    }
    return s[won];
}
