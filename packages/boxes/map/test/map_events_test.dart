// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What can happen to an open map (design section 11), a test a row. A missing
// file is in map_view_test.dart, the conflict of two edits in
// map_codec_test.dart, and an import's rows with the import.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_core/noted_core.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  Future<MapWorld> open(WidgetTester t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    return w;
  }

  /// Types a new name for the plots and leaves the field open.
  Future<void> type(WidgetTester t, MapWorld w, [String name = 'Skerries']) async {
    final tile = find.byKey(const ValueKey('map-layer-plots'));
    await w.tap(find.descendant(of: tile, matching: find.text('Plots')));
    await t.enterText(find.descendant(of: tile, matching: find.byType(TextField)), name);
    await t.pump();
    expect(w.c.hasOpenEditorCommits, isTrue);
  }

  String plotsName(MapWorld w) => w.saved['plots']!.name;

  testWidgets('leaving Focus view writes the open name as one step', (t) async {
    final w = await open(t);
    await type(t, w);
    w.c.leaveFocusView();
    await w.settle();
    expect(plotsName(w), 'Skerries');
    expect(w.c.hasOpenEditorCommits, isFalse);
    w.c.undo();
    expect(plotsName(w), 'Plots');
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('a page switch or the app closing asks for it, and it is written', (t) async {
    final w = await open(t);
    await type(t, w);
    w.c.commitOpenEditors();
    await w.settle();
    expect(plotsName(w), 'Skerries');
    expect(w.c.hasOpenEditorCommits, isFalse);
  });

  testWidgets('a name that can\'t be written is dropped on leaving', (t) async {
    final w = await open(t);
    await type(t, w, '  ');
    w.c.leaveFocusView();
    await w.settle();
    expect(plotsName(w), 'Plots');
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('an outside change shows, and the selection stays with its layer', (t) async {
    final w = await open(t);
    await w.click(w.place(seaLon + 0.0065, seaLat + 0.001));
    final feature = w.map.selectedFeature;
    final next = (MapCommands(w.saved).renameLayer('track', 'Ferry') as MapChanged).data;
    await w.outside(next);
    expect(w.map.data, next);
    expect(w.map.selectedLayer, 'plots');
    expect(w.map.selectedFeature, feature);
    final gone = (MapCommands(next).removeLayer('plots') as MapChanged).data;
    await w.outside(gone);
    expect(w.map.selectedLayer, isNull);
    expect(w.state.loader.scene.map((layer) => layer.id), ['track']);
  });

  testWidgets('a name open on a layer another device removed is dropped', (t) async {
    final w = await open(t);
    await type(t, w);
    await w.outside((MapCommands(w.saved).removeLayer('plots') as MapChanged).data);
    expect(w.saved['plots'], isNull);
    expect(w.c.hasOpenEditorCommits, isFalse);
    expect(find.text('The map changed, so what you were typing was dropped.'), findsOneWidget);
  });

  testWidgets('a name typed over an outside change goes on the new data', (t) async {
    final w = await open(t);
    await type(t, w);
    // The page has it before the widget learns of it.
    final next = (MapCommands(w.saved).renameLayer('track', 'Ferry') as MapChanged).data;
    w.c.applyExternal(
      w.c.page.replaceNode(commitBox(w.record!, w.module.codec, next, device: 'other', at: 1900000000000)),
      save: false,
    );
    w.c.commitOpenEditors();
    await w.settle();
    expect(plotsName(w), 'Skerries');
    expect(w.saved['track']!.name, 'Ferry');
  });

  testWidgets('a button pressed on stale data changes nothing and shows the new data', (t) async {
    final w = await open(t);
    final next = (MapCommands(w.saved).renameLayer('track', 'Ferry') as MapChanged).data;
    w.c.applyExternal(
      w.c.page.replaceNode(commitBox(w.record!, w.module.codec, next, device: 'other', at: 1900000000000)),
      save: false,
    );
    w.map.setVisible('plots', visible: false);
    await w.settle();
    expect(w.saved, next);
    expect(find.text('The map changed. Try again.'), findsOneWidget);
  });

  testWidgets('a box deleted by sync keeps the name that was open', (t) async {
    final w = await open(t);
    await type(t, w);
    w.c.applyExternal(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)), save: false);
    await w.settle();
    expect(w.record, isNotNull);
    expect(plotsName(w), 'Skerries');
  });

  testWidgets('a type that is disallowed gets the open name first', (t) async {
    final w = await open(t);
    await type(t, w);
    w.c.disallowedTypes = {MapCodec.id};
    await w.settle();
    expect(plotsName(w), 'Skerries');
    expect(find.byType(MapBoxView), findsNothing);
  });

  testWidgets('a page that turns read-only gets the open name, and nothing edits', (t) async {
    final w = await open(t);
    await type(t, w);
    w.c.readOnly = true;
    await w.settle();
    expect(plotsName(w), 'Skerries');
    expect(find.byTooltip('Hide Plots'), findsNothing);
    expect(w.takesDrops, isFalse);
    // It can still be looked at, and measured.
    if (w.c.focusViewId != w.id) await w.enter();
    final zoom = w.view.camera.zoom;
    await w.wheel(w.middle, -200);
    expect(w.view.camera.zoom, greaterThan(zoom));
    w.state.surfaceFocus.requestFocus();
    await w.settle();
    await w.key(LogicalKeyboardKey.keyM);
    await w.key(LogicalKeyboardKey.delete);
    expect(w.record, isNotNull);
    expect(find.byKey(mapMeasureCardKey), findsOneWidget);
  });

  testWidgets('Delete with the focus outside the map keeps the box', (t) async {
    final w = await open(t);
    // Something the canvas holds beside the map, which the map's own keys
    // never hear.
    final canvas = w.state.surfaceFocus.ancestors.firstWhere((n) => n.canRequestFocus && n is! FocusScopeNode);
    final beside = FocusNode(debugLabel: 'Beside');
    addTearDown(beside.dispose);
    final held = beside.attach(canvas.context)..reparent(parent: canvas);
    beside.requestFocus();
    await w.settle();
    expect(beside.hasPrimaryFocus, isTrue);
    await w.key(LogicalKeyboardKey.delete);
    await w.key(LogicalKeyboardKey.backspace);
    expect(w.record, isNotNull);
    held.detach();
  });

  testWidgets('every change is one step, and Ctrl+Z on the drawing takes it back', (t) async {
    final w = await open(t);
    final before = w.saved;
    w.map.setVisible('plots', visible: false);
    w.map.setUnits(MapUnits.imperial);
    await w.settle();
    w.state.surfaceFocus.requestFocus();
    await w.settle();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await w.key(LogicalKeyboardKey.keyZ);
    expect(w.saved.units, MapUnits.metric);
    await w.key(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(w.saved, before);
    expect(w.map.data, before);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await w.key(LogicalKeyboardKey.keyY);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect((w.saved['plots']! as MapLayer).isVisible, isFalse);
  });

  testWidgets('the layer leaves the screen: its picture is let go and nothing is read', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder);
    await w.pump();
    expect(w.state.picture.hasPicture, isTrue);
    w.c.page.node(w.id);
    final box = w.record!;
    w.c.applyExternal(w.c.page.replaceNode(box.withBounds(Bounds(40, 90000, 480, 360))), save: false);
    await w.settle();
    expect(w.state.picture.hasPicture, isFalse);
  });
}
