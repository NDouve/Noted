// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A Model box whose file in the page's folder is missing or damaged, through
// the real window and the app's own attachment store.

import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../packages/boxes/model/test/model_files.dart';
import 'support/shell_world.dart';

// The key of the drawn model (`modelFrameKey` in the module).
final _drawn = find.byKey(const ValueKey('model-frame'));
final _damaged = find.text('The file is damaged. A copy is kept in the page\'s folder.');
final _stl = binaryStl(box(10, 10, 10));
final _spoilt = Uint8List.fromList(_stl)..[90] ^= 1;

Future<void> _until(WidgetTester t, bool Function() done, String what) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await t.pump(const Duration(milliseconds: 50));
    // no-fixed-wait: a bounded poll of the condition.
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(done(), isTrue, reason: 'waited too long for $what');
}

/// The window on a page beside the one with the model, and the model's file.
Future<(ShellWorld, File, String)> _imported(WidgetTester t) async {
  final w = await ShellWorld.open(t, size: const Size(1440, 900), picker: ({required imagesOnly}) async => []);
  final path = (File('${w.dir.path}/a.stl')..writeAsBytesSync(_stl)).path;
  final at = t.getCenter(find.byKey(PageCanvas.overlayKey));
  t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
    DropDoneDetails(files: [DropItemFile(path)], localPosition: at, globalPosition: at),
  );
  await _until(t, () => find.byKey(const ValueKey('import-ok')).evaluate().isNotEmpty, 'the question');
  await t.tap(find.byKey(const ValueKey('import-ok')));
  await _until(t, () => importsRunning.value == 0 && w.nb.current!.page.nodes.isNotEmpty, 'the import');
  await w.settle(t);
  final id = w.nb.current!.page.nodes.whereType<BoxRecord>().single.id;
  await w.run(t, () => w.nb.open(w.second));
  final file = Directory('${w.dir.path}/pages/${w.first}.assets').listSync().whereType<File>().single;
  return (w, file, id);
}

Future<void> _select(WidgetTester t, ShellWorld w, String id) async {
  await w.run(t, () => w.nb.open(w.first));
  await w.settle(t);
  w.canvas(t).controller.select(id);
}

void main() {
  testWidgets('a model whose file is only there as a kept copy gets it back, and loads', (t) async {
    final (w, file, id) = await _imported(t);
    file.renameSync('${file.path}.kept-1');
    await _select(t, w, id);
    await _until(t, () => _drawn.evaluate().isNotEmpty, 'the model');
    expect(file.readAsBytesSync(), _stl);
    expect(find.text('Still syncing'), findsNothing);
    await w.close(t);
  });

  testWidgets('a damaged file that is repaired at the same length loads in the open page', (t) async {
    final (w, file, id) = await _imported(t);
    file.writeAsBytesSync(_spoilt);
    await _select(t, w, id);
    await _until(t, () => _damaged.evaluate().isNotEmpty, 'damaged');
    await w.settle(t);
    expect(file.existsSync(), isFalse, reason: 'moved aside');
    file.writeAsBytesSync(_stl);
    (w.canvas(t).widget.attachments! as PageAttachments).filesChanged();
    await _until(t, () => _drawn.evaluate().isNotEmpty, 'the model');
    expect(_damaged, findsNothing);
    await w.close(t);
  });
}
