// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: the box's copy handler forwards the text to the secure copy
// without a suspended frame that holds it (a lock cannot reach into a frame):
// `_copy` is not `async`, and the waiting `_copied` is static and takes a
// future. The app's `secure_copy_wait_source_test.dart` guards the rest of the
// chain.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the encrypted box\'s _copy is not async and its wait takes no String', () {
    final source = File('lib/src/encrypted_module.dart').readAsStringSync();
    expect(source, contains('Future<bool> _copy(String text) {'));
    const signature = 'static Future<bool> _copied(';
    final start = source.indexOf(signature);
    expect(start, isNonNegative);
    expect(source.substring(start, source.indexOf(') async {', start)), isNot(contains('String')));
  });
}
