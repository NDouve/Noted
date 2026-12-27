// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The open name field: a name another device gave meanwhile isn't written over.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  Future<MapWorld> open(WidgetTester t) async {
    final files = MapFolder();
    final w = MapWorld(t, seaMap(files), folder: files, panel: true);
    await w.pump();
    await w.enter();
    return w;
  }

  Finder title() => find.widgetWithText(TextField, 'Title');
  Finder layerName() => find.descendant(of: find.byKey(const ValueKey('map-layer-plots')), matching: find.byType(TextField));

  MapData changed(MapOutcome outcome) => (outcome as MapChanged).data;

  Future<void> submit(MapWorld w) async {
    await w.t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
  }

  for (final (what, field, theirs) in [
    ('a layer', layerName, (MapData d) => changed(MapCommands(d).renameLayer('plots', 'Theirs'))),
    ('the title', title, (MapData d) => changed(MapCommands(d).setTitle('Theirs'))),
  ]) {
    testWidgets('$what another device renamed while its name was typed: both are kept', (t) async {
      final w = await open(t);
      await w.tap(what == 'the title' ? find.text('Map') : find.text('Plots'));
      await t.enterText(field(), 'Mine');
      await w.settle();
      await w.outside(theirs(w.saved));
      await submit(w);
      expect(w.record!.hasRecordedConflicts, isTrue);
      expect(w.map.notice?.text, 'The map changed elsewhere too. Both versions are kept.');
    });
  }

  testWidgets('a name typed beside an unrelated change is one plain step', (t) async {
    final w = await open(t);
    await w.tap(find.text('Plots'));
    await t.enterText(layerName(), 'Mine');
    await w.settle();
    await w.outside(changed(MapCommands(w.saved).renameLayer('track', 'Ferry')));
    await submit(w);
    expect((w.saved['plots']!.name, w.saved['track']!.name), ('Mine', 'Ferry'));
    expect(w.record!.hasRecordedConflicts, isFalse);
  });
}
