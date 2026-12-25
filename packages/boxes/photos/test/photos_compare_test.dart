// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two photos compared in Focus view: which ones, how they show, and that their
// views and marks go together.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer, RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photo_pane.dart';
import 'package:noted_box_photos/src/ui/photos_compare.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_box_photos/src/ui/photos_look.dart';
import 'package:noted_box_photos/src/ui/photos_picture.dart';
import 'package:noted_box_photos/src/ui/photos_strip.dart';
import 'package:noted_canvas/noted_canvas.dart' show Command, notedThemeData;

import 'photos_test_support.dart';
import 'photos_ui_support.dart';
import 'pictures_test_support.dart' show DecodedImages;

const _mouse = PointerDeviceKind.mouse;
const _touch = PointerDeviceKind.touch;
const _before = PhotoSide.before, _after = PhotoSide.after;

/// Three dated photos and one without a date, each with a pin and a line that is
/// followed.
PhotosData _house({Map<String, Map<String, Object?>> more = const {}, int count = 4}) => boxOf(
  tracks: [track('t1', 'Crack'), track('t2', 'Door')],
  photos: [
    for (final (index, (id, date)) in const [
      ('one', '2026-05-01'),
      ('two', '2026-06-01'),
      ('three', '2026-07-01'),
      ('none', null),
    ].take(count).indexed)
      photo(
        id,
        date: date,
        marks: [
          mark('pin-$id', 'pin', [
            [100, 100],
          ]),
          line('line-$id', 100 + 10 * index, track: 't1'),
        ],
        more: {...scaleOf(1), ...?more[id]},
      ),
  ],
);

Future<PhotosWorld> _open(
  WidgetTester t, {
  PhotosData? data,
  CompareMode mode = CompareMode.sideBySide,
  bool sealed = false,
  bool details = false,
  Size window = const Size(1000, 700),
  bool touch = false,
}) async {
  final w = PhotosWorld(t, data ?? _house(), sealed: sealed, details: details);
  await w.pump(window: window, touch: touch);
  w.state.session.mode = mode;
  await w.enter();
  return w;
}

(String?, String?) _shown(PhotosWorld w) => (w.active.sight.pair?.before.id, w.active.sight.pair?.after.id);

/// What a point of the photo on [side] is on the surface, from its own corner.
Offset _onSide(PhotosWorld w, PhotoSide side, num x, num y) => w.active.paneOf(side)!.toScreen(at(x, y));

void _expectNear(Offset actual, Offset expected) =>
    expect((actual - expected).distance, lessThan(0.01), reason: '$actual, $expected');

void main() {
  group('which photos', () {
    testWidgets('"Compare photos" opens the first and the newest side by side', (t) async {
      final w = PhotosWorld(t, _house());
      await w.pump();
      await w.click(t.getCenter(find.byKey(photosOpenButtonKey)));
      expect((w.c.focusViewId, w.active.mode), (w.id, CompareMode.sideBySide));
      expect(_shown(w), ('one', 'three'));
      expect(find.text('Before · 2026-05-01'), findsOneWidget);
      expect(find.text('After · 2026-07-01'), findsOneWidget);
      // A comparison the user picked stays.
      w.active.setMode(CompareMode.overlay);
      w.c.leaveFocusView();
      await w.settle();
      await w.click(t.getCenter(find.byKey(photosOpenButtonKey)));
      expect(w.active.mode, CompareMode.overlay);
    });

    testWidgets('one photo opens alone, and has nothing to compare', (t) async {
      // The mode is of a comparison whose other photo is gone.
      final w = await _open(t, data: _house(count: 1));
      expect((w.active.mode, w.active.photo!.id, w.state.otherPane), (CompareMode.single, 'one', null));
      for (final mode in CompareMode.values.skip(1)) {
        w.active.setMode(mode);
      }
      await w.settle();
      expect((w.active.mode, w.active.canCompare, w.state.otherPane), (CompareMode.single, false, null));
      w.active.toggleLineUp();
      expect(w.input.lineUp, isNull);
    });

    testWidgets('the strip picks the photo that is worked on, and says which ones are compared', (t) async {
      final w = await _open(t);
      expect(w.active.photo!.id, 'three');
      Finder tile(String id) => find.byKey(photosTileKey(id));
      expect(find.descendant(of: tile('one'), matching: find.text('Before')), findsOneWidget);
      expect(find.descendant(of: tile('three'), matching: find.text('After')), findsOneWidget);
      await w.click(t.getCenter(tile('two')));
      expect((_shown(w), w.active.photo!.id), (('one', 'two'), 'two'));
      // The other one of the two is worked on, and stays where it is.
      await w.click(t.getCenter(tile('one')));
      expect((_shown(w), w.active.photo!.id, w.active.sight.side), (('one', 'two'), 'one', _before));
      await w.click(t.getCenter(tile('none')));
      expect(_shown(w), ('none', 'two'));
      expect(find.text('Before · No date'), findsOneWidget);
      // One that is deleted makes way for the first.
      w.active.setMode(CompareMode.sideBySide);
      w.active.edit((commands) => commands.deletePhoto('none'));
      await w.settle();
      expect(_shown(w), ('one', 'two'));
    });

    testWidgets('Page Up and Page Down pass the other photo, and X and B change sides', (t) async {
      final w = await _open(t);
      await w.key(LogicalKeyboardKey.pageUp);
      expect(_shown(w), ('one', 'two'));
      await w.key(LogicalKeyboardKey.pageUp);
      expect(_shown(w), ('one', 'two'), reason: 'the one before it is the other photo');
      await w.key(LogicalKeyboardKey.keyX);
      expect((_shown(w), w.active.photo!.id), (('two', 'one'), 'two'));
      await w.key(LogicalKeyboardKey.keyB);
      expect((_shown(w), w.active.photo!.id), (('two', 'one'), 'one'));
      await w.key(LogicalKeyboardKey.pageDown);
      expect(_shown(w), ('two', 'three'), reason: 'over the other one');
    });

    testWidgets('each digit has its mode', (t) async {
      final w = await _open(t, mode: CompareMode.single);
      expect(w.state.otherPane, isNull);
      for (final (key, mode) in [
        (LogicalKeyboardKey.digit2, CompareMode.sideBySide),
        (LogicalKeyboardKey.digit3, CompareMode.slider),
        (LogicalKeyboardKey.digit4, CompareMode.overlay),
        (LogicalKeyboardKey.digit1, CompareMode.single),
      ]) {
        await w.key(key);
        expect((w.active.mode, w.state.otherPane == null), (mode, mode == CompareMode.single));
      }
    });
  });

  group('the first and the newest', () {
    Future<void> date(PhotosWorld w, String id, String date) async {
      w.active.edit((commands) => commands.setDate(id, PhotoDate.tryParse(date)));
      await w.settle();
    }

    testWidgets('are compared however the user goes through the photos to date them', (t) async {
      final w = await _open(
        t,
        data: boxOf(photos: [for (final id in ['a', 'b', 'c']) photo(id)]),
        details: true,
        window: const Size(1300, 900),
      );
      final next = find.text('Next photo without a date');
      expect((_shown(w), w.active.photo!.id), (('a', 'c'), 'c'));
      await date(w, 'c', '2026-09-20');
      await w.click(t.getCenter(next));
      expect((_shown(w), w.active.photo!.id), (('a', 'c'), 'a'));
      await date(w, 'a', '2026-01-10');
      await w.click(t.getCenter(next));
      expect((_shown(w), w.active.photo!.id), (('b', 'c'), 'b'), reason: 'it shows while it is worked on');
      await date(w, 'b', '2026-05-12');
      expect(_shown(w), ('b', 'c'));
      await w.key(LogicalKeyboardKey.pageDown);
      expect(_shown(w), ('b', 'c'), reason: 'there is none after it but the other one');
      await w.key(LogicalKeyboardKey.pageUp);
      expect((_shown(w), w.active.photo!.id), (('a', 'c'), 'a'));
      expect(w.state.session.sides, isEmpty);
    });

    testWidgets('give way to a photo that was gone to, once its tile is pressed', (t) async {
      final w = await _open(t);
      await w.key(LogicalKeyboardKey.pageUp);
      expect((_shown(w), w.state.session.sides.length), (('one', 'two'), 0));
      await w.click(t.getCenter(find.byKey(photosTileKey('two'))));
      expect((_shown(w), w.active.photo!.id), (('one', 'two'), 'two'));
      // Going on shows others in its place, and it is one of the two again after.
      await w.key(LogicalKeyboardKey.pageDown);
      expect(_shown(w), ('one', 'three'));
      await w.key(LogicalKeyboardKey.keyB);
      expect(_shown(w), ('one', 'three'));
      await w.key(LogicalKeyboardKey.keyB);
      await w.key(LogicalKeyboardKey.pageUp);
      expect((_shown(w), w.state.session.visit), (('one', 'two'), null));
      expect(w.state.session.sides[_after], 'two');
    });

    testWidgets('follow the dates, but for the photo that is worked on and one that was picked', (t) async {
      final w = await _open(t);
      await date(w, 'three', '2026-05-15');
      expect((_shown(w), w.active.photo!.id), (('one', 'three'), 'three'), reason: 'it stays while it is worked on');
      await w.mode(CompareMode.single);
      await w.mode(CompareMode.sideBySide);
      expect(_shown(w), ('one', 'two'));
      await w.click(t.getCenter(find.byKey(photosTileKey('none'))));
      expect(_shown(w), ('one', 'none'));
      await date(w, 'two', '2026-01-01');
      expect(_shown(w), ('two', 'none'), reason: 'the one that wasn\'t picked still follows');
    });
  });

  testWidgets('the page shows the newest photo by its date and caption after each comparison', (t) async {
    final semantics = t.ensureSemantics();
    final w = await _open(t, data: _house(more: {'three': {'caption': 'North wall'}}));
    for (final mode in CompareMode.values) {
      await w.enter();
      await w.mode(mode);
      w.active.choosePhoto('one');
      await w.settle();
      w.c.leaveFocusView();
      await w.settle();
      expect(w.line, '2026-07-01 · North wall', reason: mode.name);
      for (final side in PhotoSide.values) {
        expect(find.textContaining(side.label), findsNothing, reason: mode.name);
      }
      expect((w.pane.photo.id, w.state.otherPane, w.state.areas.length), ('three', null, 0), reason: mode.name);
      final summary = t.getSemantics(w.surface).label;
      expect(summary, allOf(contains('2026-07-01'), isNot(contains('ined up')), isNot(contains('Worked on'))));
    }
    semantics.dispose();
  });

  testWidgets('a pen on one photo moves nothing that fingers have on the other', (t) async {
    // Only looked at, where the pen is one more finger.
    final w = await _open(t, mode: CompareMode.sideBySide, sealed: true);
    final origin = t.getTopLeft(w.surface), before = w.state.areas[_before]!, after = w.state.areas[_after]!;
    final one = await t.startGesture(origin + before.center, kind: _touch, pointer: 1);
    final two = await t.startGesture(origin + before.center + const Offset(80, 0), kind: _touch, pointer: 2);
    await two.moveBy(const Offset(40, 0));
    await w.settle();
    final scale = w.pane.viewport.scale;
    final pen = await t.startGesture(origin + after.center, kind: PointerDeviceKind.stylus, pointer: 3);
    await two.moveBy(const Offset(1, 0));
    await w.settle();
    expect(w.pane.viewport.scale, closeTo(scale, scale * 0.05));
    for (final pointer in [pen, one, two]) {
      await pointer.up();
    }
    await w.settle();
  });

  testWidgets('a pen that comes while a finger pans draws where it is, and nothing jumps', (t) async {
    // Photos of another form have another scale.
    final w = await _open(t, data: _house(more: {'three': {'width': 150, 'height': 400}}));
    await w.wheel(w.placeOn(_before, 200, 150), -600);
    await w.tool(PhotosTool.pan);
    final finger = await t.startGesture(w.placeOn(_before, 200, 150), kind: _touch, pointer: 1);
    await finger.moveBy(const Offset(30, 0));
    await w.settle();
    final center = w.active.paneOf(_before)!.viewport.center;
    final at = t.getTopLeft(w.surface) + w.state.areas[_after]!.center;
    final pen = await t.startGesture(at, kind: PointerDeviceKind.stylus, pointer: 2);
    await finger.moveBy(const Offset(5, 0));
    await w.settle();
    expect(w.active.paneOf(_before)!.viewport.center.distanceTo(center), lessThan(0.01));
    final start = w.active.paneOf(_after)!.viewport.center;
    await pen.moveBy(const Offset(20, 0));
    await w.settle();
    final moved = w.active.paneOf(_after)!;
    expect(start.x - moved.viewport.center.x, closeTo(20 / moved.viewport.scale, 0.5));
    await pen.up();
    await finger.up();
    await w.settle();
    expect(w.c.canUndo, isFalse);
  });

  group('side by side', () {
    testWidgets('is beside each other in a wide view, and below each other in a tall one', (t) async {
      final w = await _open(t);
      Rect area(PhotoSide side) => w.state.areas[side]!;
      expect((area(_before).left, area(_before).size), (0, area(_after).size));
      expect(area(_after).left, greaterThan(area(_before).right));
      await w.pump(window: const Size(390, 800), touch: true);
      expect((area(_after).left, area(_before).size), (0, area(_after).size));
      expect(area(_after).top, greaterThan(area(_before).bottom));
      expect(area(_before).width, 390);
    });

    testWidgets('one photo moves with the other by its share', (t) async {
      final w = await _open(
        t,
        data: _house(
          more: {
            'three': {'width': 800, 'height': 600},
          },
        ),
      );
      final start = w.active.paneOf(_before)!.viewport.scale;
      await w.wheel(w.placeOn(_after, 600, 150), -300, kind: _mouse);
      expect(w.active.paneOf(_before)!.viewport.scale, greaterThan(start * 1.2));
      // The same share of each: the one is half as large.
      _expectNear(_onSide(w, _before, 300, 75), _onSide(w, _after, 600, 150));
      _expectNear(_onSide(w, _before, 100, 200), _onSide(w, _after, 200, 400));
      await w.wheel(w.placeOn(_before, 100, 200), -200, kind: _mouse);
      _expectNear(_onSide(w, _before, 100, 200), _onSide(w, _after, 200, 400));
      w.active.fit();
      await w.settle();
      expect(w.active.paneOf(_before)!.viewport.scale, start);
      // It is as the user left it, after a look at one photo.
      await w.wheel(w.placeOn(_after, 600, 150), -300, kind: _mouse);
      final left = _onSide(w, _before, 300, 75);
      await w.mode(CompareMode.single);
      await w.mode(CompareMode.sideBySide);
      _expectNear(_onSide(w, _before, 300, 75), left);
    });

    testWidgets('lined-up photos move through the frame', (t) async {
      final w = await _open(t, data: _house(more: {'one': frame, 'three': moved(40, 20)}));
      void same() {
        // (100, 100) of After is at (140, 120) of Before.
        _expectNear(_onSide(w, _before, 140, 120), _onSide(w, _after, 100, 100));
        _expectNear(_onSide(w, _before, 340, 220), _onSide(w, _after, 300, 200));
      }

      same();
      await w.wheel(w.placeOn(_after, 200, 100), -300, kind: _mouse);
      same();
      await w.tool(PhotosTool.pan);
      await w.drag([w.placeOn(_before, 200, 100), w.placeOn(_before, 230, 130), w.placeOn(_before, 240, 140)]);
      same();
    });

    testWidgets('two fingers on one photo zoom both, and change nothing else', (t) async {
      final w = await _open(t), was = w.active.photo, scale = w.pane.viewport.scale;
      final at = w.placeOn(_before, 200, 150);
      final one = await t.startGesture(at, kind: _touch, pointer: 7);
      // The other finger is over the other photo.
      final two = await t.startGesture(w.placeOn(_after, 20, 150), kind: _touch, pointer: 8);
      await two.moveBy(const Offset(100, 0));
      await two.moveBy(const Offset(100, 0));
      await one.up();
      await two.up();
      await w.settle();
      expect(w.pane.viewport.scale, greaterThan(scale * 1.1));
      expect(w.active.paneOf(_before)!.viewport.scale, w.active.paneOf(_after)!.viewport.scale);
      expect(w.active.photo, same(was));
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('a press on the other photo works on that one', (t) async {
      final w = await _open(t);
      await w.click(w.placeOn(_before, 100, 100));
      expect((w.active.photo!.id, w.active.selection.single), ('one', 'pin-one'));
      await w.tool(PhotosTool.pin);
      await w.click(w.placeOn(_after, 200, 200));
      expect(w.active.photo!.id, 'three');
      final pin = w.saved.photo('three')!.marks.last;
      expect(pin.points.single.distanceTo(at(200, 200)), lessThan(1.5));
      await w.tool(PhotosTool.line);
      await w.drag([w.placeOn(_before, 50, 200), w.placeOn(_before, 100, 220), w.placeOn(_before, 150, 200)]);
      expect(w.active.photo!.id, 'one');
      final points = w.saved.photo('one')!.marks.last.points;
      expect(points.first.distanceTo(at(50, 200)), lessThan(1.5));
      expect(points.last.distanceTo(at(150, 200)), lessThan(1.5));
      // A drag moves a mark there too.
      await w.tool(PhotosTool.select);
      await w.drag([w.placeOn(_after, 100, 100), w.placeOn(_after, 130, 100), w.placeOn(_after, 150, 120)]);
      expect(w.saved.mark('pin-three')!.points.single.distanceTo(at(150, 120)), lessThan(1.5));
    });

    testWidgets('a finger that is held selects on the photo it is on', (t) async {
      final w = await _open(t);
      final press = await t.startGesture(w.placeOn(_before, 100, 100), kind: _touch);
      await t.pump(const Duration(milliseconds: 600));
      await press.up(timeStamp: const Duration(milliseconds: 700));
      await w.settle();
      expect((w.active.photo!.id, w.active.selection.single), ('one', 'pin-one'));
    });

    testWidgets('a mark on a lined-up photo is kept where it is on the photo itself', (t) async {
      final w = await _open(t, data: _house(more: {'one': frame, 'three': moved(40, 20)}));
      await w.tool(PhotosTool.pin);
      await w.click(w.placeOn(_after, 210, 140));
      expect(w.saved.photo('three')!.marks.last.points.single.distanceTo(at(210, 140)), lessThan(1.5));
      final surface = t.getTopLeft(w.surface) + w.state.areas[_after]!.topLeft;
      expect((w.placeOn(_after, 210, 140) - surface - _onSide(w, _before, 250, 160)).distance, lessThan(0.01));
    });

    testWidgets('a label is typed over the photo it is on', (t) async {
      final w = await _open(t);
      await w.click(w.placeOn(_after, 100, 100));
      await w.key(LogicalKeyboardKey.enter);
      final field = t.getRect(find.byType(EditableText).last);
      expect(field.overlaps(w.state.areas[_after]!.shift(t.getTopLeft(w.surface))), isTrue);
      expect(field.left, greaterThan(w.state.areas[_after]!.left));
    });

    testWidgets('the name of a photo works on that one', (t) async {
      // A press on the photos picks none there.
      final w = await _open(t, mode: CompareMode.overlay);
      await w.click(t.getCenter(find.byKey(photosSideKey(_before))));
      expect((w.active.photo!.id, w.active.mode), ('one', CompareMode.overlay));
      expect(w.saved, _house());
    });
  });

  group('slider and overlay', () {
    for (final mode in [CompareMode.slider, CompareMode.overlay]) {
      testWidgets('${mode.name}: a tool that makes marks shows one photo and says why', (t) async {
        final w = await _open(t, mode: mode);
        await w.key(LogicalKeyboardKey.keyP);
        expect((w.active.mode, w.active.tool), (CompareMode.single, PhotosTool.pin));
        expect(find.textContaining('Marks are made on one photo'), findsOneWidget);
        await w.click(t.getCenter(find.byKey(photosNoticeActionKey)));
        expect(w.active.mode, mode);
      });

      testWidgets('${mode.name}: a drag pans both, and no press selects', (t) async {
        final w = await _open(t, mode: mode);
        await w.wheel(w.middle, -300);
        final before = _onSide(w, _before, 100, 100), after = _onSide(w, _after, 100, 100);
        await w.drag([
          w.middle + const Offset(80, 60),
          w.middle + const Offset(100, 80),
          w.middle + const Offset(110, 90),
        ]);
        final by = _onSide(w, _before, 100, 100) - before;
        expect(by.dx, greaterThan(20));
        _expectNear(_onSide(w, _after, 100, 100) - after, by);
        await w.click(w.placeOn(_after, 100, 100));
        expect(w.active.selection, isEmpty);
        expect(w.c.canUndo, isFalse);
      });
    }

    testWidgets('the divider: a drag, its keys, and what a screen reader does', (t) async {
      final semantics = t.ensureSemantics();
      final w = await _open(t, mode: CompareMode.slider), divider = w.state.session.divider;
      final width = t.getSize(w.surface).width;
      final handle = find.descendant(of: find.byKey(photosDividerKey), matching: find.byType(GestureDetector));
      await t.dragFrom(t.getCenter(handle), Offset(-width / 4, 0), kind: _mouse);
      await w.settle();
      expect(divider.value, closeTo(0.25, 0.01));
      expect(t.getCenter(handle).dx, closeTo(t.getTopLeft(w.surface).dx + divider.value * width, 0.5));
      divider.value = 0.5;
      await w.settle();
      await w.key(LogicalKeyboardKey.arrowRight);
      expect(divider.value, closeTo(0.51, 1e-9), reason: 'a drag gives it the keyboard');
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await w.key(LogicalKeyboardKey.arrowLeft);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(divider.value, closeTo(0.41, 1e-9));
      await w.key(LogicalKeyboardKey.end);
      await w.key(LogicalKeyboardKey.arrowRight);
      expect(divider.value, 1);
      final node = find.semantics.byLabel('Divider between Before and After');
      expect(node, isSemantics(isSlider: true, value: '100 %', hasIncreaseAction: true, hasDecreaseAction: true));
      t.semantics.decrease(node);
      await w.settle();
      expect(divider.value, closeTo(0.95, 1e-9));
      semantics.dispose();
    });

    testWidgets('each photo shows on its side of the divider', (t) async {
      final w = await _open(t, mode: CompareMode.slider);
      w.state.session.divider.value = 0.3;
      await w.settle();
      final width = t.getSize(w.surface).width;
      final clips = [
        for (final clip in t.widgetList<ClipRect>(find.byType(ClipRect)))
          if (clip.clipper case final PhotosDividerClip clipper) (clipper.side, clipper.getClip(Size(width, 100))),
      ];
      expect(clips, [
        (_before, Rect.fromLTRB(0, 0, width * 0.3, 100)),
        (_after, Rect.fromLTRB(width * 0.3, 0, width, 100)),
      ]);
    });

    testWidgets('the strength: its slider, its keys and its words', (t) async {
      final semantics = t.ensureSemantics();
      final w = await _open(t, mode: CompareMode.overlay), strength = w.state.session.strength;
      double shown() => t.widget<Opacity>(find.descendant(of: w.surface, matching: find.byType(Opacity))).opacity;
      expect((strength.value, shown()), (0.5, 0.5));
      final node = find.semantics.byLabel('How much of After shows');
      expect(node, isSemantics(isSlider: true, value: '50 %', hasIncreaseAction: true));
      await t.drag(find.byKey(photosStrengthKey), const Offset(200, 0));
      await w.settle();
      expect(strength.value, greaterThan(0.6));
      expect(shown(), strength.value);
      final last = strength.value;
      Focus.of(
        t.element(
          find.descendant(of: find.byKey(photosStrengthKey), matching: find.byType(CompositedTransformTarget)).first,
        ),
      ).requestFocus();
      await w.settle();
      await w.key(LogicalKeyboardKey.arrowLeft);
      expect(strength.value, lessThan(last));
      semantics.dispose();
    });

    testWidgets('the marks of Before are dashed over each other, and in no other mode', (t) async {
      final w = await _open(t, mode: CompareMode.overlay);
      expect((w.active.paneOf(_before)!.isDashed, w.active.paneOf(_after)!.isDashed), (true, false));
      expect(w.active.paneOf(_before)!.laid.every((mark) => mark.shape.isDashed), isTrue);
      expect(w.active.paneOf(_after)!.laid.any((mark) => mark.shape.isDashed), isFalse);
      expect(w.line, contains('Dashed: Before'));
      await w.mode(CompareMode.sideBySide);
      expect(w.active.paneOf(_before)!.laid.any((mark) => mark.shape.isDashed), isFalse);
      expect(w.line, 'Not lined up');
    });

    testWidgets('a click on a slider gives it the arrow keys, not the photo', (t) async {
      final w = await _open(t, mode: CompareMode.slider), session = w.state.session;
      final handle = find.descendant(of: find.byKey(photosDividerKey), matching: find.byType(GestureDetector));
      await w.click(w.middle + const Offset(120, 0));
      await w.click(t.getCenter(handle));
      await w.key(LogicalKeyboardKey.arrowLeft);
      expect(session.divider.value, closeTo(0.49, 1e-9));
      await w.mode(CompareMode.overlay);
      await w.wheel(w.middle, -300);
      await w.click(w.middle);
      expect(w.hasFocus, isTrue);
      await w.click(t.getCenter(find.byKey(photosStrengthKey)));
      final strength = session.strength.value, place = w.pane.viewport;
      await w.key(LogicalKeyboardKey.arrowRight);
      expect(session.strength.value, greaterThan(strength));
      expect(w.pane.viewport, place);
      // The photo has it again after a press there.
      await w.click(w.middle);
      expect(w.hasFocus, isTrue);
    });

    testWidgets('no line covers a length of the other photo, on the screen and in a picture', (t) async {
      // The letters of a test are so wide that they hide the arrow.
      await t.runAsync(loadFonts);
      PhotosData crossed([PhotoPoint? at]) => boxOf(
        photos: [
          photo('a', date: '2026-05-01', marks: [mark('crack', 'line', [[100, 150], [200, 150]], {'label': 'Crack'})]),
          photo(
            'b',
            date: '2026-07-01',
            marks: [
              if (at != null) mark('arrow', 'arrow', [[at.x - 145, at.y], [at.x + 145, at.y]], {'color': 'yellow'}),
            ],
          ),
        ],
      );
      // How many pixels of the arrow are in the length, and in all.
      Future<(int, int)> yellow(Rect length) async {
        final whole = t.binding.renderViews.first.debugLayer! as OffsetLayer;
        final image = whole.toImageSync(Offset.zero & t.view.physicalSize);
        final data = (await t.runAsync(() => image.toByteData()))!;
        var inside = 0, all = 0;
        for (var i = 0; i < image.width * image.height; i++) {
          // Its edges are mixed with what is around it.
          if (data.getUint8(i * 4) < 200 || data.getUint8(i * 4 + 1) < 180 || data.getUint8(i * 4 + 2) > 130) continue;
          all++;
          if (length.contains(Offset(i % image.width + 0.5, (i ~/ image.width) + 0.5))) inside++;
        }
        image.dispose();
        return (inside, all);
      }

      var w = await _open(t, data: crossed(), mode: CompareMode.overlay);
      final pane = w.active.paneOf(_before)!, at = pane.toPhoto(pane.laid.single.tagArea!.center);
      await t.pumpWidget(const SizedBox());
      w = await _open(t, data: crossed(at), mode: CompareMode.overlay);
      final (inside, all) = await yellow(w.active.paneOf(_before)!.laid.single.tagArea!.shift(t.getTopLeft(w.surface)));
      expect(all, greaterThan(100));
      expect(inside, 0);
      await t.pumpWidget(const SizedBox());

      final module = PhotosModule();
      module.sessionOf('b').mode = CompareMode.overlay;
      PhotosPictureLayout layoutOf(PhotosData data) {
        final layout = PhotosPictureLayout(
          data,
          module.subjectOf('b', data),
          newPhotosBoxSize,
          PhotosLook.ofPicture(notedThemeData(Brightness.light)),
        );
        addTearDown(layout.dispose);
        return layout;
      }

      final under = layoutOf(crossed()).panes.first.$1;
      final data = crossed(under.toPhoto(under.laid.single.tagArea!.center));
      final (before, area) = layoutOf(data).panes.first;
      await pumpPicture(t, data, module: module);
      final shift = t.getTopLeft(find.byType(PhotosPicture)) + area.topLeft;
      final (hidden, drawn) = await yellow(before.laid.single.tagArea!.shift(shift));
      expect(drawn, greaterThan(100));
      expect(hidden, 0);
    });

    testWidgets('no length covers one of the other photo', (t) async {
      final w = await _open(t, mode: CompareMode.overlay);
      for (final photo in ['one', 'three']) {
        w.active.choosePhoto(photo);
        await w.settle();
        final after = [for (final mark in w.active.paneOf(_after)!.laid) ?mark.tagArea];
        final before = [for (final mark in w.active.paneOf(_before)!.laid) ?mark.tagArea];
        expect((before.length, after.length), (1, 1));
        expect(before.single.inflate(3).overlaps(after.single), isFalse);
      }
    });

    testWidgets('a move of the divider or the strength draws, decodes and lays out nothing', (t) async {
      final images = DecodedImages();
      for (final mode in [CompareMode.slider, CompareMode.overlay]) {
        final store = MemoryStore();
        final data = _house(
          more: {
            for (final (index, id) in ['one', 'three'].indexed)
              id: {'file': store.keep(pngOf(400, 300, (_, _) => Color(0xFF000000 + index)))},
          },
        );
        final w = PhotosWorld(t, data, store: store);
        await w.pump();
        w.state.session.mode = mode;
        await w.enter();
        await w.load();
        final made = images.made;
        expect(made, greaterThan(0));
        final paints = PhotoPanePainter.paints, marks = LaidMark.made;
        final value = mode == CompareMode.slider ? w.state.session.divider : w.state.session.strength;
        for (var i = 0; i < 20; i++) {
          value.value = i / 20;
          await t.pump();
        }
        await w.load();
        expect((PhotoPanePainter.paints - paints, LaidMark.made - marks), (0, 0), reason: mode.name);
        expect(images.made, made);
        await t.pumpWidget(const SizedBox());
      }
    });
  });

  testWidgets('an edit of one photo draws the other one no more', (t) async {
    final w = await _open(t);
    final other = w.active.paneOf(_before), paints = PhotoPanePainter.paints;
    w.active
      ..select(['pin-three'])
      ..deleteSelection();
    await w.settle();
    expect(w.active.paneOf(_before), same(other));
    expect(PhotoPanePainter.paints - paints, 1);
  });

  testWidgets('a row of the followed marks goes to its photo and mark, in each mode', (t) async {
    for (final (mode, after) in [
      (CompareMode.sideBySide, CompareMode.sideBySide),
      (CompareMode.slider, CompareMode.single),
      (CompareMode.overlay, CompareMode.single),
    ]) {
      final w = await _open(t, mode: mode, details: true, window: const Size(1200, 700));
      await w.click(t.getCenter(find.text('Followed')));
      await w.click(t.getCenter(find.textContaining('110').first));
      expect(
        (w.active.photo!.id, w.active.selection.single, w.active.mode),
        ('two', 'line-two', after),
        reason: mode.name,
      );
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a photo that is only looked at is compared too, and changes nothing', (t) async {
    final w = await _open(t, mode: CompareMode.single, sealed: true);
    expect(w.state.active, isNull);
    await w.click(t.getCenter(find.byKey(photosModeMenuKey)));
    await t.pumpAndSettle();
    await w.click(t.getCenter(find.text('Side by side').last));
    await t.pumpAndSettle();
    expect((w.state.session.mode, w.state.areas.length), (CompareMode.sideBySide, 2));
    final scale = w.state.otherPane!.viewport.scale;
    await w.wheel(w.middle + const Offset(100, 0), -300);
    expect(w.state.otherPane!.viewport.scale, greaterThan(scale));
    expect(w.state.pane!.viewport.scale, w.state.otherPane!.viewport.scale);
    await w.click(t.getCenter(find.byKey(photosSideKey(_before))));
    expect(w.state.session.photoId, 'one');
    expect(w.saved, _house());
  });

  testWidgets('a screen reader hears both photos and whether they are lined up', (t) async {
    final semantics = t.ensureSemantics();
    final w = await _open(t, data: _house(more: {'one': frame, 'three': moved(40, 20)}));
    final label = t.getSemantics(w.surface).label;
    expect(
      label,
      allOf(
        contains('Side by side'),
        contains('Before: Photo 1 of 4, 2026-05-01'),
        contains('After: Photo 3 of 4, 2026-07-01'),
        contains('Worked on: After'),
        contains('Lined up. 2 points: the fit can\'t be checked'),
      ),
    );
    semantics.dispose();
  });

  testWidgets('each command does what its key does, and is off when there is nothing to do', (t) async {
    final w = await _open(t, mode: CompareMode.single);
    Command command(String id) => w.canvas.currentState!.commands[id]!;
    expect(command(PhotosCommandIds.swap).enabled, isFalse);
    expect(command(PhotosCommandIds.otherSide).enabled, isFalse);
    expect(command(PhotosCommandIds.resetLineUp).enabled, isFalse);
    for (final mode in CompareMode.values.reversed) {
      command(PhotosCommandIds.mode(mode)).run();
      await w.settle();
      expect((w.active.mode, command(PhotosCommandIds.mode(mode)).checked), (mode, true));
      expect(command(PhotosCommandIds.mode(mode)).tooltip, isNotEmpty);
    }
    command(PhotosCommandIds.lineUp).run();
    await w.settle();
    expect((w.active.mode, w.input.lineUp?.isEmpty), (CompareMode.sideBySide, true));
    command(PhotosCommandIds.lineUp).run();
    await w.settle();
    expect(w.input.lineUp, isNull);
    command(PhotosCommandIds.swap).run();
    command(PhotosCommandIds.otherSide).run();
    await w.settle();
    expect((_shown(w), w.active.photo!.id), (('three', 'one'), 'one'));
    // One photo has nothing to compare.
    w.outside(_house(count: 1));
    await w.settle();
    for (final id in [PhotosCommandIds.mode(CompareMode.slider), PhotosCommandIds.lineUp, PhotosCommandIds.swap]) {
      expect(command(id).enabled, isFalse, reason: id);
    }
  });

  testWidgets('in a narrow window the whole line shows, and the names cover no photo', (t) async {
    // Its length is in the letters of the app.
    await t.runAsync(loadFonts);
    final points = alignOf([
      ([0, 0], [10, 10]),
      ([300, 0], [312, 14]),
      ([100, 200], [111, 205]),
    ]);
    // Of one that was matched through another photo.
    final through = alignOf([
      ([0, 0], [10.123, 10]),
      ([300, 0], [312, 14]),
      ([100, 200], [111, 205]),
    ]);
    final w = await _open(
      t,
      data: _house(more: {'one': through, 'two': frame, 'three': points}),
      window: const Size(420, 760),
      touch: true,
    );
    for (final mode in CompareMode.values.skip(1)) {
      await w.mode(mode);
      expect(w.line, matches(r'to the lined-up photos\. Off by up to [\d.]+ pixels \([\d.]+ cm\)$'));
      final line = find.descendant(of: find.byKey(photosLineKey), matching: find.byType(RichText)).first;
      expect(t.renderObject<RenderParagraph>(line).didExceedMaxLines, isFalse, reason: '${mode.name} ${t.getSize(line)} ${w.line}');
      final origin = t.getTopLeft(w.surface);
      final photos = mode == CompareMode.sideBySide
          ? [for (final area in w.state.areas.values) area.shift(origin)]
          : [t.getRect(w.surface)];
      for (final side in PhotoSide.values) {
        final name = t.getRect(find.byKey(photosSideKey(side)));
        expect(photos.any(name.overlaps), isFalse, reason: '${mode.name} ${side.name}');
      }
    }
  });

  testWidgets('the comparison is never saved', (t) async {
    final w = await _open(t), record = w.record;
    for (final mode in CompareMode.values) {
      await w.mode(mode);
    }
    w.active
      ..setMode(CompareMode.slider)
      ..swap()
      ..goToOtherSide();
    w.state.session.divider.value = 0.2;
    await w.wheel(w.middle, -200);
    w.c.leaveFocusView();
    await w.settle();
    expect(w.record, same(record));
    expect(w.c.canUndo, isFalse);
  });
}
