// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'model_test_support.dart';

void main() {
  final data = boxOf([
    sheetJson([
      ['a', 1],
      ['b', 2],
      ['c', 3],
      2,
      ['twice'],
      ['twice'],
    ]),
    sheetJson([], name: 'Other'),
  ]);
  final draft = SheetDraft.begin(data, at(data, 'B2'));

  /// The draft committed over [now], and where it went.
  SheetChanged commit(SheetData now, {SheetDraft? from, String text = 'typed'}) =>
      changed((from ?? draft).commitDraft(SheetCommands(now), text));

  void expectRecovered(SheetData now, SheetChanged commit, {String name = 'Recovered text'}) {
    final sheet = commit.data.sheets.last;
    expect(sheet.name, name);
    expect(sheet.cellAt(0, 0)!.content, const TextValue('typed'));
    expect(commit.at, CellAddress(now.sheets.length, 0, 0));
    expect(commit.data.sheets.take(now.sheets.length), now.sheets);
    expect(commit.undo.applyTo(commit.data).$1, now);
  }

  test('nothing changed: the draft goes to its cell', () {
    expect(draft.startText, '2');
    expect(contentAt(commit(data).data, 'B2'), 'TextValue(typed)');
  });

  test('another row changed: it stays on its cell', () {
    final now = changed(SheetCommands(data).commitText(at(data, 'A1'), 'new')).data;
    expect(contentAt(commit(now).data, 'B2'), 'TextValue(typed)');
  });

  test('its row moved: it follows', () {
    final now = changed(SheetCommands(data).insertRows(0, 0, 3)).data;
    final done = commit(now);
    expect(done.at, at(now, 'B5'));
    expect(contentAt(done.data, 'B5'), 'TextValue(typed)');
    expect(contentAt(done.data, 'B2'), isNull);
  });

  test('its sheet moved: it follows', () {
    final now = changed(SheetCommands(data).moveSheet(0, 1)).data;
    expect(commit(now).at, const CellAddress(1, 1, 1));
  });

  test('its cell or another of its row changed: recovered', () {
    for (final cell in ['B2', 'A2', 'C2']) {
      final now = changed(SheetCommands(data).commitText(at(data, cell), 'outside')).data;
      expectRecovered(now, commit(now));
    }
  });

  test('its row is gone: recovered', () {
    final now = changed(SheetCommands(data).deleteRows(0, 1, 1)).data;
    expectRecovered(now, commit(now));
  });

  test('its row is there twice, elsewhere: recovered', () {
    final twice = SheetDraft.begin(data, at(data, 'A6'));
    final now = changed(SheetCommands(data).insertRows(0, 0, 3)).data;
    expect(now.sheets[0].cellAt(8, 0)!.content, const TextValue('twice'));
    expectRecovered(now, commit(now, from: twice));
  });

  test('its row was there twice and changed: the other one is not it, so it is recovered', () {
    for (final (cell, other) in [('A6', 'A7'), ('A7', 'A6')]) {
      final twice = SheetDraft.begin(data, at(data, cell));
      final now = changed(SheetCommands(data).commitText(at(data, cell), 'outside')).data;
      expect(twice.locate(now), isNull);
      expectRecovered(now, commit(now, from: twice));
      expect(contentAt(now, other), 'TextValue(twice)');
    }
  });

  test('its row was there twice and the other one changed: it stays', () {
    final twice = SheetDraft.begin(data, at(data, 'A6'));
    final now = changed(SheetCommands(data).commitText(at(data, 'A7'), 'outside')).data;
    expect(commit(now, from: twice).at, at(data, 'A6'));
  });

  test('its row is there twice, once at its place: it stays', () {
    final twice = SheetDraft.begin(data, at(data, 'A6'));
    expect(commit(data, from: twice).at, at(data, 'A6'));
  });

  test('its sheet is gone: recovered', () {
    final now = changed(SheetCommands(data).deleteSheet(0)).data;
    expectRecovered(now, commit(now));
  });

  test('a draft in a blank row stays while the row is blank, else it is recovered', () {
    final blank = SheetDraft.begin(data, at(data, 'A5'));
    expect(commit(data, from: blank).at, at(data, 'A5'));
    final now = changed(SheetCommands(data).insertRows(0, 0, 3)).data;
    expect(now.sheets[0].rowAt(4), isNotNull);
    expectRecovered(now, commit(now, from: blank));
  });

  test('more recovered drafts get more sheets', () {
    var now = changed(SheetCommands(data).deleteSheet(0)).data;
    for (final name in ['Recovered text', 'Recovered text 2', 'Recovered text 3']) {
      final done = commit(now);
      expectRecovered(now, done, name: name);
      now = done.data;
    }
  });

  test('a recovered formula is kept as the text it was', () {
    final now = changed(SheetCommands(data).deleteSheet(0)).data;
    for (final text in ['=A1*2', "'x", '12%']) {
      expect(commit(now, text: text).data.sheets.last.cellAt(0, 0)!.content, TextValue(text));
    }
  });

  test('a recovery is never refused', () {
    const limits = SheetLimits(sheets: 1, cells: 1, encodedBytes: 10, textLength: 3);
    final now = changed(SheetCommands(data).deleteSheet(0)).data;
    final done = changed(draft.commitDraft(SheetCommands(now, limits: limits), 'typed'));
    expectRecovered(now, done);
  });

  test('a commit to its cell over a cap is refused, unless the host asks for it', () {
    const limits = SheetLimits(textLength: 3);
    final commands = SheetCommands(data, limits: limits);
    expect(refusalOf(draft.commitDraft(commands, 'typed')), SheetRefusalReason.textTooLong);
    expect(contentAt(changed(draft.commitDraft(commands, 'typed', forced: true)).data, 'B2'), 'TextValue(typed)');
  });

  test('a draft nobody typed in changes nothing, whatever happened outside', () {
    final now = changed(SheetCommands(data).commitText(at(data, 'B2'), 'outside')).data;
    expect(draft.commitDraft(SheetCommands(now), '2'), isA<SheetUnchanged>());
    expect(draft.commitDraft(SheetCommands(now), ''), isA<SheetUnchanged>());
  });
}
