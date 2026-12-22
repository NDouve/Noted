// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/model/sheet_clip.dart';

import 'model_test_support.dart';

String copied(List<Object?> rows, String range, {List<Object?> styles = const []}) {
  final data = box(rows, styles: styles);
  return copyCells(shownOf(data), rangeOf(data, range))!.text;
}

void main() {
  test('a copy is the shown values with tabs between them', () {
    expect(
      copied(
        [
          [
            'a',
            {'v': 1234.5, 's': 0},
            {'f': '=1/0'},
          ],
          [null, true],
        ],
        'A1:D3',
        styles: [
          {
            'n': {'k': 'number', 'p': 2, 'g': true},
          },
        ],
      ),
      'a\t1,234.50\t#DIV/0!\t\r\n\tTRUE\t\t\r\n\t\t\t\r\n',
    );
  });

  test('tabs, line breaks and a leading quote are quoted', () {
    expect(
      copied([
        ['a\tb', 'a\nb"c', '"x"', 'a"b'],
      ], 'A1:D1'),
      '"a\tb"\t"a\nb""c"\t"""x"""\ta"b\r\n',
    );
  });

  test('a text a spreadsheet would run gets the guard, a number doesn\'t', () {
    expect(
      copied([
        [
          '=1',
          '+1',
          '-1',
          '@x',
          "'x",
          '\tx',
          '\rx',
          {'f': '="="&"A1"'},
          -1,
          1e21,
        ],
      ], 'A1:J1'),
      "'=1\t'+1\t'-1\t'@x\t''x\t\"'\tx\"\t\"'\rx\"\t'=A1\t-1\t1e+21\r\n",
    );
    Map<String, Object?> money(String symbol) => {
      'n': {'k': 'currency', 'c': symbol, 'p': 0},
    };
    expect(
      copied(
        [
          [
            {'v': -5, 's': 0},
            {'v': 5, 's': 1},
            {'v': -5, 's': 2},
          ],
        ],
        'A1:C1',
        styles: [money('€'), money('=1+'), money('A')],
      ),
      "-€5\t'=1+5\t'-A5\r\n",
    );
  });

  test('whole columns end with the cells, and too large a copy is refused', () {
    final data = box([
      [1],
      [2],
    ]);
    final clip = copyCells(shownOf(data), const CellRange(0, 0, 0, maxRows - 1, 0))!;
    expect([clip.rows, clip.columns, clip.text], [2, 1, '1\r\n2\r\n']);
    expect(copyCells(shownOf(data), const CellRange(0, 0, 0, maxCopiedCells ~/ 2, 1)), isNull);
  });

  test('tab-separated text is read back', () {
    const table = <String, List<List<String>>>{
      '': [
        [''],
      ],
      'a': [
        ['a'],
      ],
      'a\tb\r\nc\td\r\n': [
        ['a', 'b'],
        ['c', 'd'],
      ],
      'a\nb\rc': [
        ['a'],
        ['b'],
        ['c'],
      ],
      'a\n\n': [
        ['a'],
        [''],
      ],
      '\t\n': [
        ['', ''],
      ],
      '"a\tb"\t"c\nd"': [
        ['a\tb', 'c\nd'],
      ],
      '"a""b"': [
        ['a"b'],
      ],
      '""': [
        [''],
      ],
      '""""': [
        ['"'],
      ],
      'a"b\tc"': [
        ['a"b', 'c"'],
      ],
      // A quote nothing closes is a quote.
      '"a\tb\nc': [
        ['"a', 'b'],
        ['c'],
      ],
      '"a" b\tc': [
        ['"a" b', 'c'],
      ],
      '5" pipe\t"6" pipe"\tx': [
        ['5" pipe', '"6" pipe"', 'x'],
      ],
    };
    table.forEach((text, rows) => expect(parseTabbedText(text), rows, reason: '"$text"'));
  });

  test('any fields come back through quotes', () {
    final random = Random(7);
    const pieces = ['"', '""', '\t', '\n', '\r\n', 'a', ' ', "'", '=', '-1'];
    for (var i = 0; i < 2000; i++) {
      final rows = [
        for (var r = 0; r <= random.nextInt(3); r++)
          [
            for (var c = 0; c < 3; c++)
              [for (var n = 0; n < random.nextInt(5); n++) pieces[random.nextInt(pieces.length)]].join(),
          ],
      ];
      final data = SheetData([Worksheet(id: 'a', name: 'a')]);
      var filled = data;
      for (final (r, row) in rows.indexed) {
        for (final (c, text) in row.indexed) {
          if (text.isEmpty) continue;
          filled = changed(SheetCommands(filled).commitText(CellAddress(0, r, c), "'$text")).data;
        }
      }
      final clip = copyCells(ShownValues(filled), CellRange(0, 0, 0, rows.length - 1, 2))!;
      final pasted = SheetCommands(data).pasteText(clip.text, const CellAddress(0, 0, 0));
      final back = pasted is SheetChanged ? pasted.data : data;
      for (final (r, row) in rows.indexed) {
        for (final (c, text) in row.indexed) {
          // Outside Noted a text that reads as a number is one.
          expect(
            back.sheets[0].cellAt(r, c)?.content?.toString() ?? 'TextValue()',
            anyOf('TextValue($text)', 'NumberValue($text)'),
          );
        }
      }
    }
  });

  test('many opening quotes are read in one pass', () {
    final watch = Stopwatch()..start();
    for (final (text, fields) in [('"a\t' * 300000, 300001), ('"""\t' * 300000, 150001), ('"\t""\t' * 200000, 200001)]) {
      expect(parseTabbedText(text).single, hasLength(fields));
    }
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
  });

  group('a paste', () {
    final data = box(
      [
        [
          {'f': '=B1*2', 's': 0, 'c': 1},
          5,
          null,
        ],
        [
          {'v': 'old', 's': 1, 'later': 1},
          'old',
          'old',
        ],
      ],
      styles: [
        {'b': true},
        {'a': 'right'},
      ],
    );
    final commands = SheetCommands(data);
    final clip = copyCells(shownOf(data), rangeOf(data, 'A1:C1'))!;

    test('of this copy brings formulas, styles and blanks', () {
      final pasted = changed(commands.pasteClip(clip, at(data, 'A2'))).data;
      final first = cellOf(pasted, 'A2')!;
      expect(first.content, const FormulaContent('=B2*2'));
      expect(first.style!.json, {'b': true});
      expect(first.extra, {'later': 1});
      expect(first.cached, isNull);
      expect(contentAt(pasted, 'B2'), 'NumberValue(5)');
      expect(cellOf(pasted, 'C2'), isNull);
    });

    test('is known by its text, whatever the line breaks', () {
      expect(clip.matches(clip.text), isTrue);
      expect(clip.matches(clip.text.replaceAll('\r\n', '\n')), isTrue);
      expect(clip.matches('${clip.text}x'), isFalse);
    });

    test('of other text reads it as typed and keeps the style', () {
      final pasted = changed(commands.pasteText("12%\t=A1\t'=A1\r\n\tx", at(data, 'A2'))).data;
      expect(contentAt(pasted, 'A2'), 'NumberValue(0.12)');
      expect(cellOf(pasted, 'A2')!.style!.json, {
        'a': 'right',
        'n': {'k': 'percent', 'p': 0},
      });
      expect(cellOf(pasted, 'A2')!.extra, {'later': 1});
      expect(contentAt(pasted, 'B2'), 'TextValue(=A1)');
      expect(contentAt(pasted, 'C2'), 'TextValue(=A1)');
      expect(contentAt(pasted, 'B3'), 'TextValue(x)');
    });

    test('past the edge or over a cap is refused whole', () {
      const corner = CellAddress(0, maxRows - 1, maxColumns - 1);
      expect(refusalOf(commands.pasteText('1\t2', corner)), SheetRefusalReason.outsideSheet);
      expect(refusalOf(commands.pasteText('1\n2', corner)), SheetRefusalReason.outsideSheet);
      expect(refusalOf(commands.pasteClip(clip, corner)), SheetRefusalReason.outsideSheet);
      const limits = SheetLimits(cells: 6);
      expect(
        refusalOf(SheetCommands(data, limits: limits).pasteClip(clip, at(data, 'A3'))),
        SheetRefusalReason.tooManyCells,
      );
    });
  });
}
