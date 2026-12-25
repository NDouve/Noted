// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

/// [bytes] as UTF-8, and whether some weren't: those are U+FFFD in the text,
/// which [notUtf8Notice] says.
({String text, bool malformed}) decodeImportText(Uint8List bytes) {
  try {
    return (text: utf8.decode(bytes), malformed: false);
  } on FormatException {
    return (text: utf8.decode(bytes, allowMalformed: true), malformed: true);
  }
}

/// The notice for a file called [fileName] with bytes that aren't UTF-8.
String notUtf8Notice(String fileName) => '"$fileName": characters that aren\'t UTF-8 are shown as \ufffd.';
