// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Adding, moving and scaling the tracing image.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_details.dart' show planDetailsKey;
import 'package:noted_box_plan/src/ui/plan_hits.dart' show PlanAim;
import 'package:noted_box_plan/src/ui/plan_image_loader.dart';
import 'package:noted_box_plan/src/ui/plan_preview.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'plan_image_support.dart';
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

/// Four by three meters of walls.
PlanData _walls({Map<String, Object?>? image}) => planOf(walls: rectangle(0, 0, 4, 3), more: {'image': ?image});

void main() {
  late Directory cache;
  late PageFolderFakeStore store;
  late DecodedImages images;
  late PlanWorld w;
  setUp(() {
    cache = Directory.systemTemp.createTempSync('noted_plan_cache');
    store = PageFolderFakeStore(cache: cache);
    images = DecodedImages();
  });
  tearDown(() => cache.deleteSync(recursive: true));

  final bytes = pngOf(40, 30);

  Future<void> open(WidgetTester t, PlanData data, {bool details = false, bool files = true}) async {
    store.folder[fileNameOf(bytes)] = bytes;
    w = PlanWorld(t, data, details: details, store: files ? store : null);
    await w.pump(field: false);
    await w.enter();
    await loadFiles(t);
  }

  Command command(String id) => w.canvas.currentState!.commands[id]!;

  /// Lets an image be read and stored.
  Future<void> added(WidgetTester t) async {
    for (var i = 0; i < 400 && (w.module.active.plan?.isAddingImage ?? false); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump();
    }
    await loadFiles(t);
  }

  Future<void> run(WidgetTester t, String id) async {
    expect(command(id).enabled, isTrue, reason: id);
    command(id).run();
    await added(t);
  }

  PlanImage image() => w.saved.image!;

  group('adding one', () {
    testWidgets('puts it in the middle of the view, unlocked, as one undo step', (t) async {
      final said = announced(t);
      store.folder.clear();
      store.toPick = [IncomingFile('scan.PNG', bytes)];
      await open(t, _walls());
      final semantics = t.ensureSemantics();
      w.state.view.panBy(const Offset(120, 40));
      await w.settle();
      expect(w.status, 'Unscaled');
      await run(t, PlanCommandIds.addImage);

      expect(image().file, {...fileOf(bytes), 'name': 'scan.PNG'});
      expect((image().width, image().height, image().isLocked, image().isVisible), (40, 30, false, true));
      final view = w.viewport.size;
      final on = w.viewport.screenRect(
        Rect.fromPoints(
          Offset(image().corners[0].x, image().corners[0].y),
          Offset(image().corners[2].x, image().corners[2].y),
        ),
      );
      expect(on.center, offsetMoreOrLessEquals(view.center(Offset.zero), epsilon: 0.2));
      expect(
        on.width / view.width > on.height / view.height ? on.width / view.width : on.height / view.height,
        near(0.8, 1e-3),
      );
      expect(w.status, 'Set the scale from a known length');
      expect(said, contains('Image added'));
      expect(images.alive, hasLength(1));

      w.plan.undo();
      await loadFiles(t);
      expect((w.saved.hasImage, images.alive.length, w.status), (false, 0, 'Unscaled'));
      w.plan.redo();
      await loadFiles(t);
      expect(image().file['hash'], fileOf(bytes)['hash']);
      expect(images.alive, hasLength(1));
      // The name goes nowhere but into the file.
      expect(
        [...said, w.status, w.state.frame!.scene.summary, const PlanCodec().snapshotText(w.saved)].join(),
        isNot(contains('scan')),
      );
      semantics.dispose();
      expect(command(PlanCommandIds.addImage).enabled, isFalse);
    });

    testWidgets('embeds it where the page does', (t) async {
      store
        ..storage = AttachmentStorage.embedded
        ..toPick = [IncomingFile('scan.png', bytes)];
      await open(t, _walls());
      await run(t, PlanCommandIds.addImage);
      expect(image().file, fileOf(bytes, embedded: true));
      expect(images.alive, hasLength(1));
    });

    testWidgets('takes the first of several files, and says so', (t) async {
      store.toPick = [IncomingFile('a.png', bytes), IncomingFile('b.png', pngOf(5, 5))];
      await open(t, _walls());
      await run(t, PlanCommandIds.addImage);
      expect((image().width, store.puts), (40, 1));
      expect(w.plan.notice!.text, 'A plan has one tracing image: the first of the 2 files.');
    });

    testWidgets('of no file does nothing', (t) async {
      await open(t, _walls());
      await run(t, PlanCommandIds.addImage);
      expect((w.saved.hasImage, w.plan.notice, w.c.canUndo), (false, null, false));
    });

    for (final (name, file, words) in [
      ('too large a picture', hugePng(10001, 10000), 'This image has more than 100 megapixels. Use a smaller one.'),
      ('a text', Uint8List.fromList('no image'.codeUnits), 'This file isn\'t an image that can be shown.'),
      ('half a picture', Uint8List.sublistView(bytes, 0, 50), 'This file isn\'t an image that can be shown.'),
    ]) {
      testWidgets('refuses $name before it is decoded or stored', (t) async {
        store.toPick = [IncomingFile('x.png', file)];
        await open(t, _walls());
        await run(t, PlanCommandIds.addImage);
        expect((w.plan.notice!.text, w.plan.notice!.isProblem), (words, true));
        expect((store.puts, w.saved.hasImage, images.made), (0, false, 0));
        expect(w.plan.isAddingImage, isFalse);
      });
    }

    testWidgets('that can\'t be stored is said, without its name', (t) async {
      store
        ..failPut = true
        ..toPick = [IncomingFile('secret.png', bytes)];
      final logged = <String>[], print = debugPrint;
      debugPrint = (text, {wrapWidth}) => logged.add('$text');
      await open(t, _walls());
      await run(t, PlanCommandIds.addImage);
      debugPrint = print;
      expect(w.plan.notice!.text, 'The image couldn\'t be added.');
      expect(logged, contains('Noted: adding a tracing image failed: FileSystemException'));
      expect(logged.join(), isNot(contains('secret')));
      expect((w.saved.hasImage, w.plan.isAddingImage), (false, false));
    });

    testWidgets('is asked for once at a time, and not where the page has no files', (t) async {
      final gate = store.pickGate = Completer();
      store.toPick = [IncomingFile('scan.png', bytes)];
      await open(t, _walls());
      command(PlanCommandIds.addImage).run();
      await w.settle();
      expect(w.plan.isAddingImage, isTrue);
      unawaited(w.plan.addImage());
      gate.complete();
      await added(t);
      expect((store.picks, store.puts), (1, 1));
      await t.pumpWidget(const SizedBox());

      await open(t, _walls(), details: true, files: false);
      expect(command(PlanCommandIds.addImage).enabled, isFalse);
      w.plan.showDetailsTab(PlanDetailsTab.plan);
      await w.settle();
      expect(find.text('This page keeps no files, so no image can be added.'), findsOneWidget);
      expect(t.widget<PlanDetailButton>(find.widgetWithText(PlanDetailButton, 'Add image')).onPressed, isNull);
      await w.plan.addImage();
      expect(w.saved.hasImage, isFalse);
    });

    // What can happen to the box while the user picks, and after the picture is
    // read and stored.
    final changes = <String, (void Function(), String?)>{
      'Focus view was left': (() => w.c.leaveFocusView(w.id), null),
      'the box is gone': (() => w.c.applyExternal(w.c.page.removeNode(w.id), save: false), null),
      'the page is read-only': (() => w.c.readOnly = true, null),
      'the plan changed': (
        () => w.outside(planOf(walls: rectangle(0, 0, 5, 3))),
        'The plan changed, so the image wasn\'t added.',
      ),
    };
    changes.forEach((what, change) {
      for (final stage in ['picked', 'read', 'stored']) {
        testWidgets('changes nothing when $what before it is $stage', (t) async {
          store.toPick = [IncomingFile('scan.png', bytes)];
          await open(t, _walls());
          final gate = Completer<void>();
          if (stage == 'picked') store.pickGate = gate;
          if (stage == 'stored') store.putGate = gate;
          final count = images.alive.length;
          if (stage == 'read') {
            // At the first pixel.
            final create = ui.Image.onCreate!;
            ui.Image.onCreate = (image) {
              create(image);
              ui.Image.onCreate = create;
              change.$1();
            };
          }
          final plan = w.plan;
          command(PlanCommandIds.addImage).run();
          for (var i = 0; i < 40; i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
            await t.pump();
          }
          if (stage != 'read') {
            expect(plan.isAddingImage, isTrue);
            change.$1();
            gate.complete();
          }
          for (var i = 0; i < 40; i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
            await t.pump();
          }
          expect(store.puts, stage == 'stored' ? 1 : 0);
          expect(plan.isAddingImage, isFalse);
          final record = w.record;
          if (record != null) expect(w.saved.hasImage, isFalse);
          // Nor does the page take it and the plan on the screen show it.
          expect(plan.data.hasImage, isFalse);
          expect((w.c.canUndo, images.alive.length), (false, count));
          if (change.$2 case final words?) expect(plan.notice!.text, words);
        });
      }
    });
  });

  group('replacing it', () {
    testWidgets('keeps its place, width and look, and shows it', (t) async {
      final other = pngOf(20, 30);
      store.toPick = [IncomingFile('b.png', other)];
      await open(t, _walls(image: tracingOf(bytes, more: {'visible': false, 'opacity': 0.7, 'angle': 10})));
      expect(images.alive, isEmpty);
      await run(t, PlanCommandIds.replaceImage);
      expect(image().file, fileOf(other, name: 'b.png'));
      expect((image().width, image().height, image().at, image().isVisible), (20, 30, const PlanPoint(0, 3), true));
      expect((image().metersPerPixel, image().opacity, image().angle), (0.01 * 400 / 20, 0.7, 10));
      expect(images.alive.single.width, 20);
    });

    testWidgets('asks to unlock it first, before a file is picked', (t) async {
      final gate = store.pickGate = Completer();
      await open(t, _walls(image: tracingOf(bytes, more: {'locked': true})));
      unawaited(w.plan.replaceImage());
      await w.settle();
      expect(w.plan.isAddingImage, isFalse);
      expect((w.plan.notice!.text, w.plan.notice!.actionLabel), ('The tracing image is locked.', 'Unlock'));
      await t.tap(find.text('Unlock'));
      await w.settle();
      expect(image().isLocked, isFalse);
      gate.complete();
    });
  });

  group('the Move image tool', () {
    Future<void> openTool(WidgetTester t, [Map<String, Object?> more = const {}]) async {
      await open(t, _walls(image: tracingOf(bytes, more: more)));
      w.plan.setTool(PlanTool.moveImage);
      await w.settle();
      expect((w.plan.tool, w.plan.toolInUse), (PlanTool.moveImage, 'Move image'));
    }

    testWidgets('drags the image and no wall, without snapping, as one step', (t) async {
      await openTool(t);
      final walls = w.saved.json['walls'];
      // On a wall, which another tool would take.
      final press = await t.startGesture(w.place(const PlanPoint(2, 0)), kind: PointerDeviceKind.mouse);
      await press.moveBy(const Offset(30, 0));
      await press.moveTo(w.place(const PlanPoint(3.0123, 1.0456)));
      await w.settle();
      expect(w.plan.input.preview, isA<ImagePreview>());
      expect(image().at, const PlanPoint(0, 3), reason: 'nothing is written yet');
      await press.up();
      await w.settle();
      expect(image().at.x, near(1.0123, 0.001));
      expect(image().at.y, near(4.0456, 0.001));
      expect(w.saved.json['walls'], walls);
      expect(w.plan.selection.isEmpty, isTrue);
      w.plan.undo();
      expect((image().at, w.c.canUndo), (const PlanPoint(0, 3), false));
      // A click does nothing.
      await w.click(w.place(const PlanPoint(2, 2)));
      expect((w.c.canUndo, w.plan.tool), (false, PlanTool.moveImage));
    });

    testWidgets('moves it by the arrows of a held key in one step, and Escape cancels', (t) async {
      await openTool(t);
      await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      expect((w.plan.input.preview! as ImagePreview).shift.x, near(0.03));
      expect(image().at.x, 0);
      await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      expect(image().at, const PlanPoint(0.03, 3));
      await t.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await w.key(LogicalKeyboardKey.escape);
      await t.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      expect((image().at, w.plan.tool), (const PlanPoint(0.03, 3), PlanTool.moveImage));

      final press = await t.startGesture(w.middle, kind: PointerDeviceKind.mouse);
      await press.moveBy(const Offset(80, 30));
      await w.key(LogicalKeyboardKey.escape);
      expect(w.plan.input.preview, isNull);
      await press.up();
      await w.settle();
      expect(image().at, const PlanPoint(0.03, 3));
      w.plan.undo();
      expect((image().at.x, w.c.canUndo), (0, false));
      await w.key(LogicalKeyboardKey.escape);
      expect(w.plan.tool, PlanTool.select);
    });

    for (final (what, more, label) in [
      ('locked', {'locked': true}, 'Unlock'),
      ('hidden', {'visible': false}, 'Show'),
    ]) {
      testWidgets('doesn\'t move a $what one, and offers to change that', (t) async {
        await openTool(t, more);
        final press = await t.startGesture(w.middle, kind: PointerDeviceKind.mouse);
        await press.moveBy(const Offset(80, 30));
        await press.up();
        await w.settle();
        expect(image().at, const PlanPoint(0, 3));
        expect(w.plan.notice!.text, 'The tracing image is $what.');
        w.plan.dismissNotice();
        await w.key(LogicalKeyboardKey.arrowLeft);
        expect(image().at, const PlanPoint(0, 3));
        await t.tap(find.text(label));
        await w.settle();
        await w.key(LogicalKeyboardKey.arrowLeft);
        expect(image().at, const PlanPoint(-0.01, 3));
      });
    }

    testWidgets('ends with the image, and isn\'t there without one', (t) async {
      await openTool(t);
      w.outside(_walls());
      await w.settle();
      expect(w.plan.tool, PlanTool.select);
      w.plan.setTool(PlanTool.moveImage);
      expect(w.plan.tool, PlanTool.select);
    });
  });

  testWidgets('no click, marquee or Select all takes the image', (t) async {
    await open(t, planOf(more: {'image': tracingOf(bytes)}));
    await w.click(w.middle);
    await t.dragFrom(w.middle - const Offset(100, 100), const Offset(200, 200), kind: PointerDeviceKind.mouse);
    w.plan.selectAll();
    await w.settle();
    expect(w.plan.selection.isEmpty, isTrue);
    await w.key(LogicalKeyboardKey.delete);
    expect(w.saved.hasImage, isTrue);
  });

  group('the details', () {
    Future<void> openPanel(WidgetTester t, PlanData data) async {
      await open(t, data, details: true);
      w.plan.showDetailsTab(PlanDetailsTab.plan);
      await w.settle();
    }

    Future<void> press(WidgetTester t, String text) async {
      final button = find.widgetWithText(OutlinedButton, text);
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await added(t);
    }

    Future<void> type(WidgetTester t, String name, String text) async {
      final field = find.byKey(planFieldKey(name));
      await t.ensureVisible(field);
      await t.pumpAndSettle();
      await t.enterText(field, text);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
    }

    String shown(WidgetTester t, String name) => t.widget<TextField>(find.byKey(planFieldKey(name))).controller!.text;

    testWidgets('add, change and remove it', (t) async {
      store.toPick = [IncomingFile('scan.png', bytes)];
      await openPanel(t, _walls());
      await press(t, 'Add image');
      expect(w.saved.image, isNotNull);
      expect(find.textContaining('scan'), findsNothing);

      await type(t, 'image-x', '-1.5 m');
      await type(t, 'image-y', '0');
      await type(t, 'image-angle', '370');
      await type(t, 'image-opacity', '62.5%');
      expect((image().at, image().angle, image().opacity), (const PlanPoint(-1.5, 0), 10, 0.625));
      expect((shown(t, 'image-x'), shown(t, 'image-angle'), shown(t, 'image-opacity')), ('-1.50', '10.0°', '62.5 %'));

      for (final (name, text, words) in [
        ('image-x', '1,5', 'Use a point for decimals, such as 9.5.'),
        ('image-y', 'far', 'Type a distance, such as 2.5 m, 0 or -1.2 m.'),
        ('image-angle', 'left', 'Type an angle in degrees.'),
        ('image-opacity', '5', 'Type an opacity from 10 to 100 %.'),
        ('image-opacity', 'half', 'Type an opacity from 10 to 100 %.'),
      ]) {
        final before = image().json;
        await type(t, name, text);
        expect(find.text(words), findsOneWidget, reason: '$name $text');
        expect(image().json, before);
        w.plan.dropText();
        await w.settle();
      }

      for (final label in ['Show', 'Lock']) {
        final control = find.descendant(
          of: find.widgetWithText(PlanDetailSwitch, label),
          matching: find.byType(Switch),
        );
        await t.ensureVisible(control);
        await t.pumpAndSettle();
        await t.tap(control);
        await w.settle();
      }
      expect((image().isVisible, image().isLocked), (false, true));
      // A locked one has its place to read, and its opacity to change.
      expect(find.byKey(planFieldKey('image-x')), findsNothing);
      expect(find.widgetWithText(PlanDetailValue, '10.0°'), findsOneWidget);
      await type(t, 'image-opacity', '20');
      expect(image().opacity, 0.2);

      await press(t, 'Remove');
      expect(w.saved.hasImage, isFalse);
      w.plan.undo();
      expect(image().opacity, 0.2);
    });

    testWidgets('say why one can\'t be read or shown, and take it away', (t) async {
      await openPanel(t, _walls(image: {'file': 'x'}));
      expect(find.text('The tracing image can\'t be read. It is kept as it is until you remove it.'), findsOneWidget);
      expect(find.widgetWithText(PlanDetailButton, 'Add image'), findsNothing);
      expect(find.widgetWithText(PlanDetailButton, 'Replace'), findsNothing);
      await press(t, 'Remove');
      expect(w.saved.hasImage, isFalse);
      store.folder.clear();
      w.outside(_walls(image: tracingOf(pngOf(9, 9))));
      await loadFiles(t);
      expect(find.text('The tracing image isn\'t here yet'), findsOneWidget);
      store.arrive(fileNameOf(pngOf(9, 9)), pngOf(9, 9));
      await loadFiles(t);
      expect(find.text('The tracing image isn\'t here yet'), findsNothing);
    });

    testWidgets('scale the image alone, or the plan with it', (t) async {
      await openPanel(t, _walls(image: tracingOf(bytes)));
      final walls = w.saved.json['walls'];
      w.plan.select(['s']);
      await w.settle();
      await press(t, 'Scale image');
      expect(find.text('This scales the image alone, and locks it.'), findsOneWidget);
      expect(t.widget<TextField>(find.byKey(planFieldKey('scale'))).focusNode!.hasFocus, isTrue);
      final view = w.viewport;
      await type(t, 'scale', '8 m');
      expect((image().metersPerPixel, image().at, image().isLocked), (0.02, const PlanPoint(0, 6), true));
      expect(w.saved.json['walls'], walls);
      expect(w.saved.scaled, isFalse);
      expect(w.viewport.scale, view.scale, reason: 'the view stays');

      // Locked now: said at the field, or before it is opened.
      await type(t, 'scale', '4 m');
      expect(find.text('The tracing image is locked.'), findsOneWidget);
      w.plan.dropText();
      w.plan.askScale(ofImage: true);
      await w.settle();
      expect(w.plan.notice!.actionLabel, 'Unlock');

      await t.ensureVisible(find.text('Whole plan'));
      await t.tap(find.text('Whole plan'));
      await w.settle();
      expect(find.text('This scales the whole plan with its image, and locks the image.'), findsOneWidget);
      await type(t, 'scale', '2 m');
      expect((image().metersPerPixel, image().at, w.saved.scaled), (0.01, const PlanPoint(0, 3), true));
      expect(w.saved.walls.first.length, 2);
      expect(w.status, isNot(contains('Set the scale')));
    });

    const instruction = 'Click both ends of a length you know.';
    bool hasScaleField(WidgetTester t) =>
        t.widget<TextField>(find.byKey(planFieldKey('scale'))).focusNode!.hasPrimaryFocus;

    for (final (button, isOfImage, says) in [
      ('Set the scale from a known length', false, 'This scales the whole plan with its image, and locks the image.'),
      ('Scale image', true, 'This scales the image alone, and locks it.'),
    ]) {
      testWidgets('measure a line for "$button", and ask for its length', (t) async {
        final said = announced(t);
        await openPanel(t, planOf(more: {'image': tracingOf(bytes)}));
        await press(t, button);
        expect((w.plan.tool, w.plan.notice!.text, w.plan.notice!.isProblem), (PlanTool.measure, instruction, false));
        expect(said, contains(instruction));
        expect(w.hasFocus, isTrue, reason: 'the arrows and Enter measure too');
        await w.click(w.place(const PlanPoint(0.1, 1)));
        expect(w.plan.notice!.text, instruction);
        await w.click(w.place(const PlanPoint(0.3, 1)));
        expect((w.plan.notice, hasScaleField(t), w.plan.scalesImage), (null, true, isOfImage));
        expect(find.text(says), findsOneWidget);
        final (from, to) = w.plan.input.measured!;
        await type(t, 'scale', '${from.distanceTo(to) * 3} m');
        expect(image().metersPerPixel, near(0.03, 1e-3));
        expect((w.saved.scaled, image().isLocked), (!isOfImage, true));
      });
    }

    /// An image of 400 by 300 pixels that is 4 by 3 meters large, shown [scale]
    /// pixels to the meter: there the grid is within the snap radius.
    Future<void> openScan(WidgetTester t, {List<Map<String, Object?>> walls = const [], double scale = 60}) async {
      await openPanel(t, planOf(walls: walls, more: {'image': tracingOf(bytes)}));
      w.state.view.scaleTo(scale);
      await w.settle();
      expect(w.saved.units.grid * w.viewport.scale, lessThanOrEqualTo(PlanAim.fine.snap * 2));
    }

    /// Where a pixel of the image of [openScan] is.
    PlanPoint pixel(int x, int y) => PlanPoint(x / 100, 3 - y / 100);

    for (final (name, isOfImage) in [('the plan', false), ('the image', true)]) {
      for (final (length, from, to) in [
        ('long', (33, 47), (366, 212)),
        ('short', (103, 102), (127, 106)),
      ]) {
        testWidgets('scale $name by a $length line as exactly as it is clicked', (t) async {
          final a = pixel(from.$1, from.$2), b = pixel(to.$1, to.$2);
          // A wall that ends beside each point is no part of the image.
          await openScan(
            t,
            walls: [
              if (isOfImage) ...[
                wall('a', a.x + 0.05, a.y, a.x + 0.05, a.y + 0.4),
                wall('b', b.x, b.y - 0.05, b.x, b.y - 0.5),
              ],
            ],
          );
          w.plan.askScale(ofImage: isOfImage);
          await w.settle();
          await w.click(w.place(a));
          await w.click(w.place(b));
          expect(hasScaleField(t), isTrue);
          // A pixel of the image is 5 millimeters.
          final pixels = a.distanceTo(b) * 100;
          await type(t, 'scale', '${pixels * 0.005} m');
          expect(image().metersPerPixel / 0.005, near(1, 1e-5));
        });
      }
    }

    testWidgets('measure to the walls over an image, never to the grid or an angle', (t) async {
      await openScan(t, walls: rectangle(0, 0, 4, 3));
      const free = PlanPoint(1.234, 1.153), level = PlanPoint(2.871, 1.171);
      Future<(PlanPoint, PlanPoint)> measured(PlanPoint from, PlanPoint to) async {
        w.plan.setTool(PlanTool.measure);
        await w.click(w.place(from));
        await w.click(w.place(to));
        return w.plan.input.measured!;
      }

      void expectAt(PlanPoint point, PlanPoint at, String reason) =>
          expect(point.distanceTo(at), lessThan(1e-5), reason: '$reason: $point');

      for (final armed in [false, true]) {
        Future<PlanPoint> end(PlanPoint to) async {
          w.plan.setTool(PlanTool.measure);
          if (armed) w.plan.input.awaitScale();
          await w.click(w.place(free));
          await w.click(w.place(to));
          final (from, at) = w.plan.input.measured!;
          expectAt(from, free, 'the first point');
          return at;
        }

        expectAt(await end(level), level, 'no angle');
        expectAt(await end(const PlanPoint(3.95, 0.04)), const PlanPoint(4, 0), 'an end');
        expectAt(await end(const PlanPoint(2.04, 0.05)), const PlanPoint(2, 0), 'a middle');
        expectAt(await end(const PlanPoint(1.26, 0.04)), const PlanPoint(1.234, 0), 'at a right angle');
        expectAt(await end(const PlanPoint(0.663, 0.04)), const PlanPoint(0.663, 0), 'a wall');
      }

      // Without an image to be seen all is as it was.
      w.plan.setImage(visible: false);
      await w.settle();
      final (from, to) = await measured(free, level);
      expectAt(from, const PlanPoint(1.2, 1.2), 'the grid');
      expect(to.y, near(1.2, 1e-9), reason: 'the grid or the angle');
    });

    testWidgets('begin a line of the keyboard over an image where the view is, not on the grid', (t) async {
      await openScan(t);
      w.state.view.panBy(const Offset(2.3, 1.7));
      w.plan.askScale(ofImage: true);
      await w.settle();
      final middle = w.viewport.toPlan(w.viewport.size.center(Offset.zero));
      await w.key(LogicalKeyboardKey.enter);
      await w.key(LogicalKeyboardKey.enter);
      for (var i = 0; i < 7; i++) {
        await w.key(LogicalKeyboardKey.arrowRight);
      }
      await w.key(LogicalKeyboardKey.enter);
      final (from, to) = w.plan.input.measured!;
      expect(from.distanceTo(middle), lessThan(1e-5));
      expect(from.distanceTo(to) * w.viewport.scale, near(7, 1e-3), reason: 'a pixel for each arrow');
    });

    testWidgets('forget what was measured when the image changes or moves', (t) async {
      // As large as the first, so nothing but the file differs.
      final other = pngOf(400, 300), otherTracing = tracingOf(bytes, more: {'at': [1, 3]});
      store.folder[fileNameOf(other)] = other;
      store.toPick = [IncomingFile('b.png', other)];
      await openPanel(t, _walls(image: tracingOf(bytes)));
      Future<void> draw({required bool isWhole, required bool isArmed}) async {
        w.plan.setTool(PlanTool.measure);
        if (isArmed) w.plan.askScale(ofImage: true);
        await w.settle();
        await w.click(w.place(const PlanPoint(0.61, 1.13)));
        if (isWhole) await w.click(w.place(const PlanPoint(2.27, 1.31)));
        expect((w.plan.input.measured != null, w.plan.input.isBusy), (isWhole, !isWhole));
      }

      final changes = <(String, bool, Future<void> Function())>[
        ('another place', true, () => type(t, 'image-x', '0.4')),
        ('another angle', true, () => type(t, 'image-angle', '5')),
        ('undo', true, () async => w.plan.undo()),
        ('redo', true, () async => w.plan.redo()),
        ('another file', true, () => run(t, PlanCommandIds.replaceImage)),
        ('another scale', true, () async => w.plan.edit((c) => c.scaleImage(const PlanPoint(0, 0), const PlanPoint(1, 0), 2))),
        ('locking it', false, () async => w.plan.setImage(locked: true)),
        ('another opacity', false, () => type(t, 'image-opacity', '50')),
        ('a change on another device', true, () async => w.outside(_walls(image: otherTracing))),
      ];
      for (final (name, isGone, change) in changes) {
        for (final (isWhole, isArmed) in [(true, false), (false, false), (false, true)]) {
          // Undo and redo need their step again.
          if (name == 'undo' && (isWhole, isArmed) != (true, false)) w.plan.redo();
          if (name == 'redo' && (isWhole, isArmed) != (true, false)) w.plan.undo();
          if (w.plan.data.image!.isLocked) w.plan.setImage(locked: false);
          if (const ['another place', 'another angle', 'another file', 'a change on another device'].contains(name)) {
            w.outside(_walls(image: tracingOf(bytes)));
          }
          await w.settle();
          await draw(isWhole: isWhole, isArmed: isArmed);
          await change();
          await w.settle();
          final reason = '$name, ${isWhole ? 'a line' : isArmed ? 'a point for the scale' : 'a point'}';
          expect(
            (w.plan.input.measured != null, w.plan.input.isBusy, w.plan.input.awaitsScale),
            isGone ? (false, false, false) : (isWhole, !isWhole, isArmed),
            reason: reason,
          );
        }
      }
    });

    testWidgets('drop a length that is typed for a line when the image is replaced', (t) async {
      final other = pngOf(20, 30);
      await openPanel(t, _walls(image: tracingOf(bytes)));
      w.plan.setTool(PlanTool.measure);
      await w.click(w.place(const PlanPoint(0.61, 1.13)));
      await w.click(w.place(const PlanPoint(2.27, 1.31)));
      final field = find.byKey(planFieldKey('scale'));
      await t.ensureVisible(field);
      await t.enterText(field, '7');
      await w.settle();
      expect(w.plan.text?.target, isA<ScaleLength>());
      final before = image().file;
      w.plan.edit((c) => c.replaceImage(fileOf(other), width: 20, height: 30));
      await w.settle();
      expect(image().file, isNot(before));
      expect((w.plan.text, w.plan.input.measured), (null, null));
    });

    testWidgets('measure it with the keyboard, on a phone and with the panel closed too', (t) async {
      store.folder[fileNameOf(bytes)] = bytes;
      w = PlanWorld(t, _walls(image: tracingOf(bytes)), store: store);
      await w.pump(window: const Size(360, 700), field: false, touch: true);
      await w.enter();
      await loadFiles(t);
      await run(t, PlanCommandIds.setScale);
      expect((w.plan.notice!.text, w.plan.showsDetails), ('Tap both ends of a length you know.', false));
      await w.key(LogicalKeyboardKey.arrowRight);
      await w.key(LogicalKeyboardKey.enter);
      for (var i = 0; i < 4; i++) {
        await w.key(LogicalKeyboardKey.arrowRight);
      }
      await w.key(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect((w.plan.showsDetails, w.plan.detailsTab), (true, PlanDetailsTab.plan));
      expect((hasScaleField(t), w.plan.scalesImage), (true, false));
      final field = t.getRect(find.byKey(planFieldKey('scale'))), panel = t.getRect(find.byKey(planDetailsKey));
      expect(panel.contains(field.center), isTrue, reason: 'in view');
    });

    testWidgets('go straight to the length of a line that is measured already', (t) async {
      await openPanel(t, _walls(image: tracingOf(bytes)));
      w.plan.setTool(PlanTool.measure);
      await w.click(w.place(const PlanPoint(1, 1)));
      await w.click(w.place(const PlanPoint(2, 1)));
      expect(find.widgetWithText(PlanDetailButton, 'Set the scale from a known length'), findsNothing);
      expect(hasScaleField(t), isFalse, reason: 'nobody asked');
      await run(t, PlanCommandIds.scaleImage);
      expect((hasScaleField(t), w.plan.scalesImage, w.plan.input.awaitsScale), (true, true, false));
    });

    testWidgets('no longer wait for a line after another tool, Escape, or the end of its image', (t) async {
      await openPanel(t, _walls(image: tracingOf(bytes)));
      final ends = <(String, Future<void> Function())>[
        ('another tool', () async => w.plan.setTool(PlanTool.wall)),
        ('Measure again', () async => w.plan.setTool(PlanTool.measure)),
        ('Escape', () => w.key(LogicalKeyboardKey.escape)),
        ('hiding the image', () async => w.plan.setImage(visible: false)),
      ];
      for (final (name, end) in ends) {
        w.plan.askScale(ofImage: true);
        await w.settle();
        expect((w.plan.input.awaitsScale, w.plan.notice!.text), (true, instruction), reason: name);
        await end();
        await w.settle();
        expect((w.plan.input.awaitsScale, w.plan.notice), (false, null), reason: name);
        w.plan.setTool(PlanTool.measure);
        await w.click(w.place(const PlanPoint(1, 1)));
        await w.click(w.place(const PlanPoint(2, 1)));
        expect((w.plan.input.measured != null, hasScaleField(t)), (true, false), reason: name);
        w.plan.setTool(PlanTool.select);
      }
    });

    testWidgets('close the instruction and go on', (t) async {
      await openPanel(t, _walls(image: tracingOf(bytes)));
      w.plan
        ..askScale()
        ..closeNotice();
      await w.settle();
      expect((w.plan.notice, w.plan.input.awaitsScale), (null, true));
      // What else is said takes its place for a while.
      w.plan
        ..askScale()
        ..refuse('No.');
      expect(w.plan.notice!.text, 'No.');
      w.plan.closeNotice();
      expect(w.plan.notice!.text, instruction);
    });

    testWidgets('offer to unlock an image that was locked while its line was measured', (t) async {
      await openPanel(t, _walls(image: tracingOf(bytes)));
      w.plan.askScale(ofImage: true);
      await w.click(w.place(const PlanPoint(1, 1)));
      w.plan.setImage(locked: true);
      await w.click(w.place(const PlanPoint(2, 1)));
      expect((w.plan.notice!.actionLabel, w.plan.input.awaitsScale, hasScaleField(t)), ('Unlock', false, false));
    });

    testWidgets('choose the image alone only while it is shown', (t) async {
      await openPanel(t, _walls(image: tracingOf(bytes, more: {'visible': false})));
      w.plan.select(['s']);
      await w.settle();
      await t.ensureVisible(find.text('Image only'));
      await t.tap(find.text('Image only'));
      await w.settle();
      expect((w.plan.scalesImage, w.plan.notice!.text), (false, 'The tracing image is hidden.'));
      w.plan.setImage(visible: true);
      await w.settle();
      await t.tap(find.text('Image only'));
      await w.settle();
      expect(w.plan.scalesImage, isTrue);
      w.plan.setImage(visible: false);
      expect(w.plan.scalesImage, isFalse);
    });

    for (final (what, more, why, off) in [
      ('locked', {'locked': true}, 'Unlock the image to move, scale or replace it.', ['Move image', 'Scale image', 'Replace']),
      ('hidden', {'visible': false}, 'Show the image to move or scale it.', ['Move image', 'Scale image']),
    ]) {
      testWidgets('have no button for what a $what image can\'t do, and say why', (t) async {
        await openPanel(t, _walls(image: tracingOf(bytes, more: more)));
        VoidCallback? pressed(String text) =>
            t.widget<PlanDetailButton>(find.widgetWithText(PlanDetailButton, text)).onPressed;
        final all = ['Move image', 'Scale image', 'Replace', 'Remove'];
        expect([for (final text in all) if (pressed(text) == null) text], off);
        expect(find.text(why), findsOneWidget);
        w.plan.setImage(locked: false, visible: true);
        await w.settle();
        expect(find.text(why), findsNothing);
        expect([for (final text in all) pressed(text)], everyElement(isNotNull));
      });
    }
  });

  testWidgets('the commands of an image say what is missing', (t) async {
    store.toPick = [IncomingFile('scan.png', bytes)];
    await open(t, _walls());
    final all = [
      PlanCommandIds.tool(PlanTool.moveImage),
      PlanCommandIds.scaleImage,
      PlanCommandIds.showImage,
      PlanCommandIds.lockImage,
      PlanCommandIds.replaceImage,
      PlanCommandIds.removeImage,
    ];
    for (final id in all) {
      await run(t, id);
      expect((w.plan.notice?.text, w.plan.tool), ('Add an image first.', PlanTool.select), reason: id);
      w.plan.dismissNotice();
    }
    w.plan.pickMoveImage();
    await w.settle();
    await t.tap(find.text('Add image'));
    await added(t);
    expect(w.saved.image, isNotNull);

    await run(t, PlanCommandIds.lockImage);
    for (final id in [all[0], all[1], all[4]]) {
      await run(t, id);
      expect((w.plan.notice?.actionLabel, w.plan.tool), ('Unlock', PlanTool.select), reason: id);
      w.plan.dismissNotice();
    }
    w.outside(_walls(image: {'file': 'x'}));
    await w.settle();
    await run(t, PlanCommandIds.showImage);
    expect(w.plan.notice?.text, startsWith('The tracing image can\'t be read.'));

    await t.pumpWidget(const SizedBox());
    await open(t, _walls(), files: false);
    expect([for (final id in all) command(id).enabled], everyElement(isFalse), reason: 'none can be added');
  });

  testWidgets('an empty plan tells of an image too, where one can be added', (t) async {
    for (final files in [true, false]) {
      await open(t, PlanData.empty(), files: files);
      expect(
        find.text('Pick the Wall tool, then click where a wall starts.${files ? ' Or add an image to trace.' : ''}'),
        findsOneWidget,
      );
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the commands show and lock it', (t) async {
    await open(t, _walls(image: tracingOf(bytes)));
    for (final (id, on) in [(PlanCommandIds.showImage, true), (PlanCommandIds.lockImage, false)]) {
      expect(command(id).checked, on);
      await run(t, id);
      expect(command(id).checked, !on);
    }
    expect((image().isVisible, image().isLocked), (false, true));
    await run(t, PlanCommandIds.removeImage);
    expect(w.saved.hasImage, isFalse);
  });

  testWidgets('a pan, a zoom and an edit neither decode, nor hash, nor encode an embedded image', (t) async {
    await open(t, _walls(image: tracingOf(bytes, embedded: true)));
    final made = images.made, refs = PlanImageLoader.refs, picture = images.alive.single;
    for (var i = 0; i < 5; i++) {
      w.state.view
        ..panBy(const Offset(10, 5))
        ..zoomBy(1.1);
      await w.settle();
    }
    expect(w.plan.moveImage(const PlanPoint(1, 0)), isTrue);
    expect(w.plan.addWall(const PlanPoint(9, 9), const PlanPoint(10, 9)), isTrue);
    await w.settle();
    w.outside((edit(w.saved).showImage(opacity: 0.9) as PlanChanged).data);
    await loadFiles(t);
    expect(w.plan.data.image!.opacity, 0.9);
    expect((images.made, PlanImageLoader.refs), (made, refs));
    expect(images.alive.single, same(picture));
  });
}
