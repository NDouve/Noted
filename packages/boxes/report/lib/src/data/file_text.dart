// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'refusal.dart';

/// Where the text of a file starts: behind its byte order mark.
int textStart(Uint8List bytes) => _hasMark(bytes, 0, bytes.length) ? 3 : 0;

/// The text of a part of a file, every character kept. Refuses bytes that
/// aren't UTF-8.
String decodeText(Uint8List bytes, int start, int end) {
  // The decoder drops a leading U+FEFF, which only means a byte order mark at
  // the start of a file.
  var marks = 0;
  while (_hasMark(bytes, start, end)) {
    marks++;
    start += 3;
  }
  final String text;
  try {
    text = utf8.decode(Uint8List.sublistView(bytes, start, end));
  } on FormatException {
    throw ReportRefusal.badFile(
      'Line ${lineAt(bytes, start)}: the text isn\'t UTF-8. Save the file as UTF-8 and pick it again.',
    );
  }
  return marks == 0 ? text : '\uFEFF' * marks + text;
}

/// The line of [position], from 1.
int lineAt(Uint8List bytes, int position) {
  var line = 1;
  for (var i = 0; i < position; i++) {
    if (bytes[i] == 0x0A || (bytes[i] == 0x0D && (i + 1 == bytes.length || bytes[i + 1] != 0x0A))) line++;
  }
  return line;
}

bool _hasMark(Uint8List bytes, int start, int end) =>
    end - start >= 3 && bytes[start] == 0xEF && bytes[start + 1] == 0xBB && bytes[start + 2] == 0xBF;
