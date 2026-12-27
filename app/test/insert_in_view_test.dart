// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Where a box added from Focus view ends up: in the view the page comes back to.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

void main() {
  // Whole if it fits with the room for its bars, as the canvas counts, else its
  // start. A chart zooms the page out to be seen whole, so the zoom isn't 1.
  String? missed(WidgetTester t, ShellWorld w, String box) {
    final v = w.canvas(t).view!;
    final rect = w.nb.current!.page.node(box)!.bounds!.rect;
    final screen = Rect.fromPoints(v.toScreen(rect.topLeft), v.toScreen(rect.bottomRight));
    final area = (Offset.zero & t.getSize(find.byKey(PageCanvas.overlayKey))).inflate(1);
    final whole = screen.inflate(canvasChromePadding * v.scale);
    final fits = whole.width <= area.width && whole.height <= area.height;
    final seen = fits
        ? area.contains(screen.topLeft) && area.contains(screen.bottomRight - const Offset(0.5, 0.5))
        : area.contains(screen.topLeft);
    return seen ? null : '$screen in $area';
  }

  for (final width in [420.0, 900.0, 1400.0]) {
    testWidgets('a box added from Focus view is in view, $width wide', (t) async {
      final runner = importRunner;
      importRunner = <R>(R Function() work) async => work();
      final md = utf8.encode('# One\n\ntwo\n');
      importPicker = () async => [ImportSource('a.md', length: () async => md.length, read: () async => md)];
      addTearDown(() {
        importPicker = pickImportSources;
        importRunner = runner;
      });
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      );
      var file = IncomingFile('a.png', png);
      final w = await ShellWorld.open(t, size: Size(width, 700), picker: ({required imagesOnly}) async => [file]);
      final c = w.nb.current!;
      await w.addNote(t, 'far', 'far', at: const Bounds(1800, 2400, 300, 40));
      await w.addNote(t, 'near', 'near', at: const Bounds(60, 60, 300, 40));
      await w.settle(t);
      final wrong = <String>[];
      for (final id in [...insertBoxTools, 'paste']) {
        // These need a passphrase first; they share the path of the others.
        if (id == 'noted.encrypted.insert') continue;
        c.enterFocusView('far');
        await w.settle(t);
        expect(c.focusViewId, 'far');
        final before = {for (final n in c.page.nodes) n.id};
        file = id == 'noted.image.insert' ? IncomingFile('a.png', png) : IncomingFile('a.txt', utf8.encode('alpha'));
        if (id == 'paste') {
          unawaited(w.canvas(t).insertFiles([file]));
        } else {
          unawaited(w.canvas(t).commands.invoke(id));
        }
        for (var i = 0; i < 30 && c.page.nodes.every((n) => before.contains(n.id)); i++) {
          final ok = find.byKey(const ValueKey('import-ok'));
          if (ok.evaluate().isNotEmpty) await t.tap(ok);
          await w.settle(t);
        }
        await w.settle(t);
        final added = [
          for (final n in c.page.nodes)
            if (!before.contains(n.id)) n.id,
        ];
        if (added.isEmpty) {
          wrong.add('$id: nothing added');
          continue;
        }
        if (c.focusViewId != null) wrong.add('$id: still in Focus view');
        c.leaveFocusView();
        await w.settle(t);
        final off = missed(t, w, added.first);
        if (off != null) wrong.add('$id: $off');
        c.select(null);
        w.canvas(t).focusCanvas();
        await w.settle(t);
        for (final n in added) {
          if (c.page.node(n) != null) c.delete(n);
        }
        await w.settle(t);
      }
      await w.close(t);
      await t.pump(const Duration(seconds: 1));
      expect(wrong, isEmpty);
    });
  }
}
