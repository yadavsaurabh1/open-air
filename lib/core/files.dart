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

import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';

import 'host.dart';

/// Asks where to put [text] and writes it there. False when the user changed their mind.
Future<bool> saveText(String name, String text, {String type = 'text/plain'}) async {
  if (Platform.isAndroid) {
    return await AndroidHost.channel.invokeMethod<bool>('saveText', {'name': name, 'type': type, 'text': text}) ?? false;
  }
  final to = await getSaveLocation(suggestedName: name);
  if (to == null) return false;
  await File(to.path).writeAsString(text, flush: true);
  return true;
}

/// What is in a file the user picks, or null when they changed their mind.
Future<String?> openText(String extension) async {
  final f = await openFile(
    acceptedTypeGroups: [
      // Android goes by type alone, and what a file app calls a .json differs
      if (!Platform.isAndroid) XTypeGroup(label: extension.toUpperCase(), extensions: [extension]),
    ],
  );
  if (f == null) return null;
  if (await f.length() > 2 * 1024 * 1024) throw const FormatException('That file is too big to be this');
  return utf8.decode(await f.readAsBytes(), allowMalformed: true);
}
