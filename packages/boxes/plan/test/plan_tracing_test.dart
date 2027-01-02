// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The picture of a tracing image: how it is loaded, drawn and freed.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_image_loader.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'plan_image_support.dart';
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

/// Holds the next read until it is told, and can fail it.
final class _SlowStore extends FakeStore {
  _SlowStore({super.cache});

  Completer<void>? readGate;
  Object? failure;
  int reads = 0;
  bool get isHeard => hasListeners;

  @override
  Future<Uint8List?> read(String fileName) async {
    reads++;
    await readGate?.future;
    if (failure case final failure?) throw failure;
    return super.read(fileName);
  }
}

extension on PlanImageLoader {
  Future<void> until(PlanImageState wanted) async {
    for (var i = 0; state != wanted && i < 400; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(state, wanted);
  }

  /// Until [store] was read [times] times.
  Future<void> untilRead(_SlowStore store, int times) async {
    for (var i = 0; store.reads < times && i < 400; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(store.reads, times);
  }

  void open(Map<String, Object?>? image, AttachmentStore? store) =>
      show(image == null ? null : planOf(more: {'image': image}).image!, store);
}

void main() {
  late Directory cache;
  late _SlowStore store;
  late DecodedImages images;
  setUp(() {
    cache = Directory.systemTemp.createTempSync('noted_plan_cache');
    store = _SlowStore(cache: cache);
    images = DecodedImages();
  });
  tearDown(() => cache.deleteSync(recursive: true));

  final bytes = pngOf(40, 30);
  Map<String, Object?> file(Uint8List bytes, {bool embedded = false}) => tracingOf(bytes, embedded: embedded);

  group('a load', () {
    late PlanImageLoader loader;
    setUp(() => loader = PlanImageLoader());

    /// Frees the loader; nothing is left then.
    void end() {
      loader.dispose();
      expect(images.alive, isEmpty);
    }

    test('shows the picture of a folder file and of an embedded one', () async {
      store.folder[fileNameOf(bytes)] = bytes;
      loader.open(file(bytes), store);
      expect((loader.state, loader.picture), (PlanImageState.loading, null));
      await loader.until(PlanImageState.shown);
      expect((loader.picture!.width, loader.picture!.height), (40, 30));
      loader.open(tracingOf(pngOf(20, 20), embedded: true), null);
      expect(loader.picture, isNull);
      await loader.until(PlanImageState.shown);
      expect(loader.picture!.width, 20);
      expect(images.alive, hasLength(1));
      end();
    });

    test('is of the display copy, at most 1,600 pixels long', () async {
      final large = hugePng(4000, 1000);
      store.folder[fileNameOf(large)] = large;
      loader.open(file(large), store);
      await loader.until(PlanImageState.shown);
      expect((loader.picture!.width, loader.picture!.height), (1600, 400));
      expect(displayCopyFile(cache, contentHash(large)).existsSync(), isTrue);
      end();
    });

    test('of a huge picture ends at its header, before a pixel is decoded', () async {
      for (final huge in [hugePng(10001, 10000), hugePng(60000, 60000, isEmpty: true)]) {
        expect(huge.length, lessThan(100000));
        store.folder[fileNameOf(huge)] = huge;
        for (final embedded in [false, true]) {
          loader.open(file(huge, embedded: embedded), store);
          await loader.until(PlanImageState.broken);
        }
      }
      expect(images.made, 0);
      end();
    });

    test('of a copy in the cache that is another file checks that one too', () async {
      final copy = displayCopyFile(cache, contentHash(bytes));
      copy.parent.createSync(recursive: true);
      copy.writeAsBytesSync(hugePng(10001, 10000));
      store.folder[fileNameOf(bytes)] = bytes;
      loader.open(file(bytes), store);
      await loader.until(PlanImageState.broken);
      expect(images.made, 0);
      end();
    });

    test('of a copy in the cache that is not whole is made again from the original', () async {
      final copy = displayCopyFile(cache, contentHash(bytes));
      copy.parent.createSync(recursive: true);
      copy.writeAsStringSync('x');
      store.folder[fileNameOf(bytes)] = bytes;
      loader.open(file(bytes), store);
      await loader.until(PlanImageState.shown);
      expect(copy.lengthSync(), greaterThan(1));
      end();
    });

    test('takes the first frame of a GIF', () async {
      loader.open(tracingOf(movingGif(), embedded: true), null);
      await loader.until(PlanImageState.shown);
      expect((loader.picture!.width, loader.picture!.height), (4, 3));
      expect(await colorAt(loader.picture!, 1, 1), nearColor(red));
      end();
    });

    test('turns a photo as it says it is held', () async {
      loader.open(tracingOf(turnedJpeg(), embedded: true), null);
      await loader.until(PlanImageState.shown);
      expect((loader.picture!.width, loader.picture!.height), (8, 16));
      expect(await colorAt(loader.picture!, 4, 2), nearColor(const Color(0xFF000000)));
      expect(await colorAt(loader.picture!, 4, 13), nearColor(white));
      end();
    });

    test('goes by the bytes, not by the extension', () async {
      final wrong = fileOf(bytes, name: 'scan.jpg');
      store.folder[wrong['file']! as String] = bytes;
      loader.open({...tracing(), 'file': wrong}, store);
      await loader.until(PlanImageState.shown);
      end();
    });

    test('of a file that isn\'t a picture says it can\'t be shown', () async {
      loader.open(tracingOf(Uint8List.fromList('a text'.codeUnits), embedded: true), null);
      await loader.until(PlanImageState.broken);
      loader.open(tracingOf(Uint8List.sublistView(bytes, 0, 40), embedded: true), null);
      await loader.until(PlanImageState.broken);
      end();
    });

    test('of a name with a path, or a hash that is none, reads nothing', () async {
      for (final name in ['../${fileNameOf(bytes)}', r'..\x.png', '/etc/passwd', 'x.png', '']) {
        loader.open(tracing(file: {'file': name}), store);
        await loader.until(PlanImageState.broken);
      }
      for (final hash in ['../../x', '', 'AB' * 32, 'zz' * 32]) {
        loader.open(tracing(file: {'hash': hash}), store);
        await loader.until(PlanImageState.damaged);
      }
      expect(store.reads, 0);
      expect(cache.listSync(), isEmpty);
      // Neither a file nor data.
      loader.open(tracing(file: {'file': 5}), store);
      await loader.until(PlanImageState.broken);
      end();
    });

    test('of bytes with another hash says it is damaged', () async {
      store.folder['$noHash.png'] = Uint8List(1234);
      loader.open(tracing(), store);
      await loader.until(PlanImageState.damaged);
      loader.open({
        ...tracing(),
        'file': {...fileOf(bytes, embedded: true), 'hash': noHash},
      }, store);
      expect(loader.state, PlanImageState.loading);
      await loader.until(PlanImageState.damaged);
      expect(images.made, 0);
      end();
    });

    test('is tried again when the file comes, and after a read that failed', () async {
      loader.open(file(bytes), store);
      await loader.until(PlanImageState.missing);
      store.arrive('other.png', bytes);
      await loader.until(PlanImageState.missing);
      store.failure = StateError('busy');
      store.arrive(fileNameOf(bytes), bytes);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(loader.state, PlanImageState.missing);
      store
        ..failure = null
        ..notifyListeners();
      await loader.until(PlanImageState.shown);
      // For another file it is checked, and not decoded again.
      final reads = store.reads, made = images.made, picture = loader.picture;
      store.arrive('more.png', bytes);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((store.reads, images.made), (reads + 1, made));
      expect(loader.picture, same(picture));
      end();
    });

    test('is tried again for a file that came while it ran', () async {
      final gate = store.readGate = Completer();
      store.folder.clear();
      loader.open(file(bytes), store);
      await loader.untilRead(store, 1);
      store.notifyListeners();
      gate.complete();
      store.readGate = null;
      await loader.untilRead(store, 2);
      await loader.until(PlanImageState.missing);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(store.reads, 2);
      end();
    });

    test('says a damaged file is that, after it was set aside too', () async {
      store.folder['$noHash.png'] = Uint8List(1234);
      loader.open(tracing(), store);
      await loader.until(PlanImageState.damaged);
      store.folder.clear();
      final reads = store.reads;
      store.notifyListeners();
      await loader.untilRead(store, reads + 1);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((store.reads, loader.state), (reads + 1, PlanImageState.damaged));
      end();
    });

    group('with its copy in the cache', () {
      late String name;
      setUp(() async {
        name = fileNameOf(bytes);
        store.folder[name] = bytes;
        final first = PlanImageLoader()..open(file(bytes), store);
        await first.until(PlanImageState.shown);
        first.dispose();
        expect(displayCopyFile(cache, contentHash(bytes)).existsSync(), isTrue);
      });

      test('says that the file is missing or damaged when it is', () async {
        store.folder.clear();
        loader.open(file(bytes), store);
        await loader.until(PlanImageState.missing);
        loader.open(null, store);
        store.folder[name] = Uint8List(bytes.length);
        loader.open(file(bytes), store);
        await loader.until(PlanImageState.damaged);
        end();
      });

      test('notices while it shows that the file goes, comes back and is damaged', () async {
        loader.open(file(bytes), store);
        await loader.until(PlanImageState.shown);
        store.folder.clear();
        store.notifyListeners();
        await loader.until(PlanImageState.missing);
        expect((loader.picture, images.alive.length), (null, 0));
        store.arrive(name, bytes);
        await loader.until(PlanImageState.shown);
        expect(images.alive, hasLength(1));
        store.arrive(name, Uint8List(bytes.length));
        await loader.until(PlanImageState.damaged);
        expect((loader.picture, images.alive.length), (null, 0));
        end();
      });

      test('notices a change that came while it checked another', () async {
        loader.open(file(bytes), store);
        await loader.until(PlanImageState.shown);
        final gates = [Completer<void>(), Completer<void>()];
        store.readGate = gates[0];
        store.arrive('more.png', bytes);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        store
          ..notifyListeners()
          ..readGate = gates[1];
        gates[0].complete();
        await Future<void>.delayed(const Duration(milliseconds: 5));
        store.folder.clear();
        gates[1].complete();
        await loader.until(PlanImageState.missing);
        end();
      });

      test('keeps the picture while its file is there and can\'t be read for a moment', () async {
        loader.open(file(bytes), store);
        await loader.until(PlanImageState.shown);
        final picture = loader.picture;
        store
          ..failure = const FileSystemException('in use')
          ..notifyListeners();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(loader.state, PlanImageState.shown);
        expect(loader.picture, same(picture));
        // It looks again by itself: nothing tells that a file can be read again.
        final reads = store.reads;
        store.failure = null;
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect((loader.state, store.reads), (PlanImageState.shown, reads + 1));
        expect(loader.picture, same(picture));
        // One that stays that way isn't here, and never damaged.
        store
          ..failure = const FileSystemException('in use')
          ..notifyListeners();
        await loader.until(PlanImageState.missing);
        store
          ..failure = null
          ..notifyListeners();
        await loader.until(PlanImageState.shown);
        end();
      });

      test('is tried again by itself when its file can\'t be read at first', () async {
        store.failure = const FileSystemException('in use');
        loader.open(file(bytes), store);
        await loader.until(PlanImageState.missing);
        store.failure = null;
        await loader.until(PlanImageState.shown);
        end();
      });

      test('notices that the file goes while it loads', () async {
        final gate = store.readGate = Completer();
        cache.listSync().forEach((entry) => entry.deleteSync(recursive: true));
        final said = <PlanImageState>[];
        loader
          ..addListener(() => said.add(loader.state))
          ..open(file(bytes), store);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        store.notifyListeners();
        gate.complete();
        store.readGate = null;
        await Future<void>.delayed(Duration.zero);
        store.folder.clear();
        await loader.until(PlanImageState.missing);
        expect(said, [PlanImageState.shown, PlanImageState.missing]);
        end();
      });

      test('is checked in another store too', () async {
        loader.open(file(bytes), store);
        await loader.until(PlanImageState.shown);
        loader.open(file(bytes), FakeStore(cache: cache));
        await loader.until(PlanImageState.missing);
        end();
      });
    });

    test('that isn\'t wanted any more brings nothing, and its picture is freed', () async {
      store.folder[fileNameOf(bytes)] = bytes;
      for (final ends in [() => loader.open(null, store), () => loader.dispose()]) {
        final gate = store.readGate = Completer();
        loader.open(file(bytes), store);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        ends();
        // Past the cache, which would answer at once.
        images.made = 0;
        gate.complete();
        for (var i = 0; i < 400 && images.made < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(images.made, greaterThan(0));
        expect((loader.picture, images.alive.length), (null, 0));
        cache.listSync().forEach((entry) => entry.deleteSync(recursive: true));
      }
      expect(store.isHeard, isFalse);
    });

    test('runs once for a file, and hashes embedded bytes once, whatever else changes', () async {
      final data = planOf(more: {'image': tracingOf(bytes, embedded: true)});
      PlanImageLoader.refs = 0;
      loader.show(data.image, null);
      await loader.until(PlanImageState.shown);
      final picture = loader.picture, made = images.made;
      // The same after an edit, and after the page is read again.
      final turned = (edit(data).changeImage(angle: 9) as PlanChanged).data;
      for (final next in [turned, reread(turned)]) {
        expect(next.image!.file, isNot(same(data.image!.file)));
        loader.show(next.image, null);
        expect(loader.picture, same(picture));
      }
      expect((PlanImageLoader.refs, images.made), (1, made));
      end();
    });
  });

  group('the box', () {
    late PlanWorld w;
    final plan = planOf(
      more: {
        'image': tracingOf(bytes, more: {'opacity': 1}),
      },
    );

    Future<PlanWorld> open(WidgetTester t, PlanData data, {bool has = true}) async {
      if (has) store.folder[fileNameOf(bytes)] = bytes;
      w = PlanWorld(t, data, store: store);
      await w.pump(field: false);
      await loadFiles(t);
      return w;
    }

    /// The color of the drawing at a place in the plan.
    Future<Color> seen(WidgetTester t, num x, num y) async {
      final boundary = t.renderObject<RenderRepaintBoundary>(
        find.ancestor(of: w.surface, matching: find.byType(RepaintBoundary)).first,
      );
      final at = w.viewport.toScreen(PlanPoint(x.toDouble(), y.toDouble()));
      return (await t.runAsync(() async {
        final image = await boundary.toImage();
        final color = await colorAt(image, at.dx, at.dy);
        image.dispose();
        return color;
      }))!;
    }

    testWidgets('draws it right and down from its place, on the page and in Focus view', (t) async {
      await open(t, plan);
      for (var i = 0; i < 2; i++) {
        expect(await seen(t, 1.13, 2.43), nearColor(red));
        expect(await seen(t, 3.13, 2.43), nearColor(green));
        expect(await seen(t, 3.13, 0.63), nearColor(blue));
        expect(await seen(t, 1.13, 0.63), nearColor(white));
        if (i == 0) await w.enter();
      }
      expect(images.alive, hasLength(1));
    });

    testWidgets('draws it turned counter-clockwise about its corner', (t) async {
      await open(
        t,
        planOf(
          more: {
            'image': tracingOf(bytes, more: {'opacity': 1, 'angle': 90}),
          },
        ),
      );
      // What was to the right is above now, and what was below is to the right.
      expect(await seen(t, 0.6, 4), nearColor(red));
      expect(await seen(t, 0.6, 6), nearColor(green));
      expect(await seen(t, 2.4, 6), nearColor(blue));
      expect(await seen(t, 2.4, 4), nearColor(white));
    });

    testWidgets('draws it at its opacity, under the grid and the walls', (t) async {
      final black = pngOf(40, 30, (_, _) => const Color(0xFF000000));
      store.folder[fileNameOf(black)] = black;
      await open(
        t,
        planOf(
          walls: [wall('w', 0, 1.5, 4, 1.5)],
          more: {
            'image': tracingOf(black, more: {'opacity': 0.5}),
          },
        ),
      );
      final half = await seen(t, 0.51, 0.51);
      expect(half, nearColor(const Color(0xFF808080)));
      await w.enter();
      final look = w.state.frame!.look, on = await seen(t, 0.51, 2.51);
      expect(on, nearColor(Color.lerp(look.background, const Color(0xFF000000), 0.5)!));
      expect(await seen(t, 1, 1.5), nearColor(look.text));
      // The painter's order: a line of the grid isn't as dark as what is beside.
      final grid = w.viewport.toScreen(const PlanPoint(1, 2));
      final line = w.viewport.toPlan(Offset(grid.dx, grid.dy + 3));
      expect(await seen(t, line.x, line.y), isNot(nearColor(on, 6)));
    });

    testWidgets('has nothing of a hidden one, and frees it', (t) async {
      await open(t, plan);
      expect(images.alive, hasLength(1));
      expect(w.state.frame!.scene.content, const Rect.fromLTRB(0, 0, 4, 3));
      w.outside((edit(plan).showImage(visible: false) as PlanChanged).data);
      await loadFiles(t);
      expect(images.alive, isEmpty);
      expect(w.state.frame!.scene.content, isNull);
      expect(find.text('The tracing image doesn\'t show.'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Tracing image, hidden')), findsOneWidget);
      w.outside(plan);
      await loadFiles(t);
      expect(images.alive, hasLength(1));
    });

    testWidgets('frees it with the box, another image, and its module', (t) async {
      final other = pngOf(10, 10);
      store.folder[fileNameOf(other)] = other;
      await open(t, plan);
      w.outside(planOf(more: {'image': tracingOf(other)}));
      await loadFiles(t);
      expect(images.alive.single.width, 10);
      w.outside(planOf());
      await loadFiles(t);
      expect(images.alive, isEmpty);
      for (final goes in <FutureOr<void> Function()>[
        () => w.c.applyExternal(w.c.page.removeNode(w.id), save: false),
        () => w.c.disallowedTypes = {w.module.codec.typeId},
        () => PlanWorld(t, PlanData.empty(), pageId: 'q').pump(field: false),
      ]) {
        await open(t, plan);
        expect(images.alive, hasLength(1));
        await goes();
        await loadFiles(t);
        expect(images.alive, isEmpty);
        await t.pumpWidget(const SizedBox());
      }
    });

    for (final (name, words, prepare) in [
      ('missing', 'The tracing image isn\'t here yet', () {}),
      ('damaged', 'The tracing image is damaged', () => store.folder[fileNameOf(bytes)] = Uint8List(bytes.length)),
      (
        'broken',
        'The tracing image can\'t be shown',
        () {
          final copy = displayCopyFile(cache, contentHash(bytes));
          copy.parent.createSync(recursive: true);
          copy.writeAsBytesSync(hugePng(10001, 10000));
          store.folder[fileNameOf(bytes)] = bytes;
        },
      ),
    ]) {
      testWidgets('says that one is $name, and the drawing goes on', (t) async {
        prepare();
        await open(t, plan, has: false);
        final surface = find.bySemanticsLabel(RegExp('Tracing image\\. $words'));
        expect(surface, findsOneWidget);
        expect(t.takeException(), isNull);
        await w.enter();
        expect(w.plan.addWall(const PlanPoint(0, 0), const PlanPoint(1, 0)), isTrue);
        await w.settle();
        expect(images.alive, isEmpty);
        // It fills in by itself.
        if (name != 'missing') return;
        store.arrive(fileNameOf(bytes), bytes);
        await loadFiles(t);
        expect(await seen(t, 1.13, 2.43), nearColor(red));
        expect(surface, findsNothing);
      });
    }

    testWidgets('shows any image a file can hold without an error', (t) async {
      Object? deep = 1;
      for (var i = 0; i < 80; i++) {
        deep = {'x': deep};
      }
      for (final image in <Map<String, Object?>>[
        {},
        tracing(more: {'metersPerPixel': 1e308}),
        tracing(more: {'metersPerPixel': 1e-300}),
        tracing(
          more: {
            'at': [1e300, 0],
          },
        ),
        tracing(
          more: {
            'at': [99999, 99999],
            'angle': 1e300,
            'opacity': 0,
          },
        ),
        tracing(more: {'width': 100000000, 'height': 1}),
        tracing(more: {'later': deep}),
        tracing(file: {'data': '!' * 1000}),
        tracing(file: {'data': 5}),
        tracing(file: {'name': '../../secret', 'file': '../secret.png'}),
      ]) {
        final plain = w = PlanWorld(t, PlanData.empty(), store: store);
        await plain.pump(field: false);
        plain.outside(PlanData.read({'v': 1, 'image': image}));
        await loadFiles(t);
        expect(t.takeException(), isNull);
        await plain.enter();
        await loadFiles(t);
        expect(t.takeException(), isNull);
        plain.plan.fit();
        await plain.settle();
        expect(t.takeException(), isNull, reason: '$image');
        await t.pumpWidget(const SizedBox());
      }
      // JSON holds it, and a page can't.
      await pumpView(t, PlanData.read({'v': 1, 'image': tracing(more: {'metersPerPixel': 1e999})}));
      expect(t.takeException(), isNull);
      expect(find.text('The tracing image can\'t be read.'), findsOneWidget);
    });
  });
}
