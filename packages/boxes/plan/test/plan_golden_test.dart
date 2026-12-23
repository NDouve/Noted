// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_frame.dart';
import 'package:noted_box_plan/src/ui/plan_look.dart';
import 'package:noted_box_plan/src/ui/plan_painter.dart';
import 'package:noted_box_plan/src/ui/plan_picture.dart';
import 'package:noted_box_plan/src/ui/plan_scene.dart';
import 'package:noted_box_plan/src/ui/plan_viewport.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'fake_store.dart';
import 'plan_image_support.dart';
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ.

Map<String, Object?> _symbol(
  String kind,
  String layer,
  num x,
  num y,
  num width,
  num height, {
  num angle = 0,
  String? label,
  bool mirrored = false,
}) => {
  ...symbol('$kind$x$y', kind, layer, x, y, angle: angle, mirrored: mirrored),
  'size': [width, height],
  'label': ?label,
};

/// A flat with every kind of item.
final PlanData _flat = planOf(
  more: {'scaled': true},
  walls: [
    wall('s1', 0, 0, 5, 0),
    wall('s2', 5, 0, 8.5, 0),
    wall('e1', 8.5, 0, 8.5, 2.6),
    wall('e2', 8.5, 2.6, 8.5, 6),
    wall('n1', 8.5, 6, 5, 6),
    wall('n2', 5, 6, 0, 6),
    wall('w', 0, 6, 0, 0),
    wall('m1', 5, 0, 5, 2.6),
    wall('m2', 5, 2.6, 5, 6),
    wall('h', 5, 2.6, 8.5, 2.6),
    // A slanted wing.
    wall('p1', 8.5, 6, 10.5, 4),
    wall('p2', 10.5, 4, 8.5, 2.6),
  ],
  openings: [
    door('d1', 's1', 0.4, 1),
    door('d2', 'm2', 0.5, 0.9, hinge: 'b', swing: 'right'),
    door('d3', 'm1', 1.5, 0.8, swing: 'right'),
    window('o1', 'n2', 1.6, 1.8),
    window('o2', 'e1', 0.9, 0.9),
    window('o3', 'p1', 0.8, 1.2),
  ],
  rooms: [
    room('r1', 'Living room', ['s1', 'm1', 'm2', 'n2', 'w']),
    room('r2', 'Bath', ['s2', 'e1', 'h', 'm1']),
    room('r3', 'Bedroom', ['h', 'e2', 'n1', 'm2']),
    room('r4', 'Old pantry', ['gone'], 1.2, -0.9),
  ],
  symbols: [
    _symbol('table', 'furniture', 2.2, 1.7, 1.6, 0.9, label: 'Dining table'),
    _symbol('chair', 'furniture', 1.8, 2.5, 0.5, 0.5),
    _symbol('chair', 'furniture', 2.6, 2.5, 0.5, 0.5, angle: 20),
    _symbol('chair', 'furniture', 3.4, 1.7, 0.5, 0.5, angle: 270),
    _symbol('rectangle', 'furniture', 1.2, 5.4, 1.8, 0.7, label: 'Bookcase'),
    _symbol('bed', 'furniture', 7.5, 4.9, 1.5, 2, angle: 0),
    _symbol('sink', 'plumbing', 6.2, 0.4, 0.7, 0.5, angle: 180),
    _symbol('toilet', 'plumbing', 7.7, 2.1, 0.42, 0.7),
    _symbol('light', 'electrical', 3.6, 4.6, 0.6, 0.6, label: 'Pendant'),
    _symbol('outlet', 'electrical', 0.35, 3.4, 0.35, 0.35),
    _symbol('switch', 'electrical', 4.7, 2.9, 0.35, 0.35),
    _symbol('switch', 'electrical', 5.3, 0.9, 0.35, 0.35, mirrored: true),
  ],
  pins: [pin('pin1', 9.2, 4.3), pin('pin2', 4.4, 5.4)],
);

/// One of each problem, beside sound walls. Not scaled, imperial.
final PlanData _broken = planOf(
  more: {'units': 'imperial'},
  walls: [
    ...rectangle(0, 0, 4, 3),
    wall('over1', 5, 0, 8, 0),
    wall('over2', 6, 0, 9, 0),
    wall('t1', 5, 2, 9, 2),
    wall('t2', 7, 2, 7, 3),
    {
      'id': 's',
      'a': [5, 3.4],
      'b': [6, 3.4],
    },
    {
      'id': 'far',
      'a': [0, 0],
      'b': ['x', 3],
    },
  ],
  openings: [
    door('out', 's', 3.4, 1),
    door('in', 'n', 0.5, 0.9),
    window('one', 'w', 1, 1),
    window('two', 'w', 1.5, 1),
    door('joint', 't1', 1.6, 0.9),
    window('lone', 'none', 0, 1),
  ],
  rooms: [
    room('a', 'Study', ['s', 'e', 'n', 'w'], 1.2, 0.5),
    room('b', 'Office', ['s', 'e', 'n', 'w'], 2, 2),
  ],
  symbols: [
    {
      'id': 'odd',
      'kind': 'fountain',
      'layer': 'plumbing',
      'at': [2, 1],
      'size': [1, 1],
    },
    {...symbol('chair', 'chair', 'furniture', 3, 1), 'label': 'Chair'},
  ],
);

void main() {
  setUpAll(loadFonts);
  final skip = !Platform.isLinux;

  Future<void> matches(String name) =>
      expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/plan_$name.png'));

  // The picture as the host makes it, in the pixels of the file. A symbol or a
  // word is less than what may differ in all of it, so the legend and a part of
  // the drawing are compared by themselves too.
  group('an export', () {
    ui.Image part(WidgetTester t, Rect area) {
      final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(pictureBoundaryKey));
      final scale = exportRasterSize(boundary.size, 2).scale;
      final whole = boundary.toImageSync(pixelRatio: scale), recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawImage(whole, -area.topLeft * scale, Paint());
      final image = recorder.endRecording().toImageSync((area.width * scale).round(), (area.height * scale).round());
      whole.dispose();
      return image;
    }

    PlanData hiding(PlanData plan, List<PlanLayer> layers) => decoded({
      ...plan.json,
      'layers': {
        for (final layer in layers) layer.name: {'visible': false},
      },
    });

    for (final (name, plan, size) in [
      ('scaled', _flat, newPlanBoxSize),
      ('unscaled', _broken, newPlanBoxSize),
      ('hidden', hiding(_flat, [PlanLayer.electrical, PlanLayer.furniture]), newPlanBoxSize),
      ('tall', _flat, const Size(260, 760)),
      ('wide', _flat, const Size(1100, 240)),
      ('small', _flat, const Size(260, 200)),
      (
        'traced',
        PlanData.read({
          ..._flat.json,
          'image': {...tracingOf(darkPhoto(), embedded: true), 'width': 1050, 'height': 600, 'at': [0, 6]},
        }),
        newPlanBoxSize,
      ),
      (
        'traced_full',
        PlanData.read({
          ..._flat.json,
          'image': {
            ...tracingOf(darkPhoto(), embedded: true),
            'width': 1050,
            'height': 600,
            'at': [0, 6],
            'opacity': 1,
          },
        }),
        newPlanBoxSize,
      ),
    ]) {
      testWidgets('that is $name', (t) async {
        final module = PlanModule();
        if (plan.image case final image?) {
          expect(await t.runAsync(() => module.exported.hold(image, null)), isTrue);
          addTearDown(() => module.exported.release(image));
        }
        await pumpPicture(t, plan, size: size, module: module);
        final whole = t.getSize(find.byType(PlanPicture)), drawing = t.getSize(find.byKey(planPictureKey));
        Future<void> matches(String what, Rect area) async {
          final image = part(t, area);
          addTearDown(image.dispose);
          await expectLater(image, matchesGoldenFile('goldens/plan_export_$what.png'));
        }

        await matches(name, Offset.zero & whole);
        await matches('${name}_legend', Rect.fromLTRB(0, drawing.height, whole.width, whole.height));
      }, skip: skip);
    }
  });

  // The tracing image, whose color is on most of the pixels.
  group('a tracing image', () {
    PlanData over(Uint8List bytes, [Map<String, Object?> more = const {}]) => PlanData.read({
      ..._flat.json,
      'image': {
        ...tracingOf(bytes),
        'width': 1050,
        'height': 600,
        'at': [0, 6],
        ...more,
      },
    });

    Future<PlanWorld> open(
      WidgetTester t,
      PlanData plan,
      Brightness brightness, {
      List<Uint8List> files = const [],
      Size window = const Size(1200, 800),
      bool inFocusView = true,
      bool details = false,
      bool touch = false,
      double textScale = 1,
    }) async {
      final store = FakeStore();
      addTearDown(() => store.cacheDirectory.deleteSync(recursive: true));
      for (final bytes in files) {
        store.folder[fileNameOf(bytes)] = bytes;
      }
      final w = PlanWorld(t, plan, store: store, details: details);
      await w.pump(window: window, brightness: brightness, field: false, touch: touch, textScale: textScale);
      if (inFocusView) await w.enter();
      await loadFiles(t);
      await t.pumpAndSettle();
      return w;
    }

    /// The words in the middle of the drawing: less than what may differ of
    /// the whole.
    Future<void> wordsMatch(
      WidgetTester t,
      PlanWorld w,
      String name, {
      Size size = const Size(260, 30),
      PlanPoint? middle,
    }) async {
      final boundary = t.renderObject<RenderRepaintBoundary>(
        find.ancestor(of: w.surface, matching: find.byType(RepaintBoundary)).first,
      );
      final whole = boundary.toImageSync(), recorder = ui.PictureRecorder();
      final at = middle == null ? Offset(whole.width / 2, whole.height / 2) : w.viewport.toScreen(middle);
      ui.Canvas(recorder).drawImage(whole, -at + size.center(Offset.zero), Paint());
      final words = recorder.endRecording().toImageSync(size.width.round(), size.height.round());
      whole.dispose();
      addTearDown(words.dispose);
      await expectLater(words, matchesGoldenFile('goldens/plan_image_$name.png'));
    }

    final scan = scanOfFlat(), photo = darkPhoto();
    for (final brightness in Brightness.values) {
      final look = brightness.name;
      for (final (name, bytes) in [('scan', scan), ('photo', photo)]) {
        testWidgets('that is a $name, $look', (t) async {
          await open(t, over(bytes), brightness, files: [bytes]);
          await matches('image_${name}_$look');
        }, skip: skip);
      }

      // At full strength the lines have to be told from it.
      for (final (name, bytes) in [('scan', scan), ('photo', photo)]) {
        testWidgets('that is a $name at 100 %, $look', (t) async {
          final w = await open(t, over(bytes, {'opacity': 1}), brightness, files: [bytes]);
          if (name == 'photo') {
            w.plan.select(['m2', 'd1', for (final symbol in w.plan.data.symbols.take(3)) symbol.id]);
            await w.settle();
          } else {
            w.plan.setTool(PlanTool.measure);
            await w.click(w.place(const PlanPoint(5.5, 5)));
            await w.click(w.place(const PlanPoint(9, 4)));
          }
          await matches('image_${name}_full_$look');
        }, skip: skip);

        testWidgets('that is a $name at 100 %, on the page, $look', (t) async {
          await open(
            t,
            over(bytes, {'opacity': 1}),
            brightness,
            files: [bytes],
            window: const Size(560, 520),
            inFocusView: false,
          );
          await matches('image_${name}_full_page_$look');
        }, skip: skip);
      }

      testWidgets('that is a photo under what needs repair, $look', (t) async {
        final image = {...over(photo, {'opacity': 1}).json['image']! as Map<String, Object?>, 'width': 1050, 'height': 600};
        await open(
          t,
          PlanData.read({..._broken.json, 'image': image}),
          brightness,
          files: [photo],
          window: const Size(560, 520),
          inFocusView: false,
        );
        await matches('image_broken_full_$look');
      }, skip: skip);

      testWidgets('that is missing under walls, $look', (t) async {
        final w = await open(t, over(scan), brightness, window: const Size(560, 520), inFocusView: false);
        await wordsMatch(t, w, 'missing_walls_words_$look', size: const Size(480, 110), middle: const PlanPoint(5.25, 5.5));
      }, skip: skip);

      testWidgets('that is turned, on the page, $look', (t) async {
        await open(
          t,
          over(scan, {'angle': 20, 'at': [1, 5]}),
          brightness,
          files: [scan],
          window: const Size(560, 520),
          inFocusView: false,
        );
        await matches('image_turned_$look');
      }, skip: skip);

      for (final (size, touch) in [('wide', false), ('phone', true)]) {
        testWidgets('in the details, $size, $look', (t) async {
          final w = await open(
            t,
            over(scan),
            brightness,
            files: [scan],
            window: touch ? const Size(390, 800) : const Size(1200, 800),
            details: true,
            touch: touch,
          );
          w.plan
            ..showsDetails = true
            ..showDetailsTab(PlanDetailsTab.plan);
          await t.pumpAndSettle();
          final field = find.byKey(planFieldKey('image-angle'));
          await Scrollable.ensureVisible(t.element(field), alignment: 0.5);
          await t.pumpAndSettle();
          await matches('image_details_${size}_$look');
        }, skip: skip);
      }

      testWidgets('that is moved, $look', (t) async {
        final w = await open(t, over(scan), brightness, files: [scan]);
        w.plan.setTool(PlanTool.moveImage);
        final press = await t.startGesture(w.place(const PlanPoint(3, 3)), kind: PointerDeviceKind.mouse);
        await press.moveTo(w.place(const PlanPoint(3.8, 2.6)));
        await w.settle();
        await matches('image_moved_$look');
        await press.cancel();
      }, skip: skip);

      // The words are less than what may differ, so what is around them is
      // compared by itself too.
      for (final name in ['missing', 'damaged']) {
        testWidgets('that is $name, $look', (t) async {
          final w = await open(
            t,
            PlanData.read({'v': 1, 'image': over(name == 'missing' ? scan : photo).json['image']}),
            brightness,
            window: const Size(560, 520),
            inFocusView: false,
          );
          if (name == 'damaged') {
            (w.store! as FakeStore).arrive(fileNameOf(photo), Uint8List(photo.length));
            await loadFiles(t);
          }
          await matches('image_${name}_$look');
          await wordsMatch(t, w, '${name}_words_$look', middle: const PlanPoint(5.25, 6.2));
        }, skip: skip);
      }
    }

    testWidgets('in the details with large text', (t) async {
      final w = await open(t, over(scan), Brightness.light, files: [scan], details: true, textScale: 2);
      w.plan.showDetailsTab(PlanDetailsTab.plan);
      await t.pumpAndSettle();
      await Scrollable.ensureVisible(t.element(find.byKey(planFieldKey('image-opacity'))), alignment: 0.5);
      await t.pumpAndSettle();
      await matches('image_details_large_text');
    }, skip: skip);

    testWidgets('that is missing and larger than the view says so at its top', (t) async {
      final w = await open(t, over(scan), Brightness.light, window: const Size(560, 520));
      w.state.view.scaleTo(900);
      await w.settle();
      final top = w.viewport.toPlan(Offset(w.viewport.size.width / 2, 15));
      await wordsMatch(t, w, 'missing_near_words', middle: top);
    }, skip: skip);

    testWidgets('that is hidden leaves the plan as it is without one', (t) async {
      await open(t, over(photo, {'visible': false}), Brightness.light, files: [photo]);
      await matches('focus_wide_flat_light');
    }, skip: skip);
  });

  for (final brightness in Brightness.values) {
    final look = brightness.name;    for (final (name, plan) in [('flat', _flat), ('broken', _broken), ('empty', PlanData.empty())]) {
      testWidgets('$name on the page, $look', (t) async {
        final w = PlanWorld(t, plan);
        await w.pump(window: const Size(560, 520), brightness: brightness, field: false);
        await matches('page_${name}_$look');
      }, skip: skip);

      testWidgets('$name in Focus view on a wide window, $look', (t) async {
        final w = PlanWorld(t, plan);
        await w.pump(window: const Size(1200, 800), brightness: brightness, field: false);
        await w.enter();
        await matches('focus_wide_${name}_$look');
      }, skip: skip);

      testWidgets('$name in Focus view on a phone, $look', (t) async {
        final w = PlanWorld(t, plan);
        await w.pump(window: const Size(390, 800), brightness: brightness, field: false, touch: true);
        await w.enter();
        await matches('focus_phone_${name}_$look');
      }, skip: skip);
    }

    for (final (size, touch) in [('wide', false), ('phone', true)]) {
      final window = touch ? const Size(390, 800) : const Size(1200, 800);
      final kind = touch ? PointerDeviceKind.touch : PointerDeviceKind.mouse;
      // Else a shadow is a black block.
      Future<void> withShadows(Future<void> Function() body) async {
        debugDisableShadows = false;
        try {
          await body();
        } finally {
          debugDisableShadows = true;
        }
      }

      Future<PlanWorld> open(WidgetTester t) async {
        final w = PlanWorld(t, _flat);
        await w.pump(window: window, brightness: brightness, field: false, touch: touch);
        await w.enter();
        return w;
      }

      testWidgets('a wall that is drawn, $size, $look', (t) async {
        final w = await open(t);
        w.plan.setTool(PlanTool.wall);
        await t.tapAt(w.place(const PlanPoint(0, 3)), kind: kind);
        final press = await t.startGesture(w.place(const PlanPoint(2, 3)), kind: kind);
        await press.moveTo(w.place(const PlanPoint(4.98, 2.63)));
        await w.settle();
        await matches('draw_snap_${size}_$look');
        w.plan.input.type('3');
        await w.settle();
        await matches('draw_typed_${size}_$look');
        await press.cancel();
      }, skip: skip);

      testWidgets('a selection with its handles, $size, $look', (t) async {
        final w = await open(t);
        w.plan.select(['h']);
        await w.settle();
        await matches('selected_wall_${size}_$look');
        w.plan.select([_flat.symbols.first.id, _flat.symbols[1].id, _flat.symbols[2].id]);
        await w.settle();
        await matches('selected_items_${size}_$look');
      }, skip: skip);

      testWidgets('a door that is refused, $size, $look', (t) => withShadows(() async {
        final w = await open(t);
        w.plan.setTool(PlanTool.door);
        final press = await t.startGesture(w.place(const PlanPoint(1.4, 0)), kind: kind);
        await press.up();
        await w.settle();
        if (!touch) w.plan.input.refresh();
        await w.settle();
        await matches('refused_${size}_$look');
      }), skip: skip);

      testWidgets('a name that is typed, $size, $look', (t) => withShadows(() async {
        final w = await open(t);
        w.plan
          ..setTool(PlanTool.room)
          ..nameRoomAt(const PlanPoint(9.2, 4.2));
        await w.settle();
        await t.enterText(find.byKey(planTextKey), 'Balcony');
        // The ring of the focus fades in.
        await t.pumpAndSettle();
        await matches('name_${size}_$look');
      }), skip: skip);
    }

    for (final (size, touch) in [('wide', false), ('phone', true)]) {
      testWidgets('the details, $size, $look', (t) async {
        final w = PlanWorld(t, _flat, details: true);
        await w.pump(
          window: touch ? const Size(390, 800) : const Size(1200, 800),
          brightness: brightness,
          field: false,
          touch: touch,
        );
        await w.enter();
        w.plan.showsDetails = true;
        for (final (name, ids) in [
          ('wall', ['h']),
          ('room', ['r1']),
          ('mixed', ['h', 'n1', _flat.symbols.first.id]),
        ]) {
          w.plan.select(ids);
          await t.pumpAndSettle();
          await matches('details_${name}_${size}_$look');
        }
        w.plan.showDetailsTab(PlanDetailsTab.plan);
        await t.pumpAndSettle();
        await matches('details_plan_${size}_$look');
      }, skip: skip);

      testWidgets('the list with repairs, $size, $look', (t) async {
        final w = PlanWorld(t, _broken, details: true);
        await w.pump(
          window: touch ? const Size(390, 800) : const Size(1200, 800),
          brightness: brightness,
          field: false,
          touch: touch,
        );
        await w.enter();
        w.plan
          ..showsDetails = true
          ..showDetailsTab(PlanDetailsTab.items)
          ..pick(id: 'over1');
        await t.pumpAndSettle();
        await matches('details_items_${size}_$look');
      }, skip: skip);

      testWidgets('the tabs toolbar, $size, $look', (t) async {
        final w = PlanWorld(t, _flat, details: true, toolbar: ToolbarStyle.tabs);
        await w.pump(
          window: touch ? const Size(390, 800) : const Size(1200, 800),
          brightness: brightness,
          field: false,
          touch: touch,
        );
        await w.enter();
        await t.tap(find.text('Plan').first);
        w.plan
          ..showsDetails = true
          ..select(['d1']);
        await t.pumpAndSettle();
        await matches('tabs_${size}_$look');
      }, skip: skip);
    }

    for (final (size, touch) in [('wide', false), ('phone', true)]) {
      Future<PlanWorld> open(WidgetTester t) async {
        final w = PlanWorld(t, _flat, details: true);
        await w.pump(
          window: touch ? const Size(390, 800) : const Size(1200, 800),
          brightness: brightness,
          field: false,
          touch: touch,
        );
        await w.enter();
        return w;
      }

      // On a phone only, for its status line. The ghost is less than what may
      // differ here: 'what the overlay draws' has it.
      if (touch) {
        testWidgets('a pin that would be placed, $size, $look', (t) async {
          final w = await open(t);
          w.plan
            ..showsDetails = false
            ..setTool(PlanTool.pin);
          await w.settle();
          final press = await t.startGesture(w.place(const PlanPoint(4.98, 2.63)));
          await w.settle();
          await matches('pin_tool_${size}_$look');
          await press.cancel();
        }, skip: skip);
      }

      testWidgets('a selected pin, $size, $look', (t) async {
        final w = await open(t);
        w.plan
          ..showsDetails = true
          ..select(['pin2']);
        await t.pumpAndSettle();
        await matches('pin_page_${size}_$look');
        if (!touch) {
          // The move of a few buttons is less than what may differ. One under
          // More is there, and can't be pressed.
          final delete = w.canvas.currentState!.commands[PlanCommandIds.delete]!;
          expect(find.byTooltip(delete.tooltip).hitTestable(), findsOneWidget);
        }
        w.pages.all = [garden];
        w.plan
          ..select(['h'])
          ..showDetailsTab(PlanDetailsTab.items);
        await t.pumpAndSettle();
        w.plan
          ..select(['pin2'])
          ..showDetailsTab(PlanDetailsTab.selection);
        await t.pumpAndSettle();
        w.plan.openLink();
        await t.pumpAndSettle();
        await matches('pin_no_page_${size}_$look');
      }, skip: skip);
    }

    testWidgets('a tool that a phone keeps under More, $look', (t) async {
      final w = PlanWorld(t, _broken);
      await w.pump(window: const Size(390, 800), brightness: brightness, field: false, touch: true);
      await w.enter();
      w.plan.setSymbol(SymbolKind.rectangle);
      await t.pumpAndSettle();
      await matches('tool_phone_$look');
      debugDisableShadows = false;
      try {
        await t.tap(find.byKey(const ValueKey('toolbar-more')));
        await t.pumpAndSettle();
        await matches('more_phone_$look');
      } finally {
        debugDisableShadows = true;
      }
    }, skip: skip);

    testWidgets('a refused length, $look', (t) async {
      final w = PlanWorld(t, _flat, details: true);
      await w.pump(window: const Size(1200, 800), brightness: brightness, field: false);
      await w.enter();
      w.plan.select(['h']);
      await w.settle();
      await t.enterText(find.byKey(planFieldKey('length')), '9,5');
      w.plan.showDetailsTab(PlanDetailsTab.items);
      await t.pumpAndSettle();
      await matches('details_refused_$look');
    }, skip: skip);

    testWidgets('zoomed in Focus view, $look', (t) async {
      final w = PlanWorld(t, _flat);
      await w.pump(window: const Size(1200, 800), brightness: brightness, field: false);
      await w.enter();
      final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(w.place(const PlanPoint(6, 1.6)));
      await t.sendEventToBinding(mouse.scroll(const Offset(0, -320)));
      await w.settle();
      await matches('focus_wide_zoomed_$look');
    }, skip: skip);

    testWidgets('zoomed in Focus view on a phone, $look', (t) async {
      final w = PlanWorld(t, _flat);
      await w.pump(window: const Size(390, 800), brightness: brightness, field: false, touch: true);
      await w.enter();
      w.state.view.zoomBy(3, w.viewport.toScreen(const PlanPoint(6.5, 2)));
      await w.settle();
      await matches('focus_phone_zoomed_$look');
    }, skip: skip);

    testWidgets('small on the page, touched, $look', (t) async {
      final w = PlanWorld(t, _flat, size: const Size(260, 200));
      await w.pump(window: const Size(340, 380), brightness: brightness, field: false, touch: true);
      await matches('page_small_$look');
    }, skip: skip);

    testWidgets('selected items, $look', (t) async {
      final scene = PlanScene(_flat), texts = PlanTexts();
      addTearDown(texts.dispose);
      t.view.physicalSize = const Size(800, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: notedThemeData(brightness),
          home: Builder(
            builder: (context) => CustomPaint(
              size: Size.infinite,
              painter: PlanPainter(
                PlanFrame(
                  scene: scene,
                  viewport: PlanViewport.fitted(const Size(800, 600), scene.content),
                  marks: PlanMarks(
                    selected: {'w', 'd1', 'r3', 'pin1', _flat.symbols.first.id, _flat.symbols[8].id},
                  ),
                  look: PlanLook.of(context, onCanvas: true),
                  texts: texts,
                ),
                showGrid: true,
              ),
            ),
          ),
        ),
      );
      await matches('marks_$look');
    }, skip: skip);
  }
}
