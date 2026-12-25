// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_box_photos/src/ui/photos_picture.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ, and 5 % on
// Windows, which draws text differently.

/// A plastered wall with a crack down it that is [open] pixels wide, and a dark
/// door at the right.
Uint8List _wall(double open, {int width = 640, int height = 480}) => pngOf(width, height, (x, y) {
  if (x > width * 0.74 && y > height * 0.2) {
    final isEdge = x < width * 0.77 || y < height * 0.24;
    return isEdge ? const Color(0xFF6B4A32) : Color.fromARGB(255, 40, 30 + y ~/ 24, 28);
  }
  final crack = width * 0.38 + math.sin(y / 23) * 14 + math.sin(y / 7) * 3;
  if ((x - crack).abs() < open * (0.4 + y / height)) return const Color(0xFF2A2522);
  final shade = ((x * 7 + y * 13) % 11) + x ~/ 40;
  return Color.fromARGB(255, 214 - shade, 206 - shade, 190 - shade);
});

final Uint8List _may = _wall(2), _june = _wall(3), _july = _wall(5);

PhotosData _house(MemoryStore store) {
  Map<String, Object?> wall(
    String id,
    Uint8List bytes, {
    String? date,
    List<Object?> marks = const [],
    Map<String, Object?> more = const {},
  }) => photo(
    id,
    date: date,
    marks: marks,
    file: store.keep(bytes, name: '$id.png'),
    more: {'width': 640, 'height': 480, ...more},
  );
  const scaled = {
    'scale': {
      'a': [100, 60],
      'b': [100, 160],
      'meters': 0.2,
    },
  };
  return boxOf(
    tracks: [track('t1', 'Crack by the door')],
    photos: [
      wall(
        'a',
        _may,
        date: '2026-05-01',
        marks: [line('a1', 12, track: 't1')],
        more: scaled,
      ),
      wall(
        'b',
        _june,
        date: '2026-06-14',
        marks: [line('b1', 18, track: 't1')],
        more: scaled,
      ),
      wall(
        'c',
        _july,
        date: '2026-07-30T09:15:00',
        more: {...scaled, 'caption': 'North wall, after the rain', 'dateFrom': 'photo'},
        marks: [
          mark(
            'p1',
            'pin',
            [
              [90, 380],
            ],
            {'label': 'Damp', 'color': 'blue'},
          ),
          mark(
            'ar',
            'arrow',
            [
              [400, 90],
              [275, 170],
            ],
            {'label': 'Widest', 'color': 'yellow'},
          ),
          mark(
            'l1',
            'line',
            [
              [205, 250],
              [285, 262],
            ],
            {'track': 't1'},
          ),
          mark(
            'o1',
            'outline',
            [
              [500, 330],
              [560, 320],
              [600, 360],
              [580, 420],
              [510, 410],
            ],
            {'closed': true, 'color': 'white'},
          ),
          mark(
            'tx',
            'text',
            [
              [330, 420],
            ],
            {'label': 'Seen from the hall', 'color': 'orange'},
          ),
        ],
      ),
      wall('d', _wall(4)),
    ],
  );
}

void main() {
  setUpAll(loadFonts);
  // Goldens are pictures of a box, not of the canvas around it.
  final skip = Platform.isMacOS;

  Future<PhotosWorld> open(
    WidgetTester t,
    Brightness brightness, {
    Size window = const Size(1400, 900),
    bool isPhone = false,
    double textScale = 1,
    bool details = true,
    bool inFocusView = true,
    PhotosData? data,
    MemoryStore? files,
  }) async {
    final store = files ?? MemoryStore(), w = PhotosWorld(t, data ?? _house(store), store: store, details: details);
    await w.pump(
      window: isPhone ? const Size(390, 844) : window,
      brightness: brightness,
      field: false,
      touch: isPhone,
      textScale: textScale,
    );
    if (inFocusView) await w.enter();
    await w.load();
    await t.pumpAndSettle();
    return w;
  }

  /// The box alone, cut out of the window, or [area] of it: in all of the box a thin
  /// edge is less than what may differ.
  Future<void> matches(WidgetTester t, String name, {Rect? area}) async {
    final box = find.byType(PhotosBoxView), whole = t.binding.renderViews.first.debugLayer! as OffsetLayer;
    final image = whole.toImageSync(area ?? t.getRect(box));
    addTearDown(image.dispose);
    await expectLater(image, matchesGoldenFile('goldens/photos_$name.png'));
  }

  PhotosData linedUp(MemoryStore store) {
    final house = _house(store);
    return decoded({
      ...house.json,
      'photos': [
        for (final photo in house.json['photos']! as List)
          {
            ...photo as Map<String, Object?>,
            if (photo['id'] == 'a') ...frame,
            if (photo['id'] == 'c')
              ...alignOf([
                ([220, 60], [214, 70]),
                ([500, 330], [499, 325]),
                ([90, 380], [92, 384]),
              ]),
          },
      ],
    });
  }

  for (final brightness in Brightness.values) {
    final look = brightness.name;
    testWidgets('a box on the page, $look', (t) async {
      await open(t, brightness, inFocusView: false, window: const Size(700, 560));
      await matches(t, 'page_$look');
    }, skip: skip);

    testWidgets('the page after a comparison, $look', (t) async {
      final store = MemoryStore();
      final w = await open(t, brightness, window: const Size(700, 560), data: linedUp(store), files: store);
      w.active
        ..setMode(CompareMode.overlay)
        ..choosePhoto('a');
      await t.pumpAndSettle();
      w.c.leaveFocusView();
      await w.load();
      await t.pumpAndSettle();
      await matches(t, 'page_compared_$look');
    }, skip: skip);

    testWidgets('an empty box on the page, $look', (t) async {
      await open(t, brightness, inFocusView: false, window: const Size(700, 560), data: boxOf());
      await matches(t, 'empty_$look');
    }, skip: skip);

    testWidgets('Focus view with the details of the photo, $look', (t) async {
      await open(t, brightness);
      await matches(t, 'wide_photo_$look');
    }, skip: skip);

    testWidgets('Focus view with a selected line, and the followed marks, $look', (t) async {
      final w = await open(t, brightness);
      await matches(t, 'marks_$look', area: Rect.fromPoints(w.place(190, 60), w.place(460, 290)));
      w.active.select(['l1']);
      await t.pumpAndSettle();
      await matches(t, 'wide_mark_$look');
      w.active.showDetailsTab(PhotosDetailsTab.followed);
      await t.pumpAndSettle();
      await matches(t, 'wide_followed_$look');
    }, skip: skip);

    testWidgets('a scale that waits for its length, $look', (t) async {
      final w = await open(t, brightness);
      await w.tool(PhotosTool.setScale);
      await w.drag([w.place(300, 100), w.place(300, 200), w.place(300, 300)]);
      await matches(t, 'scale_$look');
    }, skip: skip);

    testWidgets('on a phone, with an outline under way, $look', (t) async {
      final w = await open(t, brightness, isPhone: true, details: false);
      await w.tool(PhotosTool.outline);
      for (final (x, y) in const [(100, 100), (200, 90), (230, 200)]) {
        await w.click(w.place(x, y), kind: PointerDeviceKind.touch);
      }
      await matches(t, 'phone_outline_$look');
    }, skip: skip);

    testWidgets('on a phone, with the sheet for a photo without a date, $look', (t) async {
      final w = await open(t, brightness, isPhone: true, details: false);
      w.active
        ..choosePhoto('d')
        ..showsDetails = true;
      await w.load();
      await matches(t, 'phone_sheet_$look');
    }, skip: skip);
  }

  // The two photos were taken from places a little apart.
  for (final brightness in Brightness.values) {
    for (final isPhone in [false, true]) {
      final look = '${isPhone ? 'phone' : 'wide'}_${brightness.name}';
      for (final mode in CompareMode.values.skip(1)) {
        testWidgets('${mode.name}, $look', (t) async {
          final store = MemoryStore();
          final w = await open(t, brightness, isPhone: isPhone, details: !isPhone, data: linedUp(store), files: store);
          w.active.setMode(mode);
          await w.load();
          await t.pumpAndSettle();
          await matches(t, '${mode.name}_$look');
        }, skip: skip);
      }

      testWidgets('a line-up that is refused, $look', (t) async {
        final w = await open(t, brightness, isPhone: isPhone, details: false);
        w.active.toggleLineUp();
        await w.load();
        final kind = isPhone ? PointerDeviceKind.touch : PointerDeviceKind.mouse;
        for (final (x, y) in const [(150.0, 150.0), (420.0, 300.0)]) {
          await w.click(w.placeOn(PhotoSide.before, x, y), kind: kind);
          await w.click(w.placeOn(PhotoSide.after, x, y), kind: kind);
        }
        // The second is dragged to the first.
        await w.drag([
          for (final (x, y) in const [(420.0, 300.0), (300.0, 200.0), (154.0, 150.0)])
            w.placeOn(PhotoSide.before, x, y),
        ], kind: kind);
        await t.pumpAndSettle();
        expect(w.active.lineUpRefusal, isNotNull);
        // The bar alone where the window is wide.
        final box = t.getRect(find.byType(PhotosBoxView));
        await matches(
          t,
          'line_up_refused_$look',
          area: isPhone ? null : Rect.fromLTWH(box.left, box.top, box.width / 2, 90),
        );
      }, skip: skip);

      testWidgets('a line-up under way, $look', (t) async {
        final w = await open(t, brightness, isPhone: isPhone, details: false);
        w.active.toggleLineUp();
        await w.load();
        final kind = isPhone ? PointerDeviceKind.touch : PointerDeviceKind.mouse;
        for (final (x, y, dx, dy) in const [(214, 70, 6, -10), (499, 325, 1, 5), (92, 384, -2, -4)]) {
          await w.click(w.placeOn(PhotoSide.before, x, y), kind: kind);
          await w.click(w.placeOn(PhotoSide.after, x + dx, y + dy), kind: kind);
        }
        final press = await t.startGesture(w.placeOn(PhotoSide.after, 500, 330), kind: kind);
        await press.moveBy(const Offset(-20, 0));
        await press.moveBy(const Offset(18, 2));
        await t.pumpAndSettle();
        await matches(t, 'line_up_$look');
        await press.up();
      }, skip: skip);
    }
  }

  testWidgets('a comparison at 200 %, and a line-up on a phone', (t) async {
    final w = await open(t, Brightness.light, textScale: 2, isPhone: true, details: false);
    w.active.setMode(CompareMode.overlay);
    await w.load();
    await t.pumpAndSettle();
    await matches(t, 'overlay_phone_200');
    w.active.toggleLineUp();
    await w.load();
    await t.pumpAndSettle();
    await matches(t, 'line_up_phone_200');
  }, skip: skip);

  group('an export', () {
    for (final (mode, size) in const [
      (CompareMode.single, newPhotosBoxSize),
      (CompareMode.sideBySide, newPhotosBoxSize),
      (CompareMode.slider, newPhotosBoxSize),
      (CompareMode.overlay, newPhotosBoxSize),
      (CompareMode.sideBySide, Size(300, 600)),
    ]) {
      final name = 'export_${mode.name}${size == newPhotosBoxSize ? '' : '_tall'}';
      testWidgets(name, (t) async {
        final store = MemoryStore(), data = linedUp(store), module = PhotosModule();
        module.sessionOf('b')
          ..mode = mode
          ..sides[PhotoSide.before] = 'a'
          ..sides[PhotoSide.after] = 'c'
          ..divider.value = 0.4;
        for (final id in ['a', 'c']) {
          await t.runAsync(() => module.exported.hold(data.photo(id)!, store, longSide: 960));
          addTearDown(() => module.exported.release(data.photo(id)!, longSide: 960));
        }
        await pumpPicture(t, data, module: module, size: size);
        final whole = t.binding.renderViews.first.debugLayer! as OffsetLayer;
        final image = whole.toImageSync(t.getRect(find.byType(PhotosPicture)), pixelRatio: 2);
        addTearDown(image.dispose);
        await expectLater(image, matchesGoldenFile('goldens/photos_$name.png'));
      }, skip: skip);
    }
  });

  testWidgets('text at 200 %', (t) async {
    final w = await open(t, Brightness.light, textScale: 2);
    w.active.select(['p1']);
    await t.pumpAndSettle();
    await matches(t, 'wide_200');
  }, skip: skip);

  testWidgets('text at 200 % on a phone, and on the page', (t) async {
    await open(t, Brightness.light, textScale: 2, isPhone: true);
    await matches(t, 'phone_200');
  }, skip: skip);

  testWidgets('text at 200 % on the page', (t) async {
    await open(t, Brightness.light, textScale: 2, inFocusView: false, window: const Size(700, 560));
    await matches(t, 'page_200');
  }, skip: skip);

  testWidgets('a photo that is still syncing, with a notice and a field', (t) async {
    final store = MemoryStore(), data = _house(store);
    store.folder.clear();
    final w = await open(t, Brightness.light, data: data, files: store, details: false, window: const Size(700, 560));
    w.active
      ..refuse('The photo can\'t be reached.')
      ..askText(at(160, 120));
    await t.pumpAndSettle();
    expect(find.byKey(photosTextKey), findsOneWidget);
    await matches(t, 'syncing');
  }, skip: skip);
}
