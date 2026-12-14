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
// packet path, so it is not a race. Everything that is not a watched ClientHello passes untouched.
//
// Usage: openair-divert [--ttl N] [--split N] [--fake copy|clean] [--port P ...] [--debug 0|1|2]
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
    WinDivertHelperCalcChecksums(packet, len, addr, 0);
    send1(what, packet, len, addr);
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
                     "outbound and tcp and tcp.PayloadLength > 5 and tcp.Payload[0] == 0x16 and "
                     "tcp.Payload[1] == 0x03 and tcp.Payload[5] == 0x01 and (");
    for (int i = 0; i < opt.nports && n < (int)sizeof(filter) - 32; i++) {
        n += snprintf(filter + n, sizeof(filter) - n, "%stcp.DstPort == %u", i ? " or " : "", opt.ports[i]);
    }
    snprintf(filter + n, sizeof(filter) - n, ")");
    return filter;
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc;) {
        int used = commonOption(i, argc, argv);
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
        if (!desync(packet, len, emit, &addr)) send1("pass", packet, len, &addr);
    }
    WinDivertClose(h);
    return 0;
}
