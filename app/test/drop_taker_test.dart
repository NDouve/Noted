// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Files dropped on the canvas while a box in Focus view takes them: they go to
// it unread, and nothing is imported.

import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

/// A taker of a box that reads its files itself.
class _Reads with FileTaker {
  _Reads(this.take);
  final Future<void> Function(List<OfferedFile>) take;

  @override
  bool get readsFiles => true;
  @override
  Future<void> takeOffered(List<OfferedFile> files) => take(files);
  @override
  bool takesFile(String name) => throw StateError('not asked');
  @override
  int get maxFileBytes => throw StateError('not asked');
  @override
  void takeFiles(FileBatch batch) => throw StateError('not used');
}

void main() {
  late List<List<OfferedFile>> taken;
  Future<void> take(List<OfferedFile> files) async => taken.add(files);

  setUp(() {
    taken = [];
    // No PDF renderer, whatever the platform has: a PDF asks nothing.
    importCapabilities = const ImportCapabilities();
  });

  /// The app with note `a`, in Focus view, with [taker] registered for it.
  Future<ShellWorld> open(WidgetTester t, {Future<void> Function(List<OfferedFile>)? taker}) async {
    final w = await ShellWorld.open(t, size: const Size(1440, 900));
    await w.addNote(t, 'a', 'alpha');
    final c = w.nb.current!;
    if (taker != null) c.addFileTaker('a', _Reads(taker));
    expect(c.enterFocusView('a'), isTrue);
    await w.settle(t);
    return w;
  }

  File write(ShellWorld w, String name, List<int> bytes) =>
      File('${w.dir.path}/$name')..writeAsBytesSync(bytes);

  void dropAt(WidgetTester t, Offset at, List<String> paths) =>
      t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
        DropDoneDetails(files: [for (final p in paths) DropItemFile(p)], localPosition: at, globalPosition: at),
      );

  /// Drops [paths] on the middle of the canvas and waits for real IO.
  Future<void> drop(WidgetTester t, ShellWorld w, List<String> paths) async {
    dropAt(t, t.getCenter(find.byKey(PageCanvas.overlayKey)), paths);
    await w.settle(t);
  }

  List<String> types(ShellWorld w) => [
    for (final b in w.nb.current!.page.nodes.whereType<BoxRecord>()) b.typeId,
  ];

  final dialog = find.byKey(const ValueKey('import-dialog'));

  testWidgets('the taker gets them with their sizes; no box, no dialog, no import', (t) async {
    final w = await open(t, taker: take);
    // A .md would ask how to import it.
    final a = write(w, 'site.md', [1, 2, 3]), b = write(w, 'site.dbf', [4]);
    await drop(t, w, [a.path, b.path]);
    expect([for (final f in taken.single) (f.name, f.length)], [('site.md', 3), ('site.dbf', 1)]);
    expect(types(w), ['noted.note']);
    expect(dialog, findsNothing);
    expect(importsRunning.value, 0);
    expect(w.nb.current!.focusViewId, 'a');
    // Read only now: it gives what the file holds at this moment.
    a.writeAsBytesSync([7, 7]);
    expect(await t.runAsync(taken.single.first.read), [7, 7]);
    await w.close(t);
  });

  testWidgets('without a taker a drop in Focus view imports as before', (t) async {
    final w = await open(t);
    await drop(t, w, [write(w, 'site.md', [35]).path]);
    expect(dialog, findsOneWidget);
    await t.tap(find.byKey(const ValueKey('import-cancel')));
    await w.settle(t);
    await drop(t, w, [write(w, 'x.pdf', [1]).path]);
    for (var i = 0; i < 100 && importsRunning.value > 0; i++) {
      await w.settle(t);
    }
    expect(importsRunning.value, 0, reason: 'the import finished');
    expect(types(w), ['noted.note', 'noted.file']);
    await w.close(t);
  });

  testWidgets('a drop outside the viewport reaches no taker', (t) async {
    final w = await open(t, taker: take);
    final f = write(w, 'site.kml', [1]);
    dropAt(t, const Offset(5, 5), [f.path]);
    await w.settle(t);
    expect(taken, isEmpty);
    expect(types(w), ['noted.note']);
    await w.close(t);
  });

  testWidgets('a page that turned read-only takes nothing', (t) async {
    final w = await open(t, taker: take);
    w.nb.current!.readOnly = true;
    await t.pump();
    await drop(t, w, [write(w, 'site.kml', [1]).path]);
    expect(taken, isEmpty);
    expect(types(w), ['noted.note']);
    await w.close(t);
  });

  testWidgets('a folder, or a file that can\'t be read, keeps all out and is named', (t) async {
    final w = await open(t, taker: take);
    final f = write(w, 'site.shp', [1]);
    final d = Directory('${w.dir.path}/parcels')..createSync();
    await drop(t, w, [f.path, d.path]);
    expect(find.text('"parcels" is a folder. Nothing was added.'), findsOneWidget);
    await drop(t, w, [f.path, '${w.dir.path}/gone.dbf']);
    await t.pumpAndSettle();
    expect(find.text('"gone.dbf" could not be read. Nothing was added.'), findsOneWidget);
    expect(taken, isEmpty);
    expect(types(w), ['noted.note']);
    await w.close(t);
  });

  testWidgets('a box that leaves Focus view while the sizes are read takes nothing, and the user is told', (t) async {
    final w = await open(t, taker: take);
    final f = write(w, 'site.kml', [1]);
    dropAt(t, t.getCenter(find.byKey(PageCanvas.overlayKey)), [f.path]);
    w.nb.current!.leaveFocusView();
    await w.settle(t);
    expect(taken, isEmpty);
    expect(types(w), ['noted.note']);
    expect(find.text(importStoppedNotice), findsOneWidget);
    await w.close(t);
  });

  testWidgets('a box still busy with its files counts as no running import', (t) async {
    final gate = Completer<void>();
    final w = await open(t, taker: (_) => gate.future);
    await drop(t, w, [write(w, 'site.kml', [1]).path]);
    expect(importsRunning.value, 0);
    gate.complete();
    await w.settle(t);
    await w.close(t);
  });

  testWidgets('a taker that fails is told to the user', (t) async {
    final w = await open(t, taker: (_) async => throw StateError('broken'));
    await drop(t, w, [write(w, 'site.kml', [1]).path]);
    expect(find.text('The files could not be added.'), findsOneWidget);
    expect(t.takeException(), isNull);
    await w.close(t);
  });
}
