// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An export of a box before, while and after a photo or a mark is deleted,
// taken back and deleted again, through the module's export and the box's own
// read-only view.

import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

const _viewKey = ValueKey('export-view');

/// A module that never exported, whose box compares as the one of [w] does now.
PhotosModule _fresh(PhotosWorld w) {
  final module = PhotosModule(), pair = w.active.sight.pair;
  final session = module.sessionOf(w.id)..mode = w.active.sight.mode;
  if (pair != null) {
    session
      ..sides[PhotoSide.before] = pair.before.id
      ..sides[PhotoSide.after] = pair.after.id;
  }
  return module;
}

/// A box with three photos, each with a followed line, and their files.
Future<PhotosWorld> _open(WidgetTester t, CompareMode mode) async {
  final store = MemoryStore();
  Map<String, Object?> one(String id, String date, int shade) => {
    ...photo(
      id,
      date: date,
      marks: [
        mark(
          'line-$id',
          'line',
          [
            [100, 100 + shade],
            [300, 100 + shade],
          ],
          {'track': 't1'},
        ),
      ],
    ),
    'file': store.keep(pngOf(400, 300, (x, y) => Color.fromARGB(255, shade, x % 256, y % 256)), name: '$id.png'),
    'width': 400,
    'height': 300,
    ...scaleOf(1),
  };
  final data = boxOf(
    tracks: [track('t1', 'Crack')],
    photos: [one('a', '2026-05-01', 40), one('b', '2026-06-01', 90), one('c', '2026-07-01', 140)],
  );
  final w = PhotosWorld(t, data, store: store);
  await w.pump();
  await w.enter();
  await w.mode(mode);
  await w.load();
  return w;
}

PhotosData _data(PhotosWorld w) => (w.c.modules.codecs.resolve(w.record!) as LiveBox).data as PhotosData;

/// The pixels of the box's view for an export, drawn beside the live one.
Future<Uint8List> _draw(WidgetTester t, PhotosWorld w, PhotosData data, PhotosModule module) async {
  final entry = OverlayEntry(
    builder: (context) => Positioned(
      left: 0,
      top: 0,
      width: newPhotosBoxSize.width,
      height: newPhotosBoxSize.height,
      child: RepaintBoundary(
        key: _viewKey,
        child: Material(
          child: Builder(
            builder: (context) => module.hostBuild(
              context,
              BoxBinding(
                boxId: w.id,
                data: data,
                bounds: Offset.zero & newPhotosBoxSize,
                readOnly: true,
                autoHeight: false,
                autofocus: false,
                commit: (_) {},
                requestBounds: (_) {},
                attachments: w.store,
                offscreen: true,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  Overlay.of(w.canvas.currentContext!, rootOverlay: true).insert(entry);
  await t.pump();
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_viewKey));
  final bytes = (await t.runAsync(() async {
    final image = await boundary.toImage();
    final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return Uint8List.fromList(pixels!.buffer.asUint8List());
  }))!;
  entry
    ..remove()
    ..dispose();
  await t.pump();
  return bytes;
}

/// What the module's export of [data] gives; [during] runs while the host is
/// asked for its view, before it is drawn.
Future<ExportedFile> _export(
  WidgetTester t,
  PhotosWorld w,
  PhotosData data,
  ExportFormat format, {
  Future<void> Function()? during,
  PhotosModule? by,
}) async {
  final module = by ?? w.module;
  Completer<Uint8List?>? asked;
  ExportedFile? file;
  Object? failure;
  var isDone = false;
  unawaited(
    module
        .hostExport(
          data,
          format,
          ExportContext(
            size: newPhotosBoxSize,
            attachments: w.store,
            viewRenderer: () => (asked = Completer<Uint8List?>()).future,
          ),
        )
        .then<void>((made) => file = made, onError: (Object error) => failure = error)
        .whenComplete(() => isDone = true),
  );
  for (var i = 0; !isDone; i++) {
    expect(i, lessThan(500), reason: 'the export ends');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump();
    if (asked case final view?) {
      asked = null;
      await during?.call();
      view.complete(await _draw(t, w, data, module));
    }
  }
  expect((failure, t.takeException()), (null, null));
  expect(module.exported.length, 0, reason: 'its pictures are freed');
  return file!;
}

Future<(Uint8List, String, String?)> _both(WidgetTester t, PhotosWorld w) async {
  final png = await _export(t, w, _data(w), ExportFormat.png);
  final csv = await _export(t, w, _data(w), ExportFormat.csv);
  return (png.bytes, utf8.decode(csv.bytes), png.notice);
}

void main() {
  // What is picked first, and what deletes it.
  final deletes = <String, (String, bool Function(PhotosWorld w))>{
    'the newest photo': ('c', (w) => w.active.deletePhoto()),
    'the oldest photo': ('a', (w) => w.active.deletePhoto()),
    'a mark': (
      'c',
      (w) {
        w.active.select(['line-c']);
        return w.active.deleteSelection();
      },
    ),
  };

  for (final mode in [CompareMode.single, CompareMode.sideBySide, CompareMode.overlay]) {
    for (final MapEntry(key: name, value: (picked, delete)) in deletes.entries) {
      testWidgets('${mode.name}: $name deleted, taken back and deleted again exports as it shows', (t) async {
        final w = await _open(t, mode);
        w.active.choosePhoto(picked, picks: true);
        await w.settle();
        final before = await _both(t, w);
        expect(delete(w), isTrue);
        await w.settle();
        final deleted = await _both(t, w);
        expect(deleted.$2, isNot(before.$2), reason: 'the table has one measure less');
        if (name != 'the oldest photo') expect(listEquals(deleted.$1, before.$1), isFalse, reason: 'it is seen');
        w.active.undo();
        await w.settle();
        final undone = await _both(t, w);
        expect((undone.$2, undone.$3), (before.$2, before.$3));
        // The view keeps what it went to when the photo was deleted, so a
        // comparison can be of another pair: the picture is of the one on the
        // screen, with nothing left over from before.
        final fresh = await _export(t, w, _data(w), ExportFormat.png, by: _fresh(w));
        expect(listEquals(undone.$1, fresh.bytes), isTrue, reason: 'as a new module draws it');
        if (mode == CompareMode.single) expect(listEquals(undone.$1, before.$1), isTrue);
        // What is compared now may be other than it was: the picks are kept.
        w.active.redo();
        await w.settle();
        expect((await _both(t, w)).$2, deleted.$2);
        w.active.undo();
        await w.settle();
        expect((await _both(t, w)).$1, undone.$1);
      });

      testWidgets('${mode.name}: $name deleted, taken back and deleted again while its export is made', (t) async {
        final w = await _open(t, mode);
        w.active.choosePhoto(picked, picks: true);
        await w.settle();
        final start = _data(w);
        final before = await _export(t, w, start, ExportFormat.png);
        // A comparison asks for a view twice: to tell which box it is, and with
        // its photos loaded.
        for (final at in [1, if (mode != CompareMode.single) 2]) {
          var views = 0;
          final during = await _export(
            t,
            w,
            start,
            ExportFormat.png,
            during: () async {
              if (++views != at) return;
              expect(delete(w), isTrue);
              await w.settle();
              w.active.undo();
              await w.settle();
              w.active.redo();
              await w.settle();
            },
          );
          expect(during.notice, before.notice);
          // Once its photos are loaded, the picture is the one asked for.
          if (mode == CompareMode.single || at == 2) expect(listEquals(during.bytes, before.bytes), isTrue);
          w.active.undo();
          await w.settle();
          w.active.choosePhoto(picked, picks: true);
          await w.settle();
        }
        expect((await _export(t, w, _data(w), ExportFormat.png)).notice, before.notice);
      });
    }
  }
}
