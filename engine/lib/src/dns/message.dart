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

import 'dart:math';
import 'dart:typed_data';

/// Just enough DNS wire format to read answers and rewrite addresses in place.

int skipName(Uint8List m, int off) {
  while (true) {
    final n = m[off];
    if (n == 0) return off + 1;
    if (n & 0xC0 == 0xC0) return off + 2;
    off += n + 1;
  }
}

String readName(Uint8List m, int off) {
  final labels = <String>[];
  var jumps = 0;
  while (jumps < 20) {
    final n = m[off];
    if (n == 0) break;
    if (n & 0xC0 == 0xC0) {
      off = ((n & 0x3F) << 8) | m[off + 1];
      jumps++;
      continue;
    }
    labels.add(String.fromCharCodes(m.sublist(off + 1, off + 1 + n)));
    off += n + 1;
  }
  return labels.join('.');
}

int u16(Uint8List m, int o) => (m[o] << 8) | m[o + 1];
int u32(Uint8List m, int o) => (m[o] << 24) | (m[o + 1] << 16) | (m[o + 2] << 8) | m[o + 3];

int questionEnd(Uint8List m) {
  var off = 12;
  for (var i = 0; i < u16(m, 4); i++) {
    off = skipName(m, off) + 4;
  }
  return off;
}

class Rr {
  final int type, ttl, offset, length;
  Rr(this.type, this.ttl, this.offset, this.length);
}

/// Answer, authority and additional records: type, TTL and where the data sits.
List<Rr> records(Uint8List m) {
  final out = <Rr>[];
  var off = questionEnd(m);
  final count = u16(m, 6) + u16(m, 8) + u16(m, 10);
  for (var i = 0; i < count; i++) {
    off = skipName(m, off);
    final type = u16(m, off), ttl = u32(m, off + 4), len = u16(m, off + 8);
    off += 10;
    out.add(Rr(type, ttl, off, len));
    off += len;
  }
  return out;
}

int rcode(Uint8List m) => m[3] & 0x0F;

/// (name, type) of the first question.
(String, int) question(Uint8List q) {
  final end = skipName(q, 12);
  return (readName(q, 12).toLowerCase(), u16(q, end));
}

Uint8List buildQuery(String name, [int type = 1]) {
  final b = BytesBuilder();
  final id = Random().nextInt(0x10000);
  b.add([id >> 8, id & 0xFF, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]);
  for (final label in name.split('.').where((l) => l.isNotEmpty)) {
    b.addByte(label.length);
    b.add(label.codeUnits);
  }
  b.add([0, type >> 8, type & 0xFF, 0, 1]);
  return b.toBytes();
}

/// A reply with only the question and an error code (2 = server failure); [truncated] sets TC.
/// A question that can't be read gets a bare header back.
Uint8List errorReply(Uint8List q, {int code = 2, bool truncated = false}) {
  int? end;
  try {
    end = questionEnd(q);
  } catch (_) {}
  if (q.length < 12) q = Uint8List(12)..setRange(0, q.length, q);
  if (end == null || end > q.length) end = 12;
  final r = Uint8List.fromList(q.sublist(0, end));
  r[2] = 0x80 | (q[2] & 0x01) | (truncated ? 0x02 : 0);
  r[3] = 0x80 | code;
  if (end == 12) r[4] = r[5] = 0;
  r[6] = r[7] = r[8] = r[9] = r[10] = r[11] = 0;
  return r;
}

/// IPv4 addresses in the answer: offsets of A records, and of HTTPS records' ipv4hint.
List<int> ipv4Positions(Uint8List m, int qtype) {
  final pos = <int>[];
  for (final r in records(m)) {
    if (r.type == 1 && r.length == 4) {
      pos.add(r.offset);
    } else if (r.type == 65 && qtype == 65) {
      var p = skipName(m, r.offset + 2);
      final end = r.offset + r.length;
      while (p + 4 <= end) {
        final key = u16(m, p), len = u16(m, p + 2);
        p += 4;
        if (key == 4) {
          for (var a = p; a + 4 <= p + len; a += 4) {
            pos.add(a);
          }
        }
        p += len;
      }
    }
  }
  return pos;
}

String ipString(List<int> b) => b.join('.');
List<int> ipBytes(String s) => s.split('.').map(int.parse).toList();
