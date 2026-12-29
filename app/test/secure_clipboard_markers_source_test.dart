// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Decision 0010, invariant 3: on Windows the text of a secure copy goes on the
// clipboard only after the three formats that keep it out of clipboard
// monitors, Win+V history and the cloud clipboard are there. The runner can't
// run in a Dart test, so its source is checked.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // Without comments, and with every run of white space as one space.
  final source = File('windows/runner/flutter_window.cpp')
      .readAsStringSync()
      .replaceAll(RegExp(r'//[^\r\n]*'), '')
      .replaceAll(RegExp(r'\s+'), ' ');

  // The body of the function that starts at [signature].
  String body(String signature) {
    final start = source.indexOf(signature);
    expect(start, isNonNegative, reason: '$signature moved: update this guard');
    final open = source.indexOf('{', start);
    var depth = 0;
    for (var i = open; i < source.length; i++) {
      if (source[i] == '{') depth++;
      if (source[i] == '}' && --depth == 0) return source.substring(open + 1, i);
    }
    fail('$signature has no end');
  }

  test('the three exclusion formats are each registered and set, and one that fails is a failure', () {
    final exclusions = body('bool SetClipboardExclusions(');
    for (final name in [
      'ExcludeClipboardContentFromMonitorProcessing',
      'CanIncludeInClipboardHistory',
      'CanUploadToCloudClipboard',
    ]) {
      expect(exclusions, contains('L"$name"'));
    }
    expect(exclusions, contains('for (const wchar_t* name : names)'));
    expect(exclusions, contains('format = RegisterClipboardFormatW(name);'));
    expect(
      exclusions,
      contains('if (format == 0 || !SetClipboardBytes(format, &zero, sizeof(zero))) { return false; }'),
    );
    expect('return true;'.allMatches(exclusions), hasLength(1));
    expect(exclusions.trimRight(), endsWith('return true;'));
  });

  test('the text is put on the clipboard only once the exclusions are there, and a failure empties it', () {
    final write = body('bool WriteSecureClipboard(');
    final markers = write.indexOf('bool ok = EmptyClipboard() != 0 && SetClipboardExclusions();');
    final text = write.indexOf('if (ok) { std::wstring wide = Utf16FromUtf8(text); ok = SetClipboardBytes(CF_UNICODETEXT,');
    final emptied = write.indexOf('if (!ok) { EmptyClipboard(); } CloseClipboard();');
    expect(markers, isNonNegative, reason: 'the exclusions are set, and checked, first');
    expect(text, greaterThan(markers), reason: 'the text follows, only if they are there');
    expect(emptied, greaterThan(text), reason: 'a failure leaves nothing on the clipboard');
    expect('SetClipboardBytes('.allMatches(write), hasLength(1), reason: 'nothing else is put there');
    expect(write.trimRight(), endsWith('return ok;'));
  });

  test('a write that failed is answered as an error', () {
    final call = body('void FlutterWindow::HandleSecureClipboardCall(');
    expect(
      call,
      matches(RegExp(r'if \(WriteSecureClipboard\(hwnd, \*text, &sequence\)\) \{ result->Success\([^;]*; \} else \{ result->Error\(')),
    );
  });
}
