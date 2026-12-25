// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/sheet.dart';

import 'sheet_support.dart';

/// The names of the filled cells in an answer, as their values give them, each
/// checked against its place. A header repeated above a part doesn't count.
List<String> cellsIn(List<String> lines) {
  final heading = RegExp(r'^.+!([A-Z]+)(\d+)(?::[A-Z]+\d+)?$');
  final cells = <String>[];
  for (var at = 1; at < lines.length; at++) {
    final match = lines[at - 1].isEmpty ? heading.firstMatch(lines[at]) : null;
    if (match == null || lines[at].startsWith('Not shown') || !lines[at + 1].startsWith('\t')) continue;
    final columns = lines[at + 1].split('\t');
    expect(columns[1], match[1]);
    expect(columns.length - 1, lessThanOrEqualTo(sheetTextColumns));
    for (at += 2; at < lines.length && lines[at].isNotEmpty; at++) {
      final row = lines[at].split('\t');
      if (int.parse(row.first) < int.parse(match[2]!)) continue;
      for (var i = 1; i < row.length; i++) {
        if (row[i].isEmpty) continue;
        final cell = RegExp(r'^(s\d+)-([A-Z]+)(\d+);').firstMatch(row[i])!;
        expect((cell[2], cell[3]), (columns[i], row.first));
        cells.add(cell[0]!);
      }
    }
  }
  return cells;
}

/// Reads [json] and every range its answers name, and gives every cell met.
({List<String> cells, int first, bool joined, int answers}) walk(Object? json) {
  final cells = <String>[];
  final todo = <String?>[null];
  var first = -1, joined = false, answers = 0;
  while (todo.isNotEmpty) {
    final range = todo.removeLast();
    final lines = linesOf(json, range: range);
    final rest = restOf(lines);
    expect(rest.length, lessThanOrEqualTo(sheetTextRestLines));
    if (first < 0) first = rest.length;
    joined |= lines.any((line) => line.startsWith('Not shown') && line.endsWith(' sheets)'));
    expect(rest, isNot(contains(range)), reason: 'each answer gets further');
    cells.addAll(cellsIn(lines));
    todo.addAll(rest);
    if (++answers > 5000) fail('No end.');
  }
  return (cells: cells, first: first, joined: joined, answers: answers);
}

void main() {
  /// Random cells at [places] places of a sheet [rows] by [columns], each with
  /// its name first, as stored rows.
  (List<Object?>, List<String>) sheet(Random random, int index, int rows, int columns, int places, int longest) {
    final at = <int, Map<int, Object?>>{};
    final names = <String>[];
    for (var i = 0; i < places; i++) {
      final row = random.nextInt(rows), column = random.nextInt(columns);
      final name = 's$index-${columnLetters(column)}${row + 1};';
      final text = '$name${'é' * random.nextInt(longest)}';
      if ((at[row] ??= {}).containsKey(column)) continue;
      names.add(name);
      at[row]![column] = random.nextInt(6) == 0 ? formula('="$text"') : text;
    }
    final stored = <Object?>[];
    var next = 0;
    for (final row in at.keys.toList()..sort()) {
      if (row > next) stored.add(row - next);
      next = row + 1;
      final cells = <Object?>[];
      var column = 0;
      for (final c in at[row]!.keys.toList()..sort()) {
        if (c > column) cells.add({'gap': c - column});
        cells.add(at[row]![c]);
        column = c + 1;
      }
      stored.add(cells);
    }
    return (stored, names);
  }

  final shapes = <String, (int, int, int, int) Function(Random)>{
    'sparse': (random) => (maxRows, maxColumns, 1 + random.nextInt(60), 50),
    'wide': (random) => (1 + random.nextInt(6), 200 + random.nextInt(400), 200 + random.nextInt(300), 50),
    'long': (random) => (3000, 1 + random.nextInt(8), 3000, 20),
    'heavy rows': (random) => (30, 60, 300, 1200),
    'small': (random) => (1 + random.nextInt(9), 1 + random.nextInt(9), random.nextInt(30), 10),
  };

  for (final MapEntry(key: name, value: shape) in shapes.entries) {
    test('$name sheets: the "Not shown" ranges lead to every filled cell once', () {
      for (var seed = 0; seed < 12; seed++) {
        final random = Random(seed);
        final expected = <String>[];
        final sheets = [
          for (var i = 0; i < 1 + random.nextInt(3); i++)
            () {
              final (rows, columns, places, longest) = shape(random);
              final (stored, names) = sheet(random, i, rows, columns, places, longest);
              expected.addAll(names);
              return sheetOf('Sheet $i', stored, header: random.nextBool());
            }(),
        ];
        expect(walk(boxOf(sheets)).cells..sort(), expected..sort(), reason: 'seed $seed');
      }
    });
  }

  test('many sheets: a list cut at 10 lines still leads to every cell once', () {
    var joined = 0;
    const odd = ["it's", 'a\nb', 'a b', 'a\tb', 'x!y', 'R1C1', 'TRUE', '```', 'Größe', '"q"', 'a\u202eb', ' s '];
    for (var seed = 0; seed < 25; seed++) {
      final random = Random(seed);
      final expected = <String>[];
      final sheets = [
        for (var i = 0; i < 5 + random.nextInt(70); i++)
          () {
            final columns = random.nextBool() ? 100 : 5;
            final (stored, names) = sheet(random, i, 1 + random.nextInt(60), columns, random.nextInt(40), 60);
            expected.addAll(names);
            return sheetOf(i < odd.length ? odd[i] : 'S$i', stored, header: random.nextBool());
          }(),
      ]..shuffle(random);
      final walked = walk(boxOf(sheets));
      expect(walked.cells..sort(), expected..sort(), reason: 'seed $seed');
      if (walked.joined) {
        joined++;
        expect(walked.first, lessThanOrEqualTo(sheetTextRestLines));
      }
    }
    expect(joined, greaterThan(5), reason: 'the cap was reached');
  });

  test('a far cell takes few answers', () {
    final json = mainOf([
      [
        's0-A1;',
        {'gap': 16382},
        's0-XFD1;',
      ],
      1048574,
      ['s0-A1048576;'],
    ]);
    expect(restOf(linesOf(json)), ["'Main'!XFD1"]);
    final walked = walk(json);
    expect(walked.cells..sort(), ['s0-A1048576;', 's0-A1;', 's0-XFD1;']);
    expect(walked.answers, 2);
  });
}
