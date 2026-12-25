// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';

// Lane ai-reads: the text of a Plan or a Map box, made from its stored snapshot.

void main() {
  test('a snapshot is given whole, in a fence longer than any run of backticks in it', () {
    const plain = 'Floor plan\nUnits: metric. Scaled.\nRooms (centerline area, perimeter):\n- Kitchen: 12 m², 14 m';
    expect(snapshotAiText(plain), '```\n$plain\n```');
    for (var run = 0; run <= 5; run++) {
      final text = 'a\n${'`' * run}\n**note** · box `x`';
      final f = '`' * (run + 1 < 3 ? 3 : run + 1);
      expect(snapshotAiText(text), '$f\n$text\n$f', reason: 'run $run');
    }
  });

  test('no snapshot or a blank one is null', () {
    for (final s in ['', ' ', '\n', ' \r\n\t ']) {
      expect(snapshotAiText(s), isNull, reason: jsonEncode(s));
    }
  });

  test('control and bidirectional characters become a dot, tabs and line separators a space; every line break is LF', () {
    expect(snapshotAiText('a\u0000b\tc\u001bd\u0085e\u202ef\u2066g\u200bh\u2028i\ufeffj'), '```\na·b c·d·e·f·g·h i·j\n```');
    expect(snapshotAiText('a\r\nb\rc\nd'), '```\na\nb\nc\nd\n```');
  });

  test('16 KiB is shown whole; more is cut on a character boundary, with the whole size', () {
    final full = 'a' * snapshotReadMaxBytes;
    expect(snapshotAiText(full), '```\n$full\n```');
    expect(snapshotAiText('${full}b'), '```\n$full\n```\n… (16 KB in all)');
    final lines = snapshotAiText('€' * 10000)!.split('\n'); // 30000 bytes
    expect(lines[1], '€' * (snapshotReadMaxBytes ~/ 3));
    expect(lines.sublist(2), ['```', '… (29 KB in all)']);
  });

  test('the filter sees the cleaned text, and the fence is chosen from what it returns', () {
    final seen = <String>[];
    final out = snapshotAiText('x\u202ey ````', filter: (s) {
      seen.add(s);
      return s.replaceAll('````', 'z');
    });
    expect(seen, ['x·y ````']);
    expect(out, '```\nx·y z\n```');
  });
}
