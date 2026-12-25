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

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ.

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

  for (final brightness in Brightness.values) {
    final look = brightness.name;
    testWidgets('a box on the page, $look', (t) async {
      await open(t, brightness, inFocusView: false, window: const Size(700, 560));
      await matches(t, 'page_$look');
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
