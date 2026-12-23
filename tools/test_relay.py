#!/usr/bin/env python3
#    OpenAir
#    Copyright (C) 2026 Saurabh Kumar Yadav
#
#    This program is free software: you can redistribute it and/or modify
#    it under the terms of the GNU General Public License as published by
#    the Free Software Foundation, either version 3 of the License, or
#    (at your option) any later version.
#
#    This program is distributed in the hope that it will be useful,
#    but WITHOUT ANY WARRANTY; without even the implied warranty of
#    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#    GNU General Public License for more details.
#
#    You should have received a copy of the GNU General Public License
#    along with this program.  If not, see <https://www.gnu.org/licenses/>.
#
#    Works based on this file, AI rewrites included, stay under this license and must keep
#    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

"""Runs openair-divert's WARP backup against a made-up filter and checks what it does.

  python3 tools/test_relay.py [path to openair-divert]

Two local SOCKS servers stand in for Unblock and WARP. The Unblock one misbehaves by the port a
connection asks for, the way a filter does: resets, a block page, silence, a cut part way. The
relay runs between them and a test client, and every case says which side should have answered.
"""

import os, socket, struct, subprocess, sys, tempfile, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HELLO = b"\x16\x03\x01\x00\x05\x01\x00\x00\x01\x00"
STALL = 2

# what the pretend filter does to each port on the Unblock side
FINE, RESET, PAGE, SILENT, STALLS, CUT, REFUSED, TLS_FINE, TLS_RESET, TLS_SILENT, HTTP_SLOW, TLS_WHOLE = range(9001, 9013)
# a ClientHello too big for one packet, as the post-quantum ones are
BIG_HELLO = b"\x16\x03\x01\x07\x08\x01" + bytes(1800)


def reset(sock):
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
    sock.close()


def socks_accept(c):
    c.recv(3)
    c.sendall(b"\x05\x00")
    head = c.recv(4)
    if len(head) < 4:
        return None
    if head[3] == 1:
        c.recv(4)
    elif head[3] == 3:
        c.recv(c.recv(1)[0])
    return struct.unpack(">H", c.recv(2))[0]


def serve(name, behave):
    ls = socket.socket()
    ls.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    ls.bind(("127.0.0.1", 0))
    ls.listen(64)

    def one(c):
        try:
            port = socks_accept(c)
            if port is None:
                return
            if name == "unblock" and port == REFUSED:
                c.sendall(b"\x05\x05\x00\x01" + bytes(6))
                return
            c.sendall(b"\x05\x00\x00\x01" + bytes(6))
            behave(c, port)
        except OSError:
            pass
        finally:
            try:
                c.close()
            except OSError:
                pass

    def loop():
        while True:
            try:
                c, _ = ls.accept()
            except OSError:
                return
            threading.Thread(target=one, args=(c,), daemon=True).start()

    threading.Thread(target=loop, daemon=True).start()
    return ls


def echo(c, tag, first):
    c.sendall((b"\x16\x03\x03" if first.startswith(b"\x16\x03") else b"") + tag + first[:8])
    while True:
        d = c.recv(4096)
        if not d:
            return
        c.sendall(tag + d[:8])


def unblock(c, port):
    first = c.recv(8192)
    if port in (RESET, TLS_RESET):
        reset(c)
    elif port == PAGE:
        c.sendall(b"HTTP/1.1 403 Forbidden\r\n\r\n<title>Web Page Blocked</title>")
    elif port in (SILENT, TLS_SILENT):
        time.sleep(30)
    elif port == STALLS:
        c.sendall(b"U:" + first[:8])
        time.sleep(30)
    elif port == CUT:
        c.sendall(b"U:" + first[:8])
        c.recv(4096)
        reset(c)
    elif port == HTTP_SLOW:
        time.sleep(STALL + 1.5)
        c.sendall(b"U:slow")
    elif port == TLS_WHOLE:
        # like a real server: nothing until the whole hello is here, and the relay only waits for
        # one answer to what it sent first
        if len(first) == len(BIG_HELLO):
            echo(c, b"U:", first)
        else:
            time.sleep(30)
    else:
        echo(c, b"U:", first)


def warp(c, port):
    first = c.recv(4096)
    if first:
        echo(c, b"W:", first)


class Client:
    def __init__(self, relay, port, host=None):
        # every case gets its own address, since the relay remembers by address
        host = host or f"203.0.113.{port - 9000}"
        self.s = socket.create_connection(("127.0.0.1", relay), timeout=15)
        self.s.sendall(b"\x05\x01\x00")
        self.s.recv(2)
        self.s.sendall(b"\x05\x01\x00\x01" + socket.inet_aton(host) + struct.pack(">H", port))
        self.ok = self.s.recv(10)[1:2] == b"\x00"

    def ask(self, data, wait=15):
        self.s.settimeout(wait)
        self.s.sendall(data)
        try:
            return self.s.recv(4096)
        except (socket.timeout, ConnectionError):
            return b""

    def close(self):
        self.s.close()


def side(answer):
    body = answer[3:] if answer.startswith(b"\x16\x03\x03") else answer
    return {b"U": "Unblock", b"W": "WARP"}.get(body[:1], "nothing")


failed = []


def check(what, got, want):
    mark = "ok  " if got == want else "FAIL"
    if got != want:
        failed.append(what)
    print(f"{mark} {what}: {got}" + ("" if got == want else f", wanted {want}"))


def first_answer(relay, port, data=b"hello game", host=None):
    c = Client(relay, port, host)
    t = time.time()
    a = c.ask(data)
    c.close()
    return side(a), time.time() - t


def in_pieces(relay):
    c = Client(relay, TLS_WHOLE)
    c.s.sendall(BIG_HELLO[:1400])
    time.sleep(0.3)
    a = c.ask(BIG_HELLO[1400:])
    c.close()
    return side(a)


def udp_echo(relay):
    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.bind(("127.0.0.1", 0))

    def answer():
        d, who = server.recvfrom(2048)
        server.sendto(b"pong:" + d, who)

    threading.Thread(target=answer, daemon=True).start()
    c = socket.create_connection(("127.0.0.1", relay), timeout=5)
    c.sendall(b"\x05\x01\x00")
    c.recv(2)
    c.sendall(b"\x05\x03\x00\x01" + bytes(6))
    rep = c.recv(10)
    if rep[1:2] != b"\x00":
        return b"refused"
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    u.settimeout(3)
    head = b"\x00\x00\x00\x01" + socket.inet_aton("127.0.0.1") + struct.pack(">H", server.getsockname()[1])
    u.sendto(head + b"ping", ("127.0.0.1", struct.unpack(">H", rep[8:10])[0]))
    try:
        d, _ = u.recvfrom(2048)
    except socket.timeout:
        return b"nothing"
    finally:
        c.close()
    return d[10:]


def main():
    # with arguments: the command of another relay to check, such as the engine's own
    # (openair-engine relay), which carries no UDP
    cmd = sys.argv[1:] or [os.path.join(tempfile.gettempdir(), "openair-divert-test")]
    exe = cmd[0]
    if len(sys.argv) < 2:
        subprocess.check_call(["cc", "-std=c11", "-O2", "-Wall", "-I", ROOT + "/divert", ROOT + "/divert/proxy.c", "-o", exe])
    u, w = serve("unblock", unblock), serve("warp", warp)
    memo = os.path.join(tempfile.mkdtemp(), "places")

    def start(fallback=True):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        args = cmd + ["--listen", "127.0.0.1", "--listen-port", str(port), "--all-ports", "--debug", "1",
                "--upstream", f"127.0.0.1:{u.getsockname()[1]}", "--stall", str(STALL), "--memo", memo]
        if fallback:
            args += ["--fallback", f"127.0.0.1:{w.getsockname()[1]}"]
        p = subprocess.Popen(args, stderr=subprocess.DEVNULL)
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", port), timeout=0.2).close()
                break
            except OSError:
                time.sleep(0.1)
        return p, port

    p, r = start()
    try:
        check("a place Unblock opens stays on Unblock", first_answer(r, FINE)[0], "Unblock")
        check("TLS that Unblock opens stays on Unblock", first_answer(r, TLS_FINE, HELLO)[0], "Unblock")
        check("reset on the first message goes to WARP", first_answer(r, RESET)[0], "WARP")
        check("TLS reset goes to WARP", first_answer(r, TLS_RESET, HELLO)[0], "WARP")
        check("a hello that arrives in two pieces reaches the server whole", in_pieces(r), "Unblock")
        check("the block page goes to WARP", first_answer(r, PAGE)[0], "WARP")
        check("Unblock refusing to connect goes to WARP", first_answer(r, REFUSED)[0], "WARP")

        got, took = first_answer(r, SILENT)
        check("silence after the first message goes to WARP", got, "WARP")
        check("and within the stall time", took < STALL + 2, True)
        got, took = first_answer(r, TLS_SILENT, HELLO)
        check("TLS hello left unanswered goes to WARP", got, "WARP")
        check("a slow HTTP answer is waited for, not moved", first_answer(r, HTTP_SLOW, b"GET /poll HTTP/1.1\r\n\r\n")[0], "Unblock")

        check("second visit to a reset place goes straight to WARP", first_answer(r, RESET)[0], "WARP")
        check("another port at a reset address goes to WARP too", first_answer(r, FINE, host="203.0.113.2")[0], "WARP")
        check("a fine address is still on Unblock", first_answer(r, FINE)[0], "Unblock")

        c = Client(r, STALLS)
        check("stall part way: the first answer is Unblock's", side(c.ask(b"login")), "Unblock")
        check("stall part way: the next message gets nothing", side(c.ask(b"more", wait=STALL + 1.5)), "nothing")
        c.close()
        check("stall part way: the app's next connection is on WARP", first_answer(r, STALLS)[0], "WARP")

        c = Client(r, CUT)
        check("cut part way: the first answer is Unblock's", side(c.ask(b"login")), "Unblock")
        c.ask(b"more", wait=2)
        c.close()
        time.sleep(0.3)
        check("cut part way: the app's next connection is on WARP", first_answer(r, CUT)[0], "WARP")
        check("another server on the stalled port goes straight to WARP", first_answer(r, STALLS, host="198.51.100.7")[0], "WARP")
        check("a reset on the first message does not move the whole port", first_answer(r, RESET, host="198.51.100.8")[0], "WARP")

        saved = open(memo).read() if os.path.exists(memo) else ""
        check("the stalled port is saved for every server", f":{STALLS}" in saved, True)
        check("the fine port is not saved", f":{FINE}" in saved, False)
        p.terminate()
        p.wait()
        p, r = start()
        check("after a restart the stalled port goes straight to WARP", first_answer(r, STALLS, host="198.51.100.10")[0], "WARP")
        check("after a restart a fine place is on Unblock", first_answer(r, FINE)[0], "Unblock")

        if len(sys.argv) < 2:
            check("UDP goes out and the answer comes back", udp_echo(r), b"pong:ping")

        many = []
        threads = [threading.Thread(target=lambda: many.append(first_answer(r, RESET)[0])) for _ in range(40)]
        [t.start() for t in threads]
        [t.join() for t in threads]
        check("40 blocked connections at once all get WARP", many.count("WARP"), 40)

        w.close()
        time.sleep(0.2)
        check("with WARP down, what Unblock opens still opens", first_answer(r, TLS_FINE, HELLO)[0], "Unblock")
        check("with WARP down, a blocked place gets nothing", first_answer(r, RESET, host="198.51.100.9")[0], "nothing")
        p.terminate()
        p.wait()
        p, r = start(fallback=False)
        check("without a backup the app sees Unblock as it is", first_answer(r, FINE)[0], "Unblock")
    finally:
        p.terminate()
    print(f"\n{len(failed)} failed" if failed else "\nall passed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
