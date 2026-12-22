// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'model_test_support.dart';

/// A sheet as a plain map of cells, and every command done the simple way.
final class NaiveSheet {
  NaiveSheet(this.id, this.name, this.header, this.widths, this.cells);

  factory NaiveSheet.of(Worksheet sheet) {
    final cells = <(int, int), SheetCell>{};
    sheet.visitStored((row, column, cell) => cells[(row, column)] = cell);
    return NaiveSheet(sheet.id, sheet.name, sheet.header, {...sheet.widths}, cells);
  }

  final String id;
  String name;
  bool header;
  Map<int, double> widths;
  Map<(int, int), SheetCell> cells;

  NaiveSheet copy() => NaiveSheet(id, name, header, {...widths}, {...cells});

  void put(int row, int column, SheetCell? cell) =>
      cell == null ? cells.remove((row, column)) : cells[(row, column)] = cell;

  /// Every cell at the place [to] gives, or gone.
  void move((int, int)? Function(int row, int column) to) {
    final moved = <(int, int), SheetCell>{};
    cells.forEach((place, cell) {
      final next = to(place.$1, place.$2);
      if (next != null) moved[next] = cell;
    });
    cells = moved;
  }
}

typedef Naive = List<NaiveSheet>;

Naive naiveOf(SheetData data) => [for (final sheet in data.sheets) NaiveSheet.of(sheet)];

void rewriteAll(Naive naive, ReferenceEdit edit) {
  for (final sheet in naive) {
    sheet.cells.updateAll(
      (_, cell) => switch (cell.content) {
        FormulaContent(:final source) => cell.withRewritten(rewriteFormula(source, edit, home: sheet.name)),
        _ => cell,
      },
    );
  }
}

SheetCell? naiveCopy(SheetCell? source, SheetCell? target, int down, int across) {
  var content = source?.content;
  if (content is FormulaContent) content = FormulaContent(offsetFormula(content.source, down, across));
  return SheetCell.of(
    content: content,
    style: source?.style,
    unknownStyle: source?.unknownStyle,
    cached: content == source?.content ? source?.cached : null,
    extra: {...?source?.extra, ...?target?.extra},
  );
}

void expectSame(SheetData data, Naive naive, String reason) {
  expect(data.sheets.map((sheet) => sheet.id), naive.map((sheet) => sheet.id), reason: reason);
  for (final (i, sheet) in naive.indexed) {
    final now = NaiveSheet.of(data.sheets[i]);
    expect(now.name, sheet.name, reason: reason);
    expect(now.header, sheet.header, reason: reason);
    expect(now.widths, sheet.widths, reason: reason);
    expect(now.cells, sheet.cells, reason: reason);
  }
}

/// A random command: what it came to, and [naive] with the same done to it.
/// Null when the command has nothing to do.
(String, SheetOutcome)? step(RandomCells random, SheetData data, Naive naive) {
  final commands = SheetCommands(data);
  final sheet = random.random.nextInt(data.sheets.length);
  final mine = naive[sheet];
  int row() => random.pick(edgeRows);
  int column() => random.random.nextInt(6);
  CellRange range() {
    final top = row(), left = column();
    return CellRange(sheet, top, left, top + random.random.nextInt(5), left + random.random.nextInt(4));
  }

  void eachIn(CellRange range, void Function(int row, int column) visit) {
    for (var r = range.top; r <= range.bottom; r++) {
      for (var c = range.left; c <= range.right; c++) {
        visit(r, c);
      }
    }
  }

  switch (random.random.nextInt(15)) {
    case 0:
      final r = row(), c = column();
      final text = random.pick(['x', '12', '12%', '=A1+1', '', "'5", '2024-01-31']);
      final old = mine.cells[(r, c)];
      if (text != editTextOf(old)) {
        final read = switch (text) {
          'x' => const TextValue('x'),
          '12' => const NumberValue(12),
          '12%' => const NumberValue(0.12),
          '=A1+1' => const FormulaContent('=A1+1'),
          "'5" => const TextValue('5'),
          '2024-01-31' => DateValue.of(2024, 1, 31),
          _ => null,
        };
        var style = old?.style;
        if (text == '12%' && !(style?.json.containsKey('n') ?? false)) {
          style = SheetStyle.fromJson({
            ...?style?.json,
            'n': {'k': 'percent', 'p': 0},
          });
        }
        mine.put(
          r,
          c,
          SheetCell.of(content: read, style: style, unknownStyle: old?.unknownStyle, extra: old?.extra ?? const {}),
        );
      }
      return ('type "$text"', commands.commitText(CellAddress(sheet, r, c), text));
    case 1:
      final cells = range();
      eachIn(cells, (r, c) {
        final old = mine.cells[(r, c)];
        mine.put(r, c, SheetCell.of(style: old?.style, unknownStyle: old?.unknownStyle));
      });
      return ('clear', commands.clear(cells));
    case 2:
      final cells = range(), bold = random.random.nextBool();
      eachIn(cells, (r, c) {
        final old = mine.cells[(r, c)];
        if ((old?.style?.bold ?? false) == bold) return;
        final json = {...?old?.style?.json}..remove('b');
        final style = SheetStyle.fromJson({if (bold) 'b': true, ...json});
        mine.put(r, c, old == null ? SheetCell.of(style: style) : old.withStyle(style));
      });
      return ('bold', commands.setBold(cells, bold: bold));
    case 3:
      final cells = range();
      eachIn(cells, (r, c) {
        final old = mine.cells[(r, c)];
        final json = {...?old?.style?.json};
        final unknown = json['n'] is Map ? {...json['n']! as Map<String, Object?>} : <String, Object?>{};
        unknown.removeWhere((key, _) => 'kpgcx'.contains(key));
        json['n'] = {'k': 'number', 'p': 2, 'g': true, ...unknown};
        final style = SheetStyle.fromJson(json);
        mine.put(r, c, old == null ? SheetCell.of(style: style) : old.withStyle(style));
      });
      return (
        'format',
        commands.setFormat(cells, const SheetNumberFormat(SheetFormatKind.number, decimals: 2, grouping: true)),
      );
    case 4:
      final at = row(), count = 1 + random.random.nextInt(300);
      mine.move((r, c) => (r >= at ? r + count : r, c));
      rewriteAll(naive, RowsInserted(mine.name, at, count));
      return ('insert $count rows at $at', commands.insertRows(sheet, at, count));
    case 5:
      final at = row(), count = 1 + random.random.nextInt(random.pick([3, 300]));
      mine.move((r, c) => r < at ? (r, c) : (r < at + count ? null : (r - count, c)));
      rewriteAll(naive, RowsDeleted(mine.name, at, count));
      return ('delete $count rows at $at', commands.deleteRows(sheet, at, count));
    case 6:
      final at = column(), count = 1 + random.random.nextInt(3);
      mine.move((r, c) => (r, c >= at ? c + count : c));
      mine.widths = mine.widths.map((c, width) => MapEntry(c >= at ? c + count : c, width));
      rewriteAll(naive, ColumnsInserted(mine.name, at, count));
      return ('insert $count columns at $at', commands.insertColumns(sheet, at, count));
    case 7:
      final at = column(), count = 1 + random.random.nextInt(3);
      mine.move((r, c) => c < at ? (r, c) : (c < at + count ? null : (r, c - count)));
      mine.widths.removeWhere((c, _) => c >= at && c < at + count);
      mine.widths = mine.widths.map((c, width) => MapEntry(c >= at ? c - count : c, width));
      rewriteAll(naive, ColumnsDeleted(mine.name, at, count));
      return ('delete $count columns at $at', commands.deleteColumns(sheet, at, count));
    case 8:
      final name = "New '${random.random.nextInt(1000)}";
      if (naive.any((sheet) => sheet.name == name)) return null;
      final old = mine.name;
      mine.name = name;
      for (final sheet in naive) {
        sheet.cells.updateAll(
          (_, cell) => switch (cell.content) {
            FormulaContent(:final source) => cell.withRewritten(
              rewriteFormula(source, SheetRenamed(old, name), home: sheet == mine ? old : sheet.name),
            ),
            _ => cell,
          },
        );
      }
      return ('rename', commands.renameSheet(sheet, name));
    case 9:
      if (naive.length == 1) return null;
      naive.removeAt(sheet);
      rewriteAll(naive, SheetDeleted(mine.name));
      return ('delete sheet', commands.deleteSheet(sheet));
    case 10:
      final to = random.random.nextInt(naive.length);
      naive.insert(to, naive.removeAt(sheet));
      return ('move sheet', commands.moveSheet(sheet, to));
    case 11:
      final c = column(), width = random.random.nextBool() ? null : 50.0 + random.random.nextInt(9);
      width == null ? mine.widths.remove(c) : mine.widths[c] = width;
      mine.header = !mine.header;
      final first = commands.setWidths(sheet, {c: width});
      final next = SheetCommands(first is SheetChanged ? first.data : data);
      final second = changed(next.setHeader(sheet, header: mine.header));
      // One of the two is enough to undo here; the other is taken back first.
      if (first is! SheetChanged) return ('header', second);
      final (back, _) = second.undo.applyTo(second.data);
      expect(back, first.data);
      mine.header = !mine.header;
      return ('width', first);
    case 12:
      final cells = range(), down = random.random.nextBool();
      final before = {...mine.cells};
      eachIn(cells, (r, c) {
        if (down ? r == cells.top : c == cells.left) return;
        final source = before[down ? (cells.top, c) : (r, cells.left)];
        mine.put(r, c, naiveCopy(source, before[(r, c)], down ? r - cells.top : 0, down ? 0 : c - cells.left));
      });
      return ('fill', down ? commands.fillDown(cells) : commands.fillRight(cells));
    case 13:
      final from = range();
      final other = random.random.nextInt(data.sheets.length);
      final r = row(), c = column();
      final clip = copyCells(ShownValues(data), from)!;
      final source = {...mine.cells};
      final before = {...naive[other].cells};
      eachIn(from, (sr, sc) {
        final tr = r + sr - from.top, tc = c + sc - from.left;
        naive[other].put(tr, tc, naiveCopy(source[(sr, sc)], before[(tr, tc)], r - from.top, c - from.left));
      });
      return ('paste', commands.pasteClip(clip, CellAddress(other, r, c)));
    default:
      final cells = range(), by = cells.left, descending = random.random.nextBool();
      final shown = shownOf(data);
      final rows = [for (var r = cells.top; r <= cells.bottom; r++) r];
      // An insertion sort, which keeps the order of equal rows.
      final sorted = <int>[];
      for (final r in rows) {
        var i = sorted.length;
        while (i > 0 && comesBefore(shown.valueAt(sheet, r, by), shown.valueAt(sheet, sorted[i - 1], by), descending)) {
          i--;
        }
        sorted.insert(i, r);
      }
      final before = {...mine.cells};
      for (final (i, from) in sorted.indexed) {
        final to = cells.top + i;
        for (var c = cells.left; c <= cells.right; c++) {
          mine.put(to, c, naiveCopy(before[(from, c)], null, to - from, 0));
        }
      }
      return ('sort', commands.sort(cells, by, shown, descending: descending));
  }
}

bool comesBefore(CellValue? a, CellValue? b, bool descending) {
  if (a == null || b == null) return a != null && b == null;
  List<Object> key(CellValue value) => switch (value) {
    NumberValue(:final value) => [0, value],
    DateValue(:final serial) => [0, serial],
    TextValue(:final value) => [1, value.toLowerCase()],
    BooleanValue(:final value) => [2, value ? 1 : 0],
    _ => [3, 0],
  };
  final x = key(a), y = key(b);
  var order = (x[0] as int).compareTo(y[0] as int);
  if (order == 0) order = Comparable.compare(x[1] as Comparable<Object>, y[1] as Comparable<Object>);
  return descending ? order > 0 : order < 0;
}

void runSeeds(int first, int last) {
  for (var seed = first; seed < last; seed++) {
    final random = RandomCells(Random(seed));
    var data = random.data();
    var naive = naiveOf(data);
    final states = [data];
    final undos = <SheetEdit>[];
    final log = <String>[];
    for (var i = 0; i < 12; i++) {
      final next = [for (final sheet in naive) sheet.copy()];
      final done = step(random, data, next);
      if (done == null) continue;
      final (name, outcome) = done;
      log.add(name);
      final reason = 'seed $seed: ${log.join(', ')}';
      naive = next;
      if (outcome is SheetChanged) {
        data = outcome.data;
        states.add(data);
        undos.add(outcome.undo);
      } else {
        expect(outcome, isA<SheetUnchanged>(), reason: reason);
      }
      expectSame(data, naive, reason);
      expect(data.estimatedBytes, greaterThanOrEqualTo(encoded(data).length), reason: reason);
    }
    // All the way back and forth again, twice.
    final reason = 'seed $seed: ${log.join(', ')}';
    var steps = undos;
    var expected = states;
    for (var pass = 0; pass < 4; pass++) {
      final inverses = <SheetEdit>[];
      for (var i = steps.length - 1; i >= 0; i--) {
        final (back, inverse) = steps[i].apply(data);
        data = back! as SheetData;
        expect(data, expected[i], reason: 'pass $pass, step $i of $reason');
        inverses.add(inverse as SheetEdit);
      }
      steps = inverses;
      expected = expected.reversed.toList();
    }
    expect(data, states.last);
  }
}

void main() {
  for (var part = 0; part < 4; part++) {
    test('random commands match a plain grid, undone and redone (part ${part + 1})', () {
      runSeeds(part * 150, part * 150 + 150);
    });
  }
}
