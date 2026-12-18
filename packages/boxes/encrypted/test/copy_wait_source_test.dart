// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: the box's copy handler forwards the text to the secure copy
// without a suspended frame that holds it (a lock cannot reach into a frame):
// `_copy` is not `async`, and the waiting `_copied` is static and takes a
// future. The app's `secure_copy_wait_source_test.dart` guards the rest of the
// chain.
//
// R2 (run 2026-12-18-01, task 2): every end of an editor generation (`_drop`
// and each branch of `didUpdateWidget` that replaces the editor) calls
// `_endGeneration`, which cancels the generation's waiting copies, closes its
// origin and fires its end signal; `_copy` checks the origin.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The member that starts at [signature], up to its closing line.
String _member(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNonNegative, reason: '$signature moved: update this guard');
  final end = source.indexOf(RegExp(r'\r?\n  \}'), start);
  expect(end, greaterThan(start));
  return source.substring(start, end);
}

void main() {
  final source = File('lib/src/encrypted_module.dart').readAsStringSync();

  test('the encrypted box\'s _copy is not async and its wait takes no String', () {
    expect(source, contains('Future<bool> _copy(String text, Object origin) {'));
    const signature = 'static Future<bool> _copied(';
    final start = source.indexOf(signature);
    expect(start, isNonNegative);
    expect(source.substring(start, source.indexOf(') async {', start)), isNot(contains('String')));
  });

  test('_copy refuses when its origin is closed or the box isn\'t unlocked (R2)', () {
    final copy = _member(source, 'Future<bool> _copy(String text, Object origin) {');
    expect(copy, contains('identical(origin, _origin)'));
    expect(copy, contains('_unlocked'));
    // Before the platform is asked.
    expect(copy.indexOf('identical(origin, _origin)'), lessThan(copy.indexOf('secureCopy(')));
    expect(copy, contains('origin: origin'));
    expect(copy, contains('boxId: widget.box.boxId'));
    expect(copy, contains('pageId: _pageId'));
  });

  test('a generation ends by cancelling its copies, closing its origin and firing its signal (R2)', () {
    final end = _member(source, 'void _endGeneration() {');
    expect(end, contains('cancelCopies(origin:'));
    expect(end, contains('_origin = null'));
    expect(end, contains('_auxiliaryLock.fire()'));
  });

  test('_drop ends the generation (R2)', () {
    expect(_member(source, 'void _drop() {'), contains('_endGeneration()'));
  });

  test('every branch of didUpdateWidget that replaces the editor ends the generation (R2)', () {
    final update = _member(source, 'void didUpdateWidget(_EncryptedBox oldWidget) {');
    // The replacement: after the unchanged-body return, before the new body is
    // applied. (The other ways out lock quietly, which drops.)
    final unchanged = update.indexOf('if (body == before.body)');
    final replacing = update.indexOf('_endGeneration()', unchanged);
    final applied = update.indexOf('_applyInner(', unchanged);
    expect(unchanged, isNonNegative);
    expect(replacing, greaterThan(unchanged), reason: 'a replacement ends the old generation');
    expect(replacing, lessThan(applied), reason: 'before the new body is read, so no copy of the old one is sent');
    expect(update, contains('_lockQuietly('), reason: 'another key id and a damaged body lock quietly');
    // The new generation starts after the replacement.
    expect(update.indexOf('_beginGeneration()', replacing), greaterThan(replacing));
  });

  test('an unlock begins a generation (R2)', () {
    expect(_member(source, 'bool _openWith(SecretKeyData kek) {'), contains('_beginGeneration()'));
  });
}
