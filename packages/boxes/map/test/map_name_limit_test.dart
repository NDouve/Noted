// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The name fields take what can be saved, and a name that is over it in the
// middle of a composition is shortened, never dropped.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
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
}
