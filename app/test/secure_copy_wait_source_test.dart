// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: the text of a secure copy must not stay reachable from a
// suspended frame while the clipboard works (a lock cannot reach into a frame).
// So each function that takes the text and forwards it is not `async` (it
// returns the clipboard's future), and the one that waits is static and takes a
// future, never a String.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _after(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNonNegative, reason: '$signature moved: update this guard');
  return source.substring(start + signature.length, start + signature.length + 12);
}

void main() {
  final service = File('lib/src/encrypted_access_service.dart').readAsStringSync();
  final clipboard = File('lib/src/secure_clipboard.dart').readAsStringSync();

  test('the service\'s secureCopy forwards the text without an async frame', () {
    expect(_after(service, 'Future<bool> secureCopy(String text)').trimLeft(), startsWith('{'));
  });

  test('the service\'s secureCopy calls nothing but _copied and clipboard.copy', () {
    const signature = 'Future<bool> secureCopy(String text) {';
    final start = service.indexOf(signature);
    expect(start, isNonNegative);
    final body = service.substring(start + signature.length, service.indexOf('\n  }', start));
    expect(body, isNot(contains('async')), reason: 'no async frame (or closure) holds the text');
    expect(body, isNot(contains('=>')), reason: 'no closure holds the text');
    expect(RegExp(r'\)\s*\(').hasMatch(body), isFalse, reason: 'no call of a call result (an immediate closure)');
    final calls = {for (final m in RegExp(r'([\w.]+)\s*(<[^()]*>)?\s*\(').allMatches(body)) m.group(1)};
    expect(calls, {'if', '_copied', 'clipboard.copy', 'Future.value'});
  });

  test('the service\'s waiting function is static and takes no String', () {
    const signature = 'static Future<bool> _copied(';
    final start = service.indexOf(signature);
    expect(start, isNonNegative);
    final parameters = service.substring(start, service.indexOf(') async {', start));
    expect(parameters, isNot(contains('String')));
  });

  test('SecureClipboard.copy forwards the text without an async frame', () {
    expect(_after(clipboard, 'Future<bool> copy(String text)').trimLeft(), startsWith('{'));
  });
}
