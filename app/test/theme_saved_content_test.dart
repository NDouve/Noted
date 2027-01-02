// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Switching theme writes settings.json's "theme" and nothing else (task 6):
// no page or binder file is rewritten, and a box keeps its stored content.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

Map<String, (List<int>, DateTime)> _snapshot(Directory root) => {
  for (final e in root.listSync(recursive: true).whereType<File>())
    if (!e.path.endsWith('settings.json')) e.path: (e.readAsBytesSync(), e.lastModifiedSync()),
};

/// The data of the drawing box in the text of a saved page.
Object? _savedData(String page) {
  Object? find(Object? node) {
    if (node is Map) {
      if (node['type'] == DrawingCodec.id) return node['data'];
      return node.values.map(find).nonNulls.firstOrNull;
    }
    return node is List ? node.map(find).nonNulls.firstOrNull : null;
  }

  return find(jsonDecode(page));
}

void main() {
  testWidgets('a page reopened and saved under each theme keeps its explicit colours', (t) async {
    final w = await ShellWorld.open(t);
    const codec = DrawingCodec();
    final colours = [...PenSettings.colors, 0xFF123456];
    final drawing = DrawingData(
      strokes: [
        for (final (i, colour) in colours.indexed)
          Stroke(id: 's$i', color: colour, points: Float64List.fromList([10, 10.0 + i * 5, 0.5, 0, 60, 10.0 + i * 5, 0.5, 1])),
      ],
    );
    w.nb.current!.insertBox(commitBox(createBox(codec, const Bounds(100, 200, 200, 100)), codec, drawing));
    await w.run(t, () => w.nb.flush());

    for (final (i, theme) in [ThemeSetting.dark, ThemeSetting.light, ThemeSetting.system].indexed) {
      w.settings.theme = theme;
      await t.pumpAndSettle();
      await w.openPage(t, w.second);
      await w.openPage(t, w.first);
      // A change to the page, so it is written again.
      await w.addNote(t, 'n$i', 'saved', at: Bounds(400, 100.0 + i * 60, 200, 40));
      await w.run(t, () => w.nb.flush());
      final box = w.nb.current!.page.nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == DrawingCodec.id);
      final saved = File('${w.dir.path}/pages/${w.first}.canvas').readAsStringSync();
      expect(saved, contains('n$i'), reason: 'the page was written under ${theme.name}');
      expect([for (final s in codec.decode(box.data!.decode(), 1).strokes) s.color], colours, reason: theme.name);
      expect([for (final s in codec.decode(_savedData(saved), 1).strokes) s.color], colours, reason: theme.name);
    }
    await w.close(t);
  });
  testWidgets(
    'Light, Precision, Follow system: no page or binder file is written and the content is the same',
    (t) async {
      final w = await ShellWorld.open(t);
      await w.addNote(t, 'n', 'hello');
      await t.runAsync(() => w.nb.flush());
      final b = await w.addBinderWithPage(t, 'Work');
      await t.runAsync(() => w.nb.flush());
      await w.settle(t);
      final before = await t.runAsync(() async => _snapshot(w.dir));
      final page = w.nb.current!.page;
      expect(b.path, isNotEmpty);

      Brightness shown() => Theme.of(t.element(find.byType(Scaffold).first)).brightness;
      for (final theme in [ThemeSetting.dark, ThemeSetting.system, ThemeSetting.light]) {
        w.settings.theme = theme;
        await t.pumpAndSettle();
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      }
      w.settings.theme = ThemeSetting.dark;
      await t.pumpAndSettle();
      expect(shown(), Brightness.dark);
      // The dark canvas draws the outline-control token.
      expect(
        NotedColors.of(t.element(find.byType(Scaffold).first)).outlineControl,
        DesignColors.dark.outlineControl,
      );
      await t.runAsync(() => w.nb.flush());
      final after = await t.runAsync(() async => _snapshot(w.dir));
      expect(after!.keys, before!.keys);
      for (final k in before.keys) {
        expect(after[k]!.$1, before[k]!.$1, reason: k);
        expect(after[k]!.$2, before[k]!.$2, reason: '$k was not rewritten');
      }
      expect(identical(w.nb.current!.page, page), isTrue, reason: 'the page model is untouched');
      expect(w.settings.theme, ThemeSetting.dark);
      await w.close(t);
    },
  );
}
