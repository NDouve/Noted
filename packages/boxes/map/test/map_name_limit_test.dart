// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The name fields take what can be saved, and a name that is over it in the
// middle of a composition is shortened, never dropped.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_name.dart';
import 'package:noted_box_map/src/ui/map_panel_pins.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_ui_support.dart';

/// 11 code units that are one character: a family.
const _family = '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}\u200D\u{1F466}';

void main() {
  blockNetwork();

  Future<MapWorld> open(WidgetTester t) async {
    final files = MapFolder();
    final pins = [
      {'id': 'p', 'lon': seaLon, 'lat': seaLat, 'name': 'Buoy'},
    ];
    final w = MapWorld(t, seaMap(files, more: {'pins': pins}), folder: files, panel: true);
    await w.pump();
    await w.enter();
    return w;
  }

  Finder title() => find.widgetWithText(TextField, 'Title');

  String shown(WidgetTester t, Finder field) => t.widget<TextField>(field).controller!.text;

  Future<void> submit(MapWorld w) async {
    await w.t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
  }

  for (final (what, start, field, nameIn)
      in <(String, Future<void> Function(MapWorld), Finder Function(), String Function(MapData))>[
        ('title', (w) => w.tap(find.text('Map')), title, (d) => d.title),
        (
          'layer name',
          (w) => w.tap(find.text('Plots')),
          () => find.descendant(of: find.byKey(const ValueKey('map-layer-plots')), matching: find.byType(TextField)),
          (d) => d['plots']!.name,
        ),
        (
          'pin name',
          (w) async {
            w.map.selectPin('p');
            await w.settle();
          },
          () => find.descendant(of: find.byKey(mapPinNameKey), matching: find.byType(TextField)),
          (d) => d['p']!.name,
        ),
      ]) {
    testWidgets('a $what too long by half an emoji is saved without it', (t) async {
      final w = await open(t);
      await start(w);
      await t.enterText(field(), '${'a' * 199}\u{1F600}');
      await w.settle();
      expect(shown(t, field()), 'a' * 199);
      await submit(w);
      expect(nameIn(w.saved), 'a' * 199);
    });

    testWidgets('a $what left in the middle of a composition is shortened', (t) async {
      final w = await open(t);
      await start(w);
      await t.showKeyboard(field());
      final typed = '${'a' * 195}$_family';
      t.testTextInput.updateEditingValue(
        TextEditingValue(
          text: typed,
          selection: TextSelection.collapsed(offset: typed.length),
          composing: TextRange(start: 195, end: typed.length),
        ),
      );
      await w.settle();
      expect(shown(t, field()), typed, reason: 'a composition isn\'t touched');
      w.map.commitText();
      await w.settle();
      expect(nameIn(w.saved), 'a' * 195);
      expect(w.map.notice, isNull);
    });
  }

  testWidgets('a pasted tab is a space', (t) async {
    final w = await open(t);
    await w.tap(find.text('Map'));
    await t.enterText(title(), 'North\tbay');
    await submit(w);
    expect(w.saved.title, 'North bay');
  });

  testWidgets('the end of a composition shortens what it left', (t) async {
    final w = await open(t);
    await w.tap(find.text('Map'));
    await t.showKeyboard(title());
    final typed = '${'a' * 199}\u{1F600}';
    final end = TextSelection.collapsed(offset: typed.length);
    t.testTextInput
      ..updateEditingValue(
        TextEditingValue(
          text: typed,
          selection: end,
          composing: TextRange(start: 199, end: typed.length),
        ),
      )
      ..updateEditingValue(TextEditingValue(text: typed, selection: end));
    await w.settle();
    expect(shown(t, title()), 'a' * 199);
  });

  testWidgets('what is pasted into a full name is cut, not the name\'s end', (t) async {
    final w = await open(t);
    await w.tap(find.text('Map'));
    await t.enterText(title(), '${'a' * 100}${'b' * 98}');
    final pasted = '${'a' * 100}c\u{1F600}${'b' * 98}';
    t.testTextInput.updateEditingValue(
      TextEditingValue(text: pasted, selection: const TextSelection.collapsed(offset: 103)),
    );
    await w.settle();
    expect(shown(t, title()), '${'a' * 100}c${'b' * 98}');
    expect(t.widget<TextField>(title()).controller!.selection, const TextSelection.collapsed(offset: 101));
  });

  testWidgets('a mark typed after a full name doesn\'t take its last letter', (t) async {
    final w = await open(t);
    await w.tap(find.text('Map'));
    await t.enterText(title(), 'e' * 200);
    await t.enterText(title(), '${'e' * 200}\u0301');
    await w.settle();
    expect(shown(t, title()), 'e' * 200);
  });

  group('an edit of a full name never takes what wasn\'t selected', () {
    // 199 letters and a last one of its own.
    final full = '${'a' * 99}m${'a' * 99}Z';

    /// The title field with [name] in it, and [selection].
    Future<MapWorld> titled(WidgetTester t, String name, TextSelection selection) async {
      final w = await open(t);
      await w.tap(find.text('Map'));
      await t.enterText(title(), name);
      t.testTextInput.updateEditingValue(TextEditingValue(text: name, selection: selection));
      await w.settle();
      return w;
    }

    TextSelection at(int offset) => TextSelection.collapsed(offset: offset);

    /// Puts [text] for what is selected in [from], as typing and pasting do.
    TextEditingValue put(TextEditingValue from, String text, {bool composing = false}) {
      final start = from.selection.start;
      return TextEditingValue(
        text: from.text.replaceRange(start, from.selection.end, text),
        selection: at(start + text.length),
        composing: composing ? TextRange(start: start, end: start + text.length) : TextRange.empty,
      );
    }

    final cases = <(String, String, TextSelection, String, String, int)>[
      ('typed at its start', full, at(0), 'X', full, 0),
      ('the same letter typed at its start', full, at(0), 'a', full, 0),
      ('typed in its middle', full, at(100), 'X', full, 100),
      ('pasted in its middle', full, at(100), 'North bay', full, 100),
      ('typed at its end', full, at(200), 'X', full, 200),
      (
        'pasted over a selection',
        full,
        const TextSelection(baseOffset: 99, extentOffset: 102),
        'North',
        full.replaceRange(99, 102, 'Nor'),
        102,
      ),
      (
        'pasted over all of it',
        full,
        const TextSelection(baseOffset: 0, extentOffset: 200),
        'b' * 300,
        'b' * 200,
        200,
      ),
      ('an emoji at its start with one unit left', full.substring(1), at(0), '\u{1F600}', full.substring(1), 0),
      (
        'a letter and an emoji at its start with two units left',
        full.substring(2),
        at(0),
        'X\u{1F600}',
        'X${full.substring(2)}',
        1,
      ),
      ('a family pasted with ten units left', full.substring(10), at(5), _family, full.substring(10), 5),
      (
        'a tab pasted with three units left',
        full.substring(3),
        at(0),
        'N\tbay',
        'N b${full.substring(3)}',
        3,
      ),
    ];
    for (final (what, name, selection, text, left, caret) in cases) {
      testWidgets(what, (t) async {
        final w = await titled(t, name, selection);
        final field = t.widget<TextField>(title()).controller!;
        t.testTextInput.updateEditingValue(put(field.value, text));
        await w.settle();
        expect((field.text, field.selection), (left, at(caret)));
        await submit(w);
        expect(w.saved.title, left);
      });

      testWidgets('$what, composed', (t) async {
        final w = await titled(t, name, selection);
        final field = t.widget<TextField>(title()).controller!;
        // In two steps, as an input method does.
        final before = field.value;
        t.testTextInput.updateEditingValue(put(before, text.substring(0, 1), composing: true));
        final typed = put(before, text, composing: true);
        t.testTextInput.updateEditingValue(typed);
        await w.settle();
        expect(field.text.length, typed.text.length, reason: 'a composition isn\'t cut');
        t.testTextInput.updateEditingValue(typed.copyWith(composing: TextRange.empty));
        await w.settle();
        expect((field.text, field.selection), (left, at(caret)));
        await submit(w);
        expect(w.saved.title, left);
      });

      testWidgets('$what, left in the middle of its composition', (t) async {
        final w = await titled(t, name, selection);
        final field = t.widget<TextField>(title()).controller!;
        t.testTextInput.updateEditingValue(put(field.value, text, composing: true));
        await w.settle();
        w.map.commitText();
        await w.settle();
        expect(w.saved.title, left);
      });
    }

    final ends = <(String, Future<void> Function(WidgetTester, MapWorld, TextEditingController))>[
      (
        'by the keyboard',
        (t, w, field) async =>
            t.testTextInput.updateEditingValue(field.value.copyWith(composing: TextRange.empty)),
      ),
      ('by the commit', (t, w, field) async => w.map.commitText()),
      ('by leaving the field', (t, w, field) async => FocusManager.instance.primaryFocus!.unfocus()),
    ];
    for (final (how, end) in ends) {
      // A phone's keyboard marks the word at the caret, with no edit.
      for (final outside in [false, true]) {
        testWidgets('a marked word${outside ? ' of a text set from outside' : ''}, ended $how', (t) async {
          final name = '${'a' * 199}Z', set = '${'b' * 199}Y';
          final w = await titled(t, 'a' * 199, at(199));
          final field = t.widget<TextField>(title()).controller!;
          t.testTextInput.updateEditingValue(put(field.value, 'Z'));
          if (outside) field.value = TextEditingValue(text: set, selection: at(0));
          final left = outside ? set : name;
          t.testTextInput.updateEditingValue(TextEditingValue(text: left, selection: at(0)));
          t.testTextInput.updateEditingValue(
            TextEditingValue(text: left, selection: at(0), composing: const TextRange(start: 0, end: 200)),
          );
          t.testTextInput.updateEditingValue(
            TextEditingValue(text: 'X$left', selection: at(1), composing: const TextRange(start: 0, end: 201)),
          );
          await w.settle();
          await end(t, w, field);
          await w.settle();
          w.map.commitText();
          await w.settle();
          expect(w.saved.title, left);
        });
      }

      testWidgets('two words composed one after the other, ended $how', (t) async {
        final w = await titled(t, full, at(0));
        final field = t.widget<TextField>(title()).controller!;
        t.testTextInput.updateEditingValue(put(field.value, 'X', composing: true));
        final moved = field.value.copyWith(selection: at(150), composing: const TextRange(start: 140, end: 150));
        t.testTextInput.updateEditingValue(moved);
        t.testTextInput.updateEditingValue(put(moved, 'Y', composing: true));
        await w.settle();
        await end(t, w, field);
        await w.settle();
        w.map.commitText();
        await w.settle();
        expect(w.saved.title, full);
      });
    }

    test('a correction away from the caret never leaves half a character', () {
      String corrected(String emoji, String by) {
        final tail = 'a' * 198;
        final from = TextEditingValue(text: '$emoji$tail', selection: at(200));
        final to = TextEditingValue(text: '$by$tail', selection: at(198 + by.length));
        final text = MapNameFormatter().formatEditUpdate(from, to).text;
        expect(text, endsWith(tail));
        return text.substring(0, text.length - tail.length);
      }

      // The same first half.
      expect(corrected('\u{1F600}', '\u{1F603}'), '\u{1F603}');
      expect(corrected('\u{1F600}', '\u{1F603}X'), '\u{1F603}');
      expect(corrected('\u{1F600}', '\u{1F603}\u{1F604}'), '\u{1F603}');
      // The same second half.
      expect(corrected('\u{1F600}', 'X\u{1FA00}'), 'X');
    });

    testWidgets('a letter deleted from it', (t) async {
      final w = await titled(t, full, at(100));
      t.testTextInput.updateEditingValue(
        TextEditingValue(text: full.replaceRange(99, 100, ''), selection: at(99)),
      );
      await submit(w);
      expect(w.saved.title, 'a' * 198 + 'Z');
    });

    test('a name that is longer already isn\'t cut by an edit that doesn\'t add', () {
      final long = '$full${'c' * 50}';
      final from = TextEditingValue(text: long, selection: at(100));
      final deleted = TextEditingValue(text: long.replaceRange(99, 100, ''), selection: at(99));
      expect(MapNameFormatter().formatEditUpdate(from, deleted), deleted);
      expect(MapNameFormatter().formatEditUpdate(from, put(from, 'X')), from);
    });

    testWidgets('a name saved longer stays whole when its field is only visited', (t) async {
      final files = MapFolder(), long = '$full${'c' * 50}';
      final w = MapWorld(t, seaMap(files, more: {'title': long}), folder: files, panel: true);
      await w.pump();
      await w.enter();
      await w.tap(find.text('Map'));
      await t.showKeyboard(title());
      await submit(w);
      expect(w.saved.title, long);
    });
  });
}
