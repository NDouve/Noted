// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A Collection in the app without a pointer: from the starting points to
// records of every type, a filter, a group, an open record, a search and out.
// The insert itself is run as a command: the toolbar is not in the Tab order,
// and no menu has it.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/ui/collection_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

/// The app, worked with keys only.
final class _Keys {
  _Keys(this.t, this.w);

  final WidgetTester t;
  final ShellWorld w;

  Future<void> press(
    LogicalKeyboardKey key, {
    bool ctrl = false,
    bool shift = false,
    bool alt = false,
    String? character,
    int times = 1,
  }) async {
    final held = [
      if (ctrl) LogicalKeyboardKey.controlLeft,
      if (shift) LogicalKeyboardKey.shiftLeft,
      if (alt) LogicalKeyboardKey.altLeft,
    ];
    for (var i = 0; i < times; i++) {
      for (final each in held) {
        await t.sendKeyDownEvent(each);
      }
      await t.sendKeyEvent(key, character: character);
      for (final each in held.reversed) {
        await t.sendKeyUpEvent(each);
      }
      await t.pump();
    }
    await quiet();
  }

  Future<void> quiet() async {
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> enter() => press(LogicalKeyboardKey.enter);

  /// Types [text] over what the focused text field has.
  Future<void> fill(String text) async {
    expect(t.testTextInput.hasAnyClients, isTrue, reason: 'a text field has the keyboard');
    t.testTextInput.enterText(text);
    await quiet();
  }

  /// Types [text] on the active cell, which begins a value.
  Future<void> type(String text) async {
    await press(LogicalKeyboardKey.keyA, character: text[0]);
    await fill(text);
  }

  /// Presses Tab until the keyboard is in [target].
  Future<void> tabTo(Finder target, {bool back = false}) async {
    for (var i = 0; i < 40; i++) {
      if (target.evaluate().isNotEmpty) {
        final focus = FocusManager.instance.primaryFocus!;
        if (t.getRect(target).inflate(1).contains(focus.rect.center) && focus.rect.height < 80) return;
      }
      await press(LogicalKeyboardKey.tab, shift: back);
    }
    fail('Tab does not reach $target.');
  }

  /// Chooses [label] in the list or menu that is open.
  Future<void> choose(String label) async {
    for (var i = 0; i < 60; i++) {
      final focus = FocusManager.instance.primaryFocus?.context;
      if (focus != null &&
          find
              .descendant(of: find.byElementPredicate((e) => e == focus), matching: find.text(label))
              .evaluate()
              .length ==
              1 &&
          find.descendant(of: find.byElementPredicate((e) => e == focus), matching: find.byType(Text)).evaluate().length < 3) {
        return enter();
      }
      await press(LogicalKeyboardKey.arrowDown);
    }
    fail('The keys do not reach "$label".');
  }

  /// Chooses [label] in the canvas's context menu, opened with its key.
  Future<void> chooseInContextMenu(String label) async {
    await press(LogicalKeyboardKey.contextMenu);
    final at = find.descendant(of: find.byKey(const ValueKey('context-focus')), matching: find.text(label));
    for (var i = 0; at.evaluate().isEmpty; i++) {
      if (i == 60) fail('The menu has no "$label" that is on.');
      await press(LogicalKeyboardKey.arrowDown);
    }
    await enter();
  }
}

Finder _key(String id) => find.byKey(ValueKey('collection-$id'));

void main() {
  const codec = CollectionCodec();

  testWidgets('a collection is made, filled, filtered, grouped, searched and left with keys only', (t) async {
    final w = await ShellWorld.open(t, size: const Size(1500, 950));
    final k = _Keys(t, w);
    final commands = w.canvas(t).commands;
    CollectionData saved() =>
        codec.decode(w.nb.current!.page.nodes.whereType<BoxRecord>().single.data!.decode(), 1);
    CollectionBoxViewState state() => t.state(find.byType(CollectionBoxView));
    String cell(int record, String field) {
      final data = saved();
      return cellOf(data.fields.singleWhere((each) => each.name == field), data.records[record]).text;
    }

    commands[CollectionCommandIds.insert]!.run();
    await k.quiet();
    await k.tabTo(_key('start-empty'));
    await k.enter();
    final types = {for (final field in saved().fields) field.type};
    expect(types, contains(CollectionFieldType.text));

    // A field of every other type.
    for (final type in CollectionFieldType.values.where((type) => !types.contains(type))) {
      await k.chooseInContextMenu('Add field');
      await k.tabTo(find.byKey(const ValueKey('collection-name-field')));
      await k.fill('The ${type.name}');
      await k.tabTo(_key('type-field'));
      await k.enter();
      await k.choose(type.label);
      await k.tabTo(_key('name-done'));
      await k.enter();
      expect(saved().fields.last.type, type);
    }

    // Two records with a value of each type, by Tab from cell to cell.
    await k.press(LogicalKeyboardKey.keyN, ctrl: true, shift: true);
    expect(saved().records, hasLength(1));
    await k.press(LogicalKeyboardKey.home);
    for (final field in saved().fields) {
      switch (field.type!) {
        case CollectionFieldType.text:
          await k.type('Jigsaw');
        case CollectionFieldType.longText:
          await k.type('A long text');
        case CollectionFieldType.number:
          await k.type('650');
        case CollectionFieldType.date:
          await k.type('2026-12-24');
        case CollectionFieldType.checkbox:
          await k.press(LogicalKeyboardKey.space, character: ' ');
        case CollectionFieldType.choice:
          await k.type('Saw');
          await k.enter();
        case CollectionFieldType.choices:
          await k.type('Wood');
          await k.enter();
          // The list stays open for more.
          await k.fill('Metal');
          await k.enter();
          await k.press(LogicalKeyboardKey.escape);
        case CollectionFieldType.url:
          await k.type('example.com/a');
        case CollectionFieldType.page:
          await k.press(LogicalKeyboardKey.f2);
          // The pages are read from the notebook.
          await w.settle(t);
          await k.fill('Beta');
          await k.tabTo(find.byKey(ValueKey('link-picker-item-${w.second}')));
          await k.enter();
      }
      await k.press(LogicalKeyboardKey.tab);
      expect(cell(0, field.name), isNotEmpty, reason: field.name);
    }
    expect([for (final field in saved().fields) cell(0, field.name)], containsAll(<String>[
      'Jigsaw',
      'A long text',
      '650',
      'Yes',
      'Saw',
      'Wood; Metal',
      'example.com/a',
      'Beta',
    ]));

    // More records.
    for (final (name, kind) in [('Drill', 'Drill'), ('Hand saw', 'Saw')]) {
      await k.press(LogicalKeyboardKey.keyN, ctrl: true, shift: true);
      await k.press(LogicalKeyboardKey.home);
      await k.type(name);
      while (state().editor.activeField!.type != CollectionFieldType.choice) {
        await k.press(LogicalKeyboardKey.tab);
      }
      await k.type(kind);
      await k.enter();
    }
    final kind = saved().fields.singleWhere((field) => field.type == CollectionFieldType.choice).name;
    expect([for (var i = 0; i < 3; i++) (cell(i, saved().fields.first.name), cell(i, kind))], [
      ('Jigsaw', 'Saw'),
      ('Drill', 'Drill'),
      ('Hand saw', 'Saw'),
    ]);

    // A filter by the choice, which is the active field.
    List<String> shown() => [
      for (final id in state().editor.records)
        cellOf(saved().fields.first, saved().records.singleWhere((record) => record.id == id)).text,
    ];
    await k.chooseInContextMenu('Filter');
    await k.tabTo(_key('add-rule'));
    await k.enter();
    final saw = saved().fields.singleWhere((field) => field.name == kind).choices.first.id;
    await k.tabTo(_key('rule-choice-0-$saw'));
    await k.press(LogicalKeyboardKey.space);
    await k.tabTo(_key('apply'));
    await k.enter();
    expect(shown(), ['Jigsaw', 'Hand saw']);

    // Cards in groups, from the menu of the views.
    await k.press(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
    await k.tabTo(_key('add-view'), back: true);
    await k.enter();
    await k.choose('Cards');
    expect(state().editor.isCards, isTrue);
    await k.chooseInContextMenu('Group cards');
    await k.tabTo(_key('group-by-${saved().fields.singleWhere((field) => field.name == kind).id}'));
    await k.enter();
    expect([for (final group in state().editor.groups!) group.records.length], [2, 1]);

    // A record, opened from its card and changed.
    await k.press(LogicalKeyboardKey.home);
    await k.enter();
    expect(state().editor.isRecordOpen, isTrue);
    expect(state().editor.activeField!.id, saved().fields.first.id);
    await k.type('Fret saw');
    await k.enter();
    expect(cell(0, saved().fields.first.name), 'Fret saw');
    await k.press(LogicalKeyboardKey.escape);
    expect(state().editor.isCards, isTrue);

    // A search, back to where it began, and out of the box.
    await k.press(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
    await k.fill('hand');
    expect(shown(), ['Hand saw']);
    await k.press(LogicalKeyboardKey.escape);
    expect(shown(), hasLength(3));
    expect(state().editor.activeRecord, saved().records.first.id);
    await k.press(LogicalKeyboardKey.escape);
    expect(w.canvas(t).commands[CollectionTool.addRecord.id]!.enabled, isFalse, reason: 'the box was left');
    // Each edit queued a save, which goes on in real time.
    for (var i = 0; i < 5000 && w.nb.inFlightForTest != null; i++) {
      await t.pump(const Duration(milliseconds: 10));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
    }
    await w.run(t, w.nb.flush);
    final file = await t.runAsync(() => File('${w.dir.path}/pages/${w.first}.canvas').readAsString());
    final box = readPage(file!).nodes.whereType<BoxRecord>().single;
    expect(codec.decode(box.data!.decode(), 1).records, hasLength(3), reason: 'it is saved');
    await w.close(t);
  });

  testWidgets('no other command of the app has the key of the search', (t) async {
    final w = await ShellWorld.open(t);
    final all = w.canvas(t).commands.commands;
    expect(all.map((command) => command.id), containsAll(['app.search', 'canvas.find']));
    final key = shortcutLabel(w.canvas(t).commands[CollectionTool.search.id]!.shortcut!);
    expect([
      for (final command in all)
        for (final each in [?command.shortcut, ...command.alternateShortcuts])
          if (shortcutLabel(each) == key) command.id,
    ], [CollectionTool.search.id]);
    await w.close(t);
  });
}
