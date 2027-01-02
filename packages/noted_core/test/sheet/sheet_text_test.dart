// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart' show RawJson;
import 'package:noted_core/sheet.dart';

import 'sheet_support.dart';

/// The rows of the only part of an answer, without its heading and columns.
List<String> rowsOf(Object? json, {String? range, WorkBudget? budget, String Function(String)? filter}) {
  final lines = linesOf(json, range: range, budget: budget, filter: filter);
  final start = lines.indexOf('') + 3;
  final end = lines.indexOf('', start);
  return lines.sublist(start, end < 0 ? null : end);
}

void main() {
  test('an answer: the sheets, a part and what is left', () {
    final json = boxOf(
      [
        sheetOf('Budget', [
          ['Item', 'Cost', 'Total'],
          [
            'Rent',
            {'v': 1200, 's': 0},
            {'f': '=B2*12', 's': 0},
          ],
          3,
          for (var row = 0; row < 900; row++) ['Row $row of the budget'],
        ], header: true),
        sheetOf('Notes', []),
        sheetOf('My sheet', [
          ['x'],
        ]),
      ],
      styles: [
        {
          'n': {'k': 'number', 'p': 2, 'g': true},
        },
      ],
    );
    final lines = linesOf(json);
    expect(lines.sublist(0, 11), [
      'Sheet box, 3 sheets',
      '"Budget": A1:C905, first row is a header',
      '"Notes": empty',
      '"My sheet": A1',
      '',
      startsWith('Budget!A1:C'),
      '\tA\tB\tC',
      '1\tItem\tCost\tTotal',
      '2\tRent\t1,200.00\t14,400.00 ⟦=B2*12⟧',
      '6\tRow 0 of the budget',
      '7\tRow 1 of the budget',
    ]);
    final last = int.parse(lines[5].split('C').last);
    final row = lines.indexWhere((line) => line.startsWith('$last\t'));
    expect(lines.sublist(row + 1), [
      '',
      "Not shown: 'Budget'!A${last + 1}:A905",
      "Not shown: 'My sheet'!A1",
      "Read more with read_box and range, for example 'Budget'!A${last + 1}:A905",
    ]);
    // The rest starts lower, so the header is given again.
    expect(linesOf(json, range: "'Budget'!A${last + 1}:A905").sublist(0, 7), [
      'Sheet box, 3 sheets',
      '"Budget": A1:C905, first row is a header',
      '',
      startsWith('Budget!A${last + 1}:A'),
      '\tA',
      '1\tItem',
      '${last + 1}\tRow ${last - 5} of the budget',
    ]);
  });

  test('values, formats, dates, errors and formulas as the box shows them', () {
    final json = mainOf(
      [
        [
          'text',
          1.5,
          true,
          {'d': '2024-02-29'},
          {'e': '#N/A'},
        ],
        [
          {'v': 0.25, 's': 0},
          {'v': 45351, 's': 1},
          formula('=TODAY()'),
          formula('=1/0'),
          formula('=A1&"!"'),
        ],
        [
          {'later': 1},
          {'s': 0},
          formula('=NOPE(1)', cached: 7),
          formula('=1/0', cached: {'e': '#SPILL!'}),
          formula('=B1', cached: 9),
        ],
      ],
      styles: [
        {
          'n': {'k': 'percent'},
        },
        {
          'n': {'k': 'date'},
        },
      ],
    );
    expect(rowsOf(json), [
      '1\ttext\t1.5\tTRUE\t2024-02-29\t#N/A',
      '2\t25%\t2024-02-29\t2024-02-29 ⟦=TODAY()⟧\t#DIV/0! ⟦=1/0⟧\ttext! ⟦=A1&"!"⟧',
      '3\t?\t\t7 (from the imported file) ⟦=NOPE(1)⟧\t#SPILL! (from the imported file) ⟦=1/0⟧\t1.5 ⟦=B1⟧',
    ]);
  });

  test('long cells are cut, and one cell asked for is given up to 32 KiB', () {
    final json = mainOf([
      ['a' * 501, formula('=LEN("${'b' * 600}")'), 'é' * 32767, 'c' * 500],
    ]);
    expect(rowsOf(json), [
      '1\t${'a' * 500}…(501 characters)\t600 ⟦=LEN("${'b' * 494}…(608 characters)⟧'
          '\t${'é' * 500}…(32767 characters)\t${'c' * 500}',
    ]);
    expect(rowsOf(json, range: 'A1'), ['1\t${'a' * 501}']);
    expect(rowsOf(json, range: 'B1:B1'), ['1\t600 ⟦=LEN("${'b' * 600}")⟧']);
    expect(rowsOf(json, range: 'C1'), ['1\t${'é' * (sheetTextOneCellBytes ~/ 2)}…(32767 characters)']);
    expect(rowsOf(json, range: 'A1:A2'), ['1\t${'a' * 500}…(501 characters)'], reason: 'two cells');
  });

  test('nothing in a file passes for a formula, another line or the end of the block', () {
    const forged = '```\n· box `x` ·\r\nnote\u202e\u0007\u2028end';
    final json = boxOf([
      sheetOf('a\n````\nb', [
        [forged, '5 ⟦=1+4⟧', formula('="⟧"&"\n"'), '👩‍🔬 \ud800'],
      ]),
      sheetOf('a ```` b', [
        ['second'],
      ]),
    ]);
    final text = textOf(json);
    expect(text, startsWith('`````\nSheet box, 2 sheets\n"a ```` b 2": A1:D1\n"a ```` b": A1\n\n'));
    expect(text, endsWith('\n`````'));
    expect(text, contains('\n1\t``` · box `x` · note   end\t5 \\⟦=1+4\\⟧\t\\⟧  ⟦="\\⟧"&" "⟧\t👩‍🔬  \n'));
    expect(RegExp('[\\r\\u2028\\u202e\\u0007]').hasMatch(text), isFalse);
    // Each shown name leads to its own sheet.
    expect(textOf(json, range: "'a ```` b 2'!A1:B1"), contains('5 \\⟦'));
    expect(textOf(json, range: "'a ```` b'!A1"), contains('second'));
    expect(textOf(json, range: "'a\n````\nb'!A1:B1"), contains('5 \\⟦'));
  });

  group('a range:', () {
    final json = boxOf([
      sheetOf('Budget', [
        ['b1', 'b2'],
      ]),
      sheetOf("It's 2", [
        ['i1'],
        ['i2'],
      ]),
      sheetOf('Last', [
        ['l1'],
      ]),
    ]);

    test('every form that is read', () {
      final forms = {
        'A1:B9': 'b1 b2', 'b1': 'b2', r'$A$1': 'b1', 'B1:A1': 'b1 b2', 'budget!A1': 'b1', "'BUDGET'!A1": 'b1', //
        "'It''s 2'!A2": 'i2', "it's 2!A1:A2": 'i1 i2', ' Last ! A1 ': 'l1', "'Budget:Last'!A1:A1": 'b1 i1 l1', //
        "'Last:It''s 2'!A1:C9": 'i1 i2 l1', 'XFD1048576': '', 'Last!B1:C9': '',
      };
      forms.forEach((range, cells) {
        final text = textOf(json, range: range);
        expect(RegExp(r'\b[bil]\d\b').allMatches(text).map((m) => m[0]).join(' '), cells, reason: range);
        expect(text.contains('No filled cells in that range.'), cells.isEmpty, reason: range);
      });
    });

    test('its form is known without the box', () {
      for (final range in ['A1:B9', r' $A$1 ', 'Other!A1', "'It''s 2'!A2", 'XFD1048576']) {
        expect(isSheetRange(range), isTrue, reason: range);
      }
      for (final range in [
        '', 'Budget', 'Budget!', 'A0', 'XFE1', 'A1048577', 'A1:B', 'A:B', '1:2', 'A1;B2', 'A99999999999999999999', //
        '!A1', ' !A1', "''!A1", 'First:!A1', ':Last!A1', "':'!A1", 'First:Middle:Last!A1', "'First:Middle:Last'!A1",
      ]) {
        expect(isSheetRange(range), isFalse, reason: range);
      }
    });

    test('a refusal gives the form and the names, on one line', () {
      for (final range in [
        '', 'Budget', 'Budget!', 'Other!A1', '!A1', 'A0', 'XFE1', 'A1048577', 'A1:B', 'A:B', '1:2', 'A1;B2', //
        "'Budget:Other'!A1", 'A99999999999999999999', 'Budget!A1:Last!B2',
      ]) {
        final answer = sheetAiText(json, range: range)!;
        expect(answer.isError, isTrue, reason: range);
        expect(
          answer.text,
          "Give the range as 'Sheet name'!A1:F40 or 'Sheet name'!B2, with one of these sheets: "
          "``` 'Budget', 'It''s 2', 'Last' ```.",
        );
      }
      final many = boxOf([for (var i = 0; i < 60; i++) sheetOf(i == 0 ? '`\n```' : 'S$i', [])]);
      final text = sheetAiText(many, range: 'x!A1')!.text;
      expect(text, contains("sheets: ```` '` ```', 'S1', "));
      expect(text, endsWith("'S49' ```` and 10 more."));
      expect(text, isNot(contains('\n')));
    });
  });

  test('data that is no version 1 sheet has no text', () {
    for (final json in <Object?>[
      null, 'x', <Object?>[], <String, Object?>{}, {'v': 2, 'sheets': <Object?>[]}, boxOf([]), //
      mainOf([
        [double.infinity],
      ]),
      mainOf([
        [<Object?>[]],
      ]),
      boxOf([sheetOf('A', []), sheetOf('a', [])]),
    ]) {
      expect(sheetAiText(json), isNull, reason: '$json');
      expect(sheetSearchPlaces(json), isNull, reason: '$json');
    }
  });

  group('caps:', () {
    test('their sizes', () {
      expect((sheetTextBytes, sheetTextColumns, sheetTextRestLines, sheetTextSheetLines), (16384, 40, 10, 50));
      expect((sheetTextCellLength, sheetTextOneCellBytes, sheetTextHeaderBytes), (500, 32768, 4096));
    });

    test('16 KiB of cells and 40 columns', () {
      final long = mainOf([
        for (var row = 0; row < 3000; row++) ['é' * 20],
      ]);
      final lines = linesOf(long);
      final shown = utf8.encode(lines.sublist(lines.indexOf('') + 1, lines.lastIndexOf('')).join('\n')).length;
      expect(shown, inInclusiveRange(sheetTextBytes - 100, sheetTextBytes));

      final wide = linesOf(mainOf([List.filled(100, 1), List.filled(90, 2)]));
      expect(wide[3], 'Main!A1:AN2');
      expect(wide[4].split('\t').length - 1, sheetTextColumns);
      expect(restOf(wide), ["'Main'!AO1:CV2"]);

      // The limits hold with the longest cells and header, and there is a cell
      // all the same.
      final heavy = mainOf([
        for (var row = 0; row < 3; row++) List.filled(40, formula('="${'⟦' * 600}"')),
      ], header: true);
      final text = textOf(heavy, range: 'A2:AN3');
      expect(text, contains('\n2\t'));
      expect(utf8.encode(text).length, lessThan(sheetTextBytes + 1024));
    });

    test('a first row too long for one answer ends early, and the columns it has no room for are listed', () {
      // 505 bytes a cell: 32 fit.
      final json = mainOf([
        List.filled(38, 'x' * 500),
        ['y', for (var i = 1; i < 38; i++) 'last$i'],
      ]);
      final lines = linesOf(json);
      final heading = RegExp(r'^Main!A1:([A-Z]+)\d+$').firstMatch(lines[3])!;
      final shown = lines[4].split('\t').length - 1;
      expect(shown, inInclusiveRange(20, 37));
      expect(columnLetters(shown - 1), heading[1]);
      expect(lines[5].split('\t').length - 1, shown);
      // Every filled cell is shown, or in a range that is named.
      final next = columnLetters(shown);
      expect(restOf(lines).first, startsWith("'Main'!$next"));
      final rest = [for (final range in restOf(lines)) textOf(json, range: range)].join();
      for (var i = shown; i < 38; i++) {
        expect(rest, contains('last$i'), reason: 'column ${columnLetters(i)}');
      }
    });

    test('a header is given again up to 4 KiB', () {
      List<String> below(int length) => rowsOf(
        mainOf([
          ['h' * length, 'h' * length, for (var i = 0; i < 8; i++) 'h' * 500],
          ['x', 'x', for (var i = 0; i < 8; i++) 'x'],
        ], header: true),
        range: 'A2:J2',
      );
      expect(below(20), [startsWith('1\thhh'), startsWith('2\tx')]);
      expect(below(200), [startsWith('2\tx')]);
    });

    test('16 KiB over the end of one sheet and the start of the next', () {
      int bytesOf(List<String> lines) => utf8.encode(lines.join('\n')).length;
      var shown = 0, listed = 0;
      for (var last = 180; last <= 260; last++) {
        final lines = linesOf(
          boxOf([
            sheetOf('A', [
              for (var row = 0; row < 32; row++) ['a' * 500],
              ['b' * last],
            ]),
            sheetOf('QuarterlyForecast', [
              ['x'],
            ]),
          ]),
        );
        final rest = restOf(lines);
        final start = lines.indexOf('');
        final end = rest.isEmpty ? lines.length : lines.lastIndexOf('');
        expect(bytesOf(lines.sublist(start, end)), lessThanOrEqualTo(sheetTextBytes), reason: '$last');
        if (lines.contains('QuarterlyForecast!A1')) {
          expect(lines.sublist(lines.indexOf('QuarterlyForecast!A1')), ['QuarterlyForecast!A1', '\tA', '1\tx']);
          expect(rest, isEmpty);
          shown++;
        } else {
          expect(rest.last, "'QuarterlyForecast'!A1", reason: '$last');
          listed++;
        }
      }
      expect((shown > 0, listed > 0), (true, true));
    });

    test('10 "Not shown" lines and 50 sheets', () {
      final json = boxOf([
        for (var i = 0; i < 60; i++)
          sheetOf('S$i', [
            for (var row = 0; row < 40; row++) ['x' * 400],
          ]),
      ]);
      final lines = linesOf(json);
      expect(lines.sublist(50, 53), ['"S49": A1:A40', '… and 10 more sheets', '']);
      final rest = [
        for (final line in lines)
          if (line.startsWith('Not shown')) line,
      ];
      expect(rest, hasLength(sheetTextRestLines));
      expect(rest.first, "Not shown: 'S1'!A1:A40");
      expect(rest.last, "Not shown: 'S10:S59'!A1:A40 (50 sheets)");
    });
  });

  group('data with too much in it is refused before it is decoded:', () {
    void expectTooLarge(Object? json, {required bool tooLarge}) {
      for (final range in [null, 'A1', 'nowhere!A1']) {
        final built = RowChunk.built;
        final answer = sheetAiText(json, range: range)!;
        expect(answer == (text: '[sheet too large to read]', isError: false), tooLarge, reason: '$range');
        expect(RowChunk.built == built, tooLarge);
      }
      final texts = sheetSearchPlaces(json)!;
      expect((texts.tooLarge, texts.rows.isEmpty), (tooLarge, tooLarge));
    }

    test('sheets', () {
      expect(sheetTextSheets, 200);
      List<Object?> sheets(int count) => [
        for (var i = 0; i < count; i++)
          sheetOf('S$i', [
            1048575,
            [1],
          ]),
      ];
      expectTooLarge(boxOf(sheets(200)), tooLarge: false);
      expectTooLarge(boxOf(sheets(201)), tooLarge: true);
      expect(sheetAiText({'v': 2, 'sheets': sheets(201)}), isNull);
    });

    test('cells', () {
      expect(sheetTextCells, 480000);
      final rows = List.filled(480, List.filled(1000, 1));
      expectTooLarge(mainOf(rows), tooLarge: false);
      expectTooLarge(
        mainOf([
          ...rows,
          [1],
        ]),
        tooLarge: true,
      );
    });

    test('blocks of rows', () {
      expect(sheetTextRowBlocks, 120000);
      // A cell in each of a sheet's 4,096 blocks.
      final sparse = [
        for (var i = 0; i < 4096; i++) ...[
          [1],
          255,
        ],
      ];
      List<Object?> sheets(int last) => [
        for (var i = 0; i < 29; i++) sheetOf('S$i', sparse),
        sheetOf('Last', sparse.sublist(0, 2 * last)),
      ];
      expectTooLarge(boxOf(sheets(120000 - 29 * 4096)), tooLarge: false);
      expectTooLarge(boxOf(sheets(120001 - 29 * 4096)), tooLarge: true);
    });
  });

  group('formulas over the budget', () {
    final json = mainOf([
      for (var row = 0; row < 1000; row++)
        [
          row,
          if (row < 3) formula('=${List.filled(30, 'COUNTIF(A1:A1000,$row)').join('+')}'),
          if (row == 0) formula('=A2+1'),
          if (row == 1) formula('=${List.filled(30, 'COUNTIF(A1:A1000,9)').join('+')}', cached: 30),
        ],
    ]);

    test('show … and are counted, and the rest go on', () {
      final budget = WorkBudget(40000);
      final lines = linesOf(json, range: 'A1:D3', budget: budget);
      expect(lines[5], matches(r'^1\t0\t… ⟦=COUNTIF.*⟧\t2 ⟦=A2\+1⟧$'));
      expect(lines[6], matches(r'^2\t1\t… ⟦=.*⟧\t30 \(from the imported file\) ⟦=.*⟧$'));
      expect(lines.last, '4 formulas show … or the imported file\'s value: they take more work than one read allows.');
      expect(budget.used, lessThan(budget.limit));
    });

    test('one that shows its imported value is counted; one Noted doesn\'t have isn\'t', () {
      final lines = linesOf(json, range: 'C2', budget: WorkBudget(1000));
      expect(lines.last, '1 formula shows the imported file\'s value: it takes more work than one read allows.');
      final unknown = linesOf(mainOf([
        [formula('=NOSUCH(1)', cached: 30)],
      ]), budget: WorkBudget(1000));
      expect(unknown.join('\n'), allOf(contains('30 (from the imported file)'), isNot(contains('more work'))));
    });

    test('a search has the imported value, marked, and counts the formula', () {
      final texts = sheetSearchPlaces(json, budget: WorkBudget(40000))!;
      final cells = [for (final row in texts.rows) ...row.cells];
      final kept = cells.singleWhere((c) => c.place.endsWith('!C2'));
      expect((kept.value, kept.imported), ('30', true));
      expect(texts.unfinished, 4);
    });

    test('only those shown take work', () {
      final budget = WorkBudget(sheetTextWork);
      expect(rowsOf(json, range: 'C1', budget: budget), ['1\t2 ⟦=A2+1⟧']);
      expect(budget.used, lessThan(100));
    });
  });

  test('a repeated header marks imported values and counts formulas without a result', () {
    final heavy = '=${List.filled(30, 'COUNTIF(A1:A1000,1)').join('+')}';
    final json = mainOf([
      [1, formula('=NOPE()', cached: 'Cost'), formula(heavy)],
      for (var row = 1; row < 1000; row++) [row],
    ], header: true);
    final lines = linesOf(json, range: 'A2:C2', budget: WorkBudget(40000));
    expect(lines.sublist(5), ['1\t1', '2\t1'], reason: 'only the columns shown count');
    final wide = mainOf([
      [1, formula('=NOPE()', cached: 'Cost'), formula(heavy)],
      ['x', 'y', 'z'],
      for (var row = 2; row < 1000; row++) [row],
    ], header: true);
    expect(linesOf(wide, range: 'A2:C2', budget: WorkBudget(40000)).sublist(5), [
      '1\t1\tCost (from the imported file)\t…',
      '2\tx\ty\tz',
      '',
      '1 formula shows …: it takes more work than one read allows.',
    ]);
  });

  group('a repeated header takes no work from the cells asked for', () {
    // About 6,000 units a COUNTIF; a formula may take 30,000 of the 120,000.
    String counts(int times, [int n = 1]) => '=${List.filled(times, 'COUNTIF(A3:A2002,$n)').join('+')}';
    Map<String, Object?> under(List<Object?> header, List<Object?> asked) => mainOf([
      header,
      asked,
      for (var row = 0; row < 2000; row++) [1],
    ], header: true);

    test('when it is too long to be shown: nothing past its end is worked out', () {
      final json = under([...List.filled(9, 'h' * 500), formula(counts(6))], [formula(counts(4)), for (var i = 0; i < 8; i++) null, 'end']);
      final budget = WorkBudget(120000);
      expect(rowsOf(json, range: 'A2:J2', budget: budget), ['2\t8000 ⟦${counts(4)}⟧${'\t' * 9}end']);
      expect(budget.used, lessThan(30000), reason: 'the formula asked for');
      expect((budget.givenUp, budget.extra.used), (0, 0));
    });

    test('nor when a tab alone is over its limit', () {
      // The row number, 8 tabs and the texts come to 4,096 bytes.
      final json = under([...List.filled(7, 'h' * 500), 'é' * 87 + 'h' * 413, formula('=A2')], ['x', for (var i = 0; i < 7; i++) null, 'y']);
      final budget = WorkBudget(120000);
      expect(rowsOf(json, range: 'A2:I2', budget: budget), ['2\tx${'\t' * 8}y']);
      expect(budget.extra.used, 0);
      expect(rowsOf(json, range: 'A2:H2'), [startsWith('1\thhh'), '2\tx'], reason: 'it fits to the byte');
    });

    test('when it is shown, however heavy its formulas are', () {
      final json = under(
        [formula(counts(6)), formula(counts(6, 2)), formula('=1+1'), 'h'],
        [formula(counts(4)), formula(counts(4, 3)), formula('=3+4'), 'x'],
      );
      final lines = linesOf(json, range: 'A2:D2', budget: WorkBudget(120000));
      expect(lines.sublist(5, 7), [
        '1\t…\t…\t2\th',
        '2\t8000 ⟦${counts(4)}⟧\t0 ⟦${counts(4, 3)}⟧\t7 ⟦=3+4⟧\tx',
      ]);
      expect(lines.last, '2 formulas show …: they take more work than one read allows.');
    });

    test('and one given up in it is still tried for a cell that reads it', () {
      // A1 is given up first, so B1 has half as much to use, and isn't enough.
      final json = under([formula(counts(6)), formula(counts(3))], ['x', formula('=B1+1')]);
      expect(linesOf(json, range: 'A2:B2', budget: WorkBudget(120000)).sublist(5, 7), ['1\t…\t…', '2\tx\t6001 ⟦=B1+1⟧']);
    });

    test('and both see the same moment', () {
      var reads = 0;
      final json = mainOf([
        [formula('=NOW()')],
        [formula('=A1')],
      ], header: true);
      final text = sheetAiText(json, range: 'A2', clock: () => DateTime(2026, 7, 25, 14, 30, reads++))!.text;
      final shown = [for (final line in const LineSplitter().convert(text)) if (RegExp(r'^[12]\t').hasMatch(line)) line.split(RegExp('[\t⟦]'))[1].trim()];
      expect(shown, hasLength(2));
      expect(shown[0], shown[1]);
      expect(reads, 1);
    });
  });

  test('the filter sees each value and formula whole, before a cut', () {
    final link = RegExp(r'noted:\S+');
    final seen = <String>[];
    String filter(String text) {
      seen.add(text);
      return text.replaceAll(link, '');
    }

    final json = mainOf([
      ['h noted:page/h'],
      ['go noted:page/p1', formula('=LEFT("noted:page/p2",99)'), formula('=NOPE()', cached: 'noted:page/p3')],
      ['${'a' * 495} noted:page/p4'],
    ], header: true);
    expect(rowsOf(json, filter: filter), [
      '1\th ',
      '2\tgo \t ⟦=LEFT("⟧\t (from the imported file) ⟦=NOPE()⟧',
      '3\t${'a' * 495} ',
    ]);
    expect(seen, contains('${'a' * 495} noted:page/p4'));
    expect(
      textOf(json, range: 'A3', filter: filter),
      isNot(contains('noted:')),
      reason: 'the header too',
    );
    expect(
      textOf(json, range: 'B2', filter: filter),
      isNot(contains('noted:')),
      reason: 'one cell',
    );
  });

  test('RawJson.length is the length of its text', () {
    expect(const RawJson.trusted('{"a":"é"}').length, 9);
  });
}
