// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Photos dropped on the window or chosen with Import go into the Photo
// comparison box, through the window's own handlers and the page's own folder.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_photos/noted_box_photos.dart';
import 'package:noted_box_photos/src/ui/photos_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

/// A dropped file that counts its reads, can wait before one, and can say that
/// it is larger than it is.
class _Dropped extends DropItemFile {
  _Dropped(super.path, {this.gate, this.size});

  final Completer<void>? gate;
  final int? size;
  int reads = 0;

  @override
  Future<int> length() async => size ?? await super.length();

  @override
  Future<Uint8List> readAsBytes() async {
    reads++;
    await gate?.future;
    return super.readAsBytes();
  }
}

void main() {
  late Uint8List red, blue;
  late List<String> notices;

  setUp(() {
    notices = [];
    importCapabilities = const ImportCapabilities();
  });

  tearDown(() => importPicker = pickImportSources);

  Future<Uint8List> picture(Color color) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 40, 30), Paint()..color = color);
    final image = await recorder.endRecording().toImage(40, 30);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return bytes!.buffer.asUint8List();
  }

  PhotosBoxViewState view(WidgetTester t) => t.state(find.byType(PhotosBoxView));
  BoxRecord box(ShellWorld w) => w.nb.current!.page.node('b')! as BoxRecord;
  List<Photo> photos(ShellWorld w) => const PhotosCodec().decode(box(w).data!.decode(), 1).photos;
  List<Object?> names(ShellWorld w) => [for (final photo in photos(w)) photo.file['name']];

  /// The types of the boxes on the open page but this one.
  List<String> made(ShellWorld w) => [
    for (final node in w.nb.current!.page.nodes.whereType<BoxRecord>())
      if (node.id != 'b') node.typeId,
  ];

  /// Pumps frames and real time until [done].
  Future<void> until(WidgetTester t, bool Function() done) async {
    final end = DateTime.now().add(const Duration(seconds: 15) * realIoScale);
    while (!done()) {
      if (DateTime.now().isAfter(end)) fail('waited too long');
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => realIoPause(10));
    }
  }

  /// The import and what the box does with its batch are over.
  Future<void> added(WidgetTester t) async {
    await until(t, () => importsRunning.value == 0);
    await until(t, () => !view(t).adding!.isBusy.value);
    await t.pump();
  }

  /// The window with an empty box under the middle of the canvas, where [drop]
  /// drops, or beside it.
  Future<ShellWorld> open(WidgetTester t, {bool under = true}) async {
    (red, blue) = (await t.runAsync(
      () async => (await picture(const Color(0xFFCC2222)), await picture(const Color(0xFF2222CC))),
    ))!;
    final w = await ShellWorld.open(t, size: const Size(1440, 900), picker: ({required imagesOnly}) async => const []);
    final sub = w.nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    final p = w.canvas(t).pageAtGlobal(t.getCenter(find.byKey(PageCanvas.overlayKey)))!;
    const codec = PhotosCodec();
    final data = codec.create();
    w.nb.current!.insertBox(
      BoxRecord.create(
        id: 'b',
        typeId: PhotosCodec.id,
        dataVersion: 1,
        bounds: under ? Bounds(p.dx - 200, p.dy - 150, 400, 300) : const Bounds(20, 20, 200, 150),
        data: RawJson.encode(codec.encode(data)),
        snapshotText: codec.snapshotText(data),
        rev: 'r-b',
      ),
    );
    await w.settle(t);
    return w;
  }

  Future<void> focus(WidgetTester t, ShellWorld w) async {
    expect(w.nb.current!.enterFocusView('b'), isTrue);
    await w.settle(t);
  }

  Future<_Dropped> write(
    WidgetTester t,
    ShellWorld w,
    String name,
    List<int> bytes, {
    Completer<void>? gate,
    int? size,
  }) async {
    final path = '${w.dir.path}/$name';
    await t.runAsync(() => File(path).writeAsBytes(bytes));
    return _Dropped(path, gate: gate, size: size);
  }

  /// Drops [files] in the middle of the canvas through the window's handler.
  void drop(WidgetTester t, List<_Dropped> files) {
    final at = t.getCenter(find.byKey(PageCanvas.overlayKey));
    t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
      DropDoneDetails(files: files, localPosition: at, globalPosition: at),
    );
  }

  /// The pictures of all photos are read from the folder of the page [id].
  Future<void> expectPictures(WidgetTester t, ShellWorld w, String id) async {
    if (w.nb.current!.focusViewId == null) await focus(t, w);
    for (final photo in photos(w)) {
      expect(File('${w.dir.path}/pages/$id.assets/${photo.file['file']}').existsSync(), isTrue);
      await until(t, () => view(t).pictures.of(photo.id).image != null);
    }
  }

  for (final inFocusView in [false, true]) {
    testWidgets('a mixed drop ${inFocusView ? 'in Focus view' : 'on the page'}: photos in the box as one step, '
        'the PDF as usual, saved and opened again', (t) async {
      final w = await open(t, under: !inFocusView), page = w.nb.currentId!;
      if (inFocusView) await focus(t, w);
      drop(t, [
        await write(t, w, 'a.png', red),
        await write(t, w, 'p.pdf', [1, 2, 3]),
        await write(t, w, 'b.png', blue),
      ]);
      await added(t);
      expect(names(w), ['a.png', 'b.png']);
      expect(made(w), ['noted.file']);
      expect(notices, isEmpty);
      // An imported box is shown, so it ends Focus view, today as before.
      expect(w.nb.current!.focusViewId, isNull);
      await expectPictures(t, w, page);

      w.nb.current!.leaveFocusView();
      await w.settle(t);
      final c = w.nb.current!;
      // The PDF's box is a step of its own.
      var steps = 0;
      while (photos(w).isNotEmpty) {
        expect(photos(w), hasLength(2));
        c.undo();
        steps++;
      }
      expect(steps, lessThanOrEqualTo(2));
      while (c.canRedo) {
        c.redo();
      }
      expect(names(w), ['a.png', 'b.png'], reason: 'they came and went together');

      final text = box(w).data!.text;
      await settleSaves(t, w.nb);
      await w.openPage(t, w.second);
      expect(find.byType(PhotosBoxView), findsNothing);
      await w.openPage(t, page);
      expect(box(w).data!.text, text);
      await expectPictures(t, w, page);
      w.nb.current!.leaveFocusView();
      late Notebook again;
      await t.runAsync(() async {
        again = Notebook(PageStore(Directory('${w.dir.path}/pages')), buildModules(), saveDelay: Duration.zero);
        await again.load();
        await again.open(page);
      });
      expect((again.current!.page.node('b')! as BoxRecord).data!.text, text);
      again.dispose();
      await w.close(t);
    });
  }

  testWidgets('beside the box a dropped picture is an image box', (t) async {
    final w = await open(t, under: false);
    drop(t, [await write(t, w, 'a.png', red)]);
    await until(t, () => importsRunning.value == 0 && made(w).isNotEmpty);
    expect((photos(w).length, made(w).single), (0, 'noted.image'));
    await w.close(t);
  });

  testWidgets('a file over the limit is never read, and is named; the other goes in', (t) async {
    final w = await open(t);
    final big = await write(t, w, 'big.png', red, size: PhotosLimits.fileBytes + 1);
    drop(t, [big, await write(t, w, 'b.png', blue)]);
    await added(t);
    expect((big.reads, names(w).single), (0, 'b.png'));
    expect(notices.single, contains('big.png'));
    await w.close(t);
  });

  for (final isEntering in [true, false]) {
    testWidgets('Focus view ${isEntering ? 'entered' : 'left'} while a dropped photo is read: all go in, as one step', (
      t,
    ) async {
      final w = await open(t);
      if (!isEntering) await focus(t, w);
      final gate = Completer<void>(), first = await write(t, w, 'a.png', red, gate: gate);
      drop(t, [first, await write(t, w, 'b.png', blue)]);
      await until(t, () => first.reads == 1);
      if (isEntering) {
        await focus(t, w);
      } else {
        w.nb.current!.leaveFocusView();
        await w.settle(t);
      }
      expect(photos(w), isEmpty);
      gate.complete();
      await added(t);
      expect(names(w), ['a.png', 'b.png']);
      expect((notices.isEmpty, made(w).isEmpty), (true, true));
      w.nb.current!.undo();
      expect(photos(w), isEmpty);
      await w.close(t);
    });
  }

  testWidgets('Import in Focus view: the photo goes to the box, the PDF is imported', (t) async {
    final w = await open(t), page = w.nb.currentId!;
    await focus(t, w);
    importPicker = () async => [
      ImportSource('a.png', length: () async => red.length, read: () async => red),
      ImportSource('p.pdf', length: () async => 3, read: () async => Uint8List.fromList([1, 2, 3])),
    ];
    unawaited(w.canvas(t).commands.invoke('app.import'));
    await until(t, () => made(w).isNotEmpty && photos(w).isNotEmpty);
    await added(t);
    expect((names(w).single, made(w).single), ('a.png', 'noted.file'));
    await expectPictures(t, w, page);
    await w.close(t);
  });

  testWidgets('Import on the page asks no box', (t) async {
    final w = await open(t);
    importPicker = () async => [ImportSource('a.png', length: () async => red.length, read: () async => red)];
    unawaited(w.canvas(t).commands.invoke('app.import'));
    await until(t, () => made(w).isNotEmpty);
    expect((photos(w).length, made(w).single), (0, 'noted.image'));
    await w.close(t);
  });
}
