// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: the formula paste waits for the clipboard in `_pasteShifted`.
// What a function waits with stays reachable while it waits, and a String
// (the copied formula, text of the document) cannot be held weakly, so the
// function must not take one: it reads the copied formula after the wait, from
// the weakly held `TableFormulas`. The garbage collection test of the pending
// table-formula paste (the encrypted box's `editor_released_test.dart`) shows
// the rest.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the formula paste carries no text across its clipboard wait', () {
    final source = File('lib/src/table_formulas.dart').readAsStringSync();
    final start = source.indexOf('Future<void> _pasteShifted({');
    expect(start, isNonNegative, reason: '_pasteShifted moved: update this guard');
    final end = source.indexOf('}) async {', start);
    final parameters = source.substring(start, end);
    expect(parameters, isNot(contains('String')), reason: 'a String parameter would be held across the wait');
    expect(parameters, isNot(contains('text')), reason: 'copied text must be read after the wait');
    expect(parameters, contains('WeakReference<TableFormulas>'));
  });
}
