// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The tracing image in an export, and its file kept another way.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_painter.dart';
import 'package:noted_box_plan/src/ui/plan_picture.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'plan_image_support.dart';
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

PlanData _plan(Object? image, {List<String> hidden = const [], List<Object?> symbols = const []}) => planOf(
  walls: rectangle(0, 0, 4, 3),
  symbols: symbols,
  more: {
    'scaled': true,
    'image': image,
    'layers': {
      for (final layer in hidden) layer: {'visible': false},
    },
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = pngOf(40, 30), png = Uint8List.fromList([1, 2, 3]);
  late Directory cache;
  late PageFolderFakeStore store;
  late DecodedImages images;
  late PlanModule module;
  setUp(() {
    cache = Directory.systemTemp.createTempSync('noted_plan_cache');
    store = PageFolderFakeStore(cache: cache)..folder[fileNameOf(bytes)] = bytes;
    images = DecodedImages();
    module = PlanModule();
  });
  tearDown(() => cache.deleteSync(recursive: true));

  Future<ExportedFile?> export(PlanData data, FutureOr<Uint8List?> Function() render, {bool files = true}) =>
      module.hostExport(
        data,
        ExportFormat.png,
        ExportContext(
          size: newPlanBoxSize,
          attachments: files ? store : null,
          viewRenderer: () async => await render(),
        ),
      );

  Future<String?> notice(PlanData data, {bool files = true}) async =>
      (await export(data, () => png, files: files))!.notice;

  group('an export', () {
    for (final embedded in [false, true]) {
      test('has the picture before the view is made, and frees it after (embedded: $embedded)', () async {
        final data = _plan(tracingOf(bytes, embedded: embedded));
        ui.Image? seen;
        final file = await export(data, () {
          seen = module.exported[data.image!];
          expect(seen!.debugDisposed, isFalse);
          return png;
        });
        expect((seen!.width, seen!.height), (40, 30));
        expect((file!.notice, module.exported.length, images.alive.length), (null, 0, 0));
      });
    }

    test('frees the picture when the view fails or there is none', () async {
      final data = _plan(tracingOf(bytes));
      await expectLater(export(data, () => throw StateError('x')), throwsStateError);
      expect((module.exported.length, images.alive.length), (0, 0));
      expect(await export(data, () => null), isNull);
      expect((module.exported.length, images.alive.length), (0, 0));
      expect(images.made, greaterThan(0));
    });

    test('shares one picture with another of the same image, until the last is done', () async {
      final data = _plan(tracingOf(bytes));
      final gates = [Completer<Uint8List?>(), Completer<Uint8List?>()], drawn = <ui.Image?>[];
      final files = [
        for (final gate in gates)
          export(data, () {
            drawn.add(module.exported[data.image!]);
            return gate.future;
          }),
      ];
      while (drawn.length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(drawn[1], same(drawn[0]));
      expect((module.exported.length, images.alive.length), (1, 1));
      gates[0].complete(png);
      await files[0];
      expect((drawn[0]!.debugDisposed, module.exported.length), (false, 1));
      gates[1].complete(png);
      await files[1];
      expect((drawn[0]!.debugDisposed, module.exported.length, images.alive.length), (true, 0, 0));
    });

    for (final (name, change) in <(String, void Function())>[
      ('is there', () {}),
      ('went', () => store.folder.clear()),
      ('was damaged', () => store.folder[fileNameOf(bytes)] = Uint8List(bytes.length)),
    ]) {
      test('checks its own file, which $name, before it shares the picture of another', () async {
        final data = _plan(tracingOf(bytes)), gate = Completer<Uint8List?>(), isDrawing = Completer<void>();
        final first = export(data, () {
          isDrawing.complete();
          return gate.future;
        });
        await isDrawing.future;
        final made = images.made, held = module.exported[data.image!]!;
        change();
        expect(await notice(data), name == 'is there' ? null : 'The tracing image isn\'t there.');
        expect((images.made, held.debugDisposed), (made, false), reason: 'it is decoded once, and still the first\'s');
        gate.complete(png);
        expect((await first)!.notice, isNull);
        expect((held.debugDisposed, module.exported.length, images.alive.length), (true, 0, 0));
      });
    }

    test('of an image that isn\'t there, or can\'t be shown, says so', () async {
      const words = 'The tracing image isn\'t there.';
      expect(await notice(_plan(tracingOf(bytes)), files: false), words);
      expect(await notice(_plan(tracingOf(bytes, embedded: true)), files: false), isNull);
      store.folder[fileNameOf(bytes)] = pngOf(2, 2);
      expect(await notice(_plan(tracingOf(bytes))), words);
      store.folder.clear();
      expect(await notice(_plan(tracingOf(bytes))), words);
      expect(
        await notice(
          _plan(tracingOf(bytes), hidden: ['electrical'], symbols: [symbol('l', 'light', 'electrical', 1, 1)]),
        ),
        'Hidden layer left out: electrical; the tracing image isn\'t there.',
      );
      expect(images.alive, isEmpty);
    });

    for (final (name, now) in [('went', null), ('was damaged', Uint8List(bytes.length))]) {
      test('of an image whose file $name says so, with its copy in the cache', () async {
        expect(await notice(_plan(tracingOf(bytes))), isNull);
        store.folder.clear();
        if (now != null) store.folder[fileNameOf(bytes)] = now;
        expect(await notice(_plan(tracingOf(bytes))), 'The tracing image isn\'t there.');
        expect(images.alive, isEmpty);
      });
    }

    test('logs no file name when the copy can\'t be cached', () async {
      final logged = <String>[], print = debugPrint;
      debugPrint = (text, {wrapWidth}) => logged.add('$text');
      addTearDown(() => debugPrint = print);
      // A file where the folder of the copies would be.
      File('${cache.path}/images').writeAsStringSync('');
      final large = pngOf(1700, 10);
      store.folder[fileNameOf(large, 'secret.png')] = large;
      final file = fileOf(large, name: 'secret.png');
      expect(await notice(_plan({...tracingOf(large), 'file': file})), isNull);
      expect(logged.join(), contains('failed'));
      expect(logged.join(), isNot(contains('secret')));
    });

    test('of a hidden image names it, and doesn\'t load it', () async {
      final hidden = tracingOf(bytes, more: {'visible': false});
      expect(await notice(_plan(hidden)), 'Hidden tracing image left out.');
      expect(
        await notice(_plan(hidden, hidden: ['electrical'], symbols: [symbol('l', 'light', 'electrical', 1, 1)])),
        'Hidden layers left out: electrical, tracing image.',
      );
      expect(images.made, 0);
    });

    testWidgets('is framed the same with the image missing, and keeps its picture while it is drawn', (t) async {
      final data = _plan({
        ...tracingOf(bytes),
        'at': [-3, 5],
      });
      PlanPainter painter() => t.widget<CustomPaint>(find.byKey(planPictureKey)).painter! as PlanPainter;
      await pumpPicture(t, data, module: module);
      expect(painter().picture, isNull);
      expect(t.takeException(), isNull);
      final view = painter().frame.viewport;

      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => module.exported.hold(data.image!, store));
      await pumpPicture(t, data, module: module);
      expect((painter().frame.viewport.scale, painter().frame.viewport.center), (view.scale, view.center));
      final picture = painter().picture!;
      // The export is over before the view is gone.
      module.exported.release(data.image!);
      expect((picture.debugDisposed, images.alive.length), (false, 1));
      await t.pumpWidget(const SizedBox());
      expect((picture.debugDisposed, images.alive.length), (true, 0));
    });
  });

  group('its file', () {
    Future<PlanData?> convert(PlanData data, AttachmentStorage to, [List<String>? over]) =>
        module.convertAttachments(data, to, store, over ?? []);

    test('is embedded and moved to the folder, with nothing else changed, though locked', () async {
      final json = tracingOf(bytes, more: {'locked': true, 'later': 1});
      final data = _plan(json);
      final embedded = (await convert(data, AttachmentStorage.embedded))!;
      expect(embedded.image!.file, fileOf(bytes, embedded: true));
      expect({...embedded.image!.json, 'file': null}, {...data.image!.json, 'file': null});
      expect({...embedded.json, 'image': null}, {...data.json, 'image': null});
      expect(await convert(embedded, AttachmentStorage.embedded), isNull);

      store.folder.clear();
      final moved = (await convert(embedded, AttachmentStorage.folder))!;
      expect(moved.json, data.json);
      expect(store.folder[fileNameOf(bytes)], bytes);
      expect(await convert(moved, AttachmentStorage.folder), isNull);
    });

    test('stays as it is when it is missing, too large, unreadable or not there', () async {
      final over = <String>[];
      expect(
        await convert(
          _plan({
            ...tracingOf(bytes),
            'file': {...fileOf(bytes), 'size': 1 << 40},
          }),
          AttachmentStorage.embedded,
          over,
        ),
        isNull,
      );
      expect(over, ['scan.png']);
      store.folder.clear();
      for (final data in [
        _plan(tracingOf(bytes)),
        _plan({'file': 'x'}),
        planOf(),
        const PlanCodec().decode({
          'v': 1,
          'units': 'metric',
          'image': {...tracingOf(bytes, embedded: true), 'x': double.infinity},
        }, 1),
      ]) {
        expect(await convert(data, AttachmentStorage.embedded), isNull);
        expect(await convert(data, AttachmentStorage.folder), isNull);
      }
      expect(store.puts, 0);
    });

    test('that can\'t be stored keeps the embedded copy', () async {
      store.corruptOnPut = true;
      final data = _plan(tracingOf(bytes, embedded: true));
      PlanData? moved;
      try {
        moved = await convert(data, AttachmentStorage.folder);
      } on FileSystemException {
        // The host keeps the box as it is.
      }
      expect(moved, isNull);
    });
  });
}
