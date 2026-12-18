// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: the text of a secure copy must not stay reachable from a
// suspended frame while the clipboard works (a lock cannot reach into a frame).
// So each function that takes the text and forwards it is not `async` (it
// returns the clipboard's future), and the one that waits is static and takes a
// future, never a String. In `SecureClipboard` (R3) the text is taken out of its
// holder, encoded and sent in one synchronous step with `binaryMessenger.send`
// (never `invokeMethod`, whose frame would hold the arguments), and the async
// part awaits the reply only. The clipboard's text is never read back by Dart
// (R6): ownership is checked by the runner.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _after(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNonNegative, reason: '$signature moved: update this guard');
  return source.substring(start + signature.length, start + signature.length + 12);
}

// The body of the member that starts at [signature] (up to its closing line).
String _body(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNonNegative, reason: '$signature moved: update this guard');
  final end = source.indexOf(RegExp(r'\r?\n  \}'), start);
  expect(end, greaterThan(start));
  return source.substring(start, end);
}

void main() {
  final service = File('lib/src/encrypted_access_service.dart').readAsStringSync();
  final clipboard = File('lib/src/secure_clipboard.dart').readAsStringSync();

  const serviceSignature =
      'Future<bool> secureCopy(String text, {required Object origin, required String boxId, required String pageId}) {';

  test('the service\'s secureCopy forwards the text without an async frame', () {
    expect(service, contains(serviceSignature));
  });

  test('the service\'s secureCopy calls nothing but _copied and clipboard.copy', () {
    final start = service.indexOf(serviceSignature);
    expect(start, isNonNegative);
    final body = service.substring(start + serviceSignature.length, service.indexOf('\n  }', start));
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
    expect(
      _after(clipboard, 'Future<bool> copy(String text, {Object? origin, String? boxId, String? pageId})').trimLeft(),
      startsWith('{'),
    );
  });

  test('SecureClipboard never calls invokeMethod for copy (R3)', () {
    expect(RegExp(r"invokeMethod\s*(<[^()]*>)?\s*\(\s*'copy'").hasMatch(clipboard), isFalse);
    expect(clipboard, contains('binaryMessenger.send'));
    expect(clipboard, contains('encodeMethodCall'));
  });

  test('the async part of SecureClipboard\'s copy never names the text (R3)', () {
    final async = _body(clipboard, 'Future<bool> _finishCopy(');
    expect(async, isNot(matches(RegExp(r'\btext\b'))), reason: 'the awaiting frame holds no text');
    expect(async, contains('decodeEnvelope'));
    // The synchronous step is not async and clears the holder.
    final step = _body(clipboard, 'Future<bool> _copy(');
    expect(step, isNot(matches(RegExp(r'\basync\b'))));
    expect(step, contains('.text = null'));
    // The holder of the sent copy is emptied in the `finally` of the send itself
    // (R-7: the Linux and web branch has a `.text = null` of its own).
    final sent = step.substring(step.indexOf('binaryMessenger.send'));
    expect(sent, contains('finally'));
    expect(sent.substring(sent.indexOf('finally')), contains('.text = null'));
  });

  test('SecureClipboard never reads the clipboard\'s text (R6)', () {
    expect(clipboard, isNot(contains('Clipboard.getData')));
    expect(clipboard, contains("'clearIfOurs'"));
  });
}
