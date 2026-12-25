// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Keyboard, semantics, target sizes and large text.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/noted_box_map.dart';

import 'imagery_support.dart' show FakePermission, blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  Future<MapWorld> open(
    WidgetTester t, {
    Size window = const Size(1100, 800),
    bool touch = false,
    double textScale = 1,
    Size size = newMapBoxSize,
    bool focus = true,
  }) async {
    final folder = MapFolder();
    final w = MapWorld(
      t,
      seaMap(folder),
      folder: folder,
      panel: true,
      size: size,
      permission: FakePermission(const []),
      pickFiles: noPick,
    );
    await w.pump(window: window, touch: touch, textScale: textScale);
    if (focus) await w.enter();
    return w;
  }

  testWidgets('the map says what it shows and what is selected', (t) async {
    final handle = t.ensureSemantics();
    final w = await open(t);
    expect(
      find.bySemanticsLabel(RegExp(r'^Map: Sea plots\. 2 layers: Plots, 3 features; Track, 3 features$')),
      findsOneWidget,
    );
    await w.click(w.place(seaLon + 0.0065, seaLat + 0.001));
    expect(find.bySemanticsLabel(RegExp('Selected: East plot in Plots')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('every control is named', (t) async {
    final handle = t.ensureSemantics();
    final w = await open(t);
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    final tile = find.byKey(const ValueKey('map-layer-plots'));
    await w.tap(find.descendant(of: tile, matching: find.text('Plots')));
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    await w.tap(find.text('Features'));
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    await w.tap(find.text('Map'));
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('on touch every target is at least 44 px', (t) async {
    final handle = t.ensureSemantics();
    final w = await open(t, touch: true);
    const guide = MinimumTapTargetGuideline(size: Size(44, 44), link: 'the design system\'s touch target');
    await expectLater(t, meetsGuideline(guide));
    final tile = find.byKey(const ValueKey('map-layer-plots'));
    await w.tap(find.descendant(of: tile, matching: find.text('Plots')));
    await expectLater(t, meetsGuideline(guide));
    await w.tap(find.text('Features'));
    await expectLater(t, meetsGuideline(guide));
    await w.tap(find.text('Map'));
    await expectLater(t, meetsGuideline(guide));
    w.map.setTool(MapTool.area);
    await w.settle();
    await expectLater(t, meetsGuideline(guide));
    handle.dispose();
  });

  testWidgets('Tab reaches the drawing and the panel, and the drawing shows its focus', (t) async {
    final w = await open(t);
    await w.key(LogicalKeyboardKey.arrowLeft);
    expect(w.state.surfaceFocus.hasPrimaryFocus, isTrue);
    final ring = find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          // A layer's swatch has an edge as wide, and a fill.
          (widget.decoration as BoxDecoration).color == null &&
          ((widget.decoration as BoxDecoration).border?.top.width ?? 0) == 2,
    );
    expect(ring, findsOneWidget);
    final reached = <String>{};
    for (var i = 0; i < 40; i++) {
      await w.key(LogicalKeyboardKey.tab);
      final context = FocusManager.instance.primaryFocus?.context;
      context?.visitAncestorElements((element) {
        final widget = element.widget;
        if (widget is IconButton) reached.add(widget.tooltip ?? '');
        if (widget is TextButton) {
          final text = find.descendant(of: find.byWidget(widget), matching: find.byType(Text));
          reached.add(t.widget<Text>(text.first).data ?? '');
        }
        return widget is! MapBoxView;
      });
      if (w.state.surfaceFocus.hasPrimaryFocus) reached.add('drawing');
    }
    expect(
      reached,
      containsAll([
        'drawing',
        'Fit all',
        'Layers and features',
        'Layers',
        'Features',
        'Map',
        'Close the panel',
        'Add layer',
        'Hide Plots',
        'Zoom to Plots',
      ]),
    );
    expect(w.c.focusViewId, w.id);
  });

  testWidgets('Escape in the panel goes back to the drawing', (t) async {
    final w = await open(t);
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.tab);
    expect(w.state.surfaceFocus.hasPrimaryFocus, isFalse);
    for (var i = 0; i < 6 && !w.state.surfaceFocus.hasPrimaryFocus; i++) {
      await w.key(LogicalKeyboardKey.escape);
    }
    expect(w.state.surfaceFocus.hasPrimaryFocus, isTrue);
    expect(w.c.focusViewId, w.id);
  });

  for (final touch in [false, true]) {
    testWidgets('at phone width with text twice as large nothing overflows${touch ? ', on touch' : ''}', (t) async {
      // The canvas's own bar over Focus view is too wide at this size; it is
      // not the box's.
      final errors = <String>[], old = FlutterError.onError;
      FlutterError.onError = (details) {
        final said = details.toString();
        if (!said.contains('noted_canvas/lib/src/page_canvas.dart')) errors.add(said);
      };
      final w = await open(t, window: const Size(390, 780), textScale: 2, touch: touch);
      final tile = find.byKey(const ValueKey('map-layer-plots'));
      await w.tap(find.descendant(of: tile, matching: find.text('Plots')));
      for (final tab in ['Features', 'Map', 'Layers']) {
        await w.tap(find.text(tab));
      }
      await w.tap(find.text('Features'));
      w.map.selectFeature('plots', 0);
      await w.settle();
      w.map.setTool(MapTool.area);
      await w.settle();
      await w.click(w.middle);
      w.map.say('A long line about something that wasn\'t done, to see that it wraps.', isProblem: true);
      await w.settle();
      FlutterError.onError = old;
      expect(errors, isEmpty);
    });
  }

  testWidgets('a small box on the page overflows nothing', (t) async {
    await open(t, focus: false, size: const Size(140, 90), textScale: 2);
    expect(t.takeException(), isNull);
    // The map gets the room a status line would take.
    expect(find.byKey(mapStatusKey), findsNothing);
  });
}
