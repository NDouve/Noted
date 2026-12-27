// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;

void main() {
  test('a name is cut at 100 characters, and not at 100', () {
    expect(shownName('a' * 100), 'a' * 100);
    expect(shownName('a' * 101), 'a' * 100);
  });

  test('what is over a cap never reads as the cap', () {
    const mib = 1024 * 1024;
    String refusal(int length, int most) {
      try {
        checkFileLength(length, most);
      } on ImportException catch (e) {
        return e.reason;
      }
      return 'read';
    }

    expect(refusal(256 * mib, 256 * mib), 'read');
    expect(refusal(256 * mib + 1, 256 * mib), 'is 257 MB. The most this device reads is 256 MB');
    expect(refusal(1300 * mib, 256 * mib), 'is 1,300 MB. The most this device reads is 256 MB');
  });

  test('a name of characters that can’t be seen is none', () {
    for (final name in [
      ...['', ' \n\t', '\u200B', '\u2060\u00AD', '\uFEFF \u200D', '\u3164', '\u2800\u2800', '\uFE0F', '\u061C\u200F'],
      ...['\u{E0041}\u{E007F}', '\u180E\u034F', '\uFFA0\u115F', '\u200B' * 5000],
    ]) {
      expect(shownName(name), '', reason: name.runes.map((rune) => rune.toRadixString(16)).join(' '));
    }
  });

  test('within a name they stay, where they join letters and pictures', () {
    for (final name in ['a\u200Db', '👩\u200D🔧', '❤\uFE0F', 'می\u200Cخواهم', 'a\u00ADb']) {
      expect(shownName(name), name);
    }
    expect(shownName('\u200Ba'), '\u200Ba');
  });
}
