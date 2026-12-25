// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Lining two photos up: the points by mouse, touch and keys, what each event does
// to them, and what is saved in the end.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photos_compare.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_box_photos/src/ui/photos_strip.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

const _mouse = PointerDeviceKind.mouse;
const _touch = PointerDeviceKind.touch;
const _before = PhotoSide.before, _after = PhotoSide.after;

/// Three photos; After was taken from 40 to the right and 20 lower.
PhotosData _house({Map<String, Map<String, Object?>> more = const {}, String caption = ''}) => boxOf(
  photos: [
    for (final (id, date) in const [('one', '2026-05-01'), ('two', '2026-06-01'), ('three', '2026-07-01')])
      photo(
        id,
        date: date,
        marks: [
          mark('pin-$id', 'pin', [
            [100, 100],
          ]),
        ],
        more: {...scaleOf(1), if (id == 'three') 'caption': caption, ...?more[id]},
      ),
  ],
);

Future<PhotosWorld> _open(WidgetTester t, {PhotosData? data, bool touch = false}) async {
  final w = PhotosWorld(t, data ?? _house());
  await w.pump(touch: touch);
  await w.enter();
  await w.key(LogicalKeyboardKey.keyU);
  expect((w.active.mode, w.input.lineUp?.isEmpty), (CompareMode.sideBySide, true));
  return w;
}

/// The same spot on both photos, where the photo before has it at ([x], [y]).
Future<void> _pair(PhotosWorld w, num x, num y, {double off = 0, PointerDeviceKind kind = _mouse}) async {
  await w.click(w.placeOn(_before, x, y), kind: kind);
  await w.click(w.placeOn(_after, x - 40 + off, y - 20), kind: kind);
}

String _bar(WidgetTester t) => t
    .widgetList<Text>(find.descendant(of: find.byKey(photosLineUpBarKey), matching: find.byType(Text)))
    .map((text) => text.data)
    .first!;

bool _canFinish(WidgetTester t) => t.widget<FilledButton>(find.byKey(photosLineUpFinishKey)).onPressed != null;

void _near(PhotoPoint point, num x, num y, [double most = 1]) =>
    expect(point.distanceTo(at(x, y)), lessThan(most), reason: '$point');

void main() {
  testWidgets('it asks for two pairs, and a third to check the fit', (t) async {
    final w = await _open(t), start = w.saved;
    expect(_bar(t), 'Click the same spot on both photos, such as a corner.');
    expect(find.byKey(photosStripKey), findsNothing);
    await w.click(w.placeOn(_before, 60, 60));
    expect(_bar(t), 'Point 1: now click the same spot on After.');
    await w.click(w.placeOn(_after, 20, 40));
    expect((_bar(t), _canFinish(t)), ('Point 2: click another spot on both photos, far from the first.', false));
    await _pair(w, 340, 80);
    expect((_bar(t), _canFinish(t)), ('Finish, or click a third spot on both photos to check the fit.', true));
    expect(find.text('2 points: the fit can\'t be checked'), findsOneWidget);
    await _pair(w, 200, 260, off: 8);
    expect(_bar(t), 'Drag a point to move it, or finish.');
    expect(
      find.textContaining(RegExp(r'^Off by up to [\d.]+ pixels \([\d.]+ cm\)$')),
      findsOneWidget,
    );
    expect(w.saved, start, reason: 'nothing is saved yet');
  });

  testWidgets('Finish lines them up as one step, and changes no mark', (t) async {
    final w = await _open(t), start = w.saved;
    await _pair(w, 60, 60);
    await _pair(w, 340, 80);
    await _pair(w, 200, 260, off: 8);
    final words = w.active.lineUpText;
    await w.click(t.getCenter(find.byKey(photosLineUpFinishKey)));
    expect(w.input.lineUp, isNull);
    expect(find.byKey(photosLineUpBarKey), findsNothing);
    final one = w.saved.photo('one')!, three = w.saved.photo('three')!;
    expect((one.align!.isFrame, three.align!.pairs.length), (true, 3));
    expect(three.alignText(w.saved.unit), words);
    expect(find.textContaining(words!), findsWidgets);
    // The marks and lengths are the photo's own.
    expect(three.marks.map((mark) => mark.json), start.photo('three')!.marks.map((mark) => mark.json));
    expect(three.scale!.metersPerPixel, start.photo('three')!.scale!.metersPerPixel);
    // Both now show the same place at the same place.
    final before = w.active.paneOf(_before)!.toScreen(at(200, 160));
    expect((w.active.paneOf(_after)!.toScreen(at(160, 140)) - before).distance, lessThan(6));
    w.active.undo();
    await w.settle();
    expect(w.saved, start);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('a point is taken again until its match is there, and one beside the photo is none', (t) async {
    final w = await _open(t), points = w.input.lineUp!;
    await w.click(w.placeOn(_before, 60, 60));
    await w.click(w.placeOn(_before, 200, 200));
    expect((points.before.length, points.after.length), (1, 0));
    _near(points.before.single, 200, 200);
    await w.click(w.placeOn(_after, 200, -40));
    expect(points.after, isEmpty);
    // It can begin on After too.
    await w.click(w.placeOn(_after, 160, 180));
    await w.click(w.placeOn(_after, 300, 40));
    expect((points.before.length, points.after.length, points.next), (1, 2, _before));
    expect(_bar(t), 'Point 2: now click the same spot on Before.');
  });

  testWidgets('a point is dragged with a magnifier, and marks stay out of it', (t) async {
    final w = await _open(t), points = w.input.lineUp!;
    await _pair(w, 100, 100);
    await _pair(w, 300, 200);
    final press = await t.startGesture(w.placeOn(_after, 60, 80) + const Offset(3, 2), kind: _mouse);
    await press.moveBy(const Offset(20, 0));
    await press.moveTo(w.placeOn(_after, 90, 100) + const Offset(3, 2));
    await w.settle();
    final dragged = w.input.draggedLineUpPoint!;
    expect((dragged.side, dragged.index), (_after, 0));
    _near(dragged.to, 90, 100, 0.1);
    expect(PhotosLineUpPainter.placesOf(w.active, _after).first, dragged.to);
    final painter = PhotosLineUpPainter(w.active, w.active.paneOf(_after)!, _after, (_) => null);
    void paint(Canvas canvas) => painter.paint(canvas, w.state.areas[_after]!.size);
    expect(paint, paints..clipPath());
    await press.up();
    await w.settle();
    expect(paint, isNot(paints..clipPath()));
    _near(points.after.first, 90, 100, 0.1);
    expect(w.active.selection, isEmpty);
    expect(w.saved, _house());
  });

  testWidgets('by touch: taps make points, a drag beside them pans both', (t) async {
    final w = await _open(t, touch: true), points = w.input.lineUp!;
    expect(_bar(t), startsWith('Tap'));
    await _pair(w, 100, 100, kind: _touch);
    expect(points.pairs, 1);
    await w.wheel(w.placeOn(_before, 200, 150), -300);
    final was = w.placeOn(_before, 200, 150), other = w.placeOn(_after, 200, 150);
    await w.drag([was, was + const Offset(30, 0), was + const Offset(60, 0)], kind: _touch);
    expect(w.placeOn(_before, 200, 150).dx, closeTo(was.dx + 60, 0.5));
    expect(w.placeOn(_after, 200, 150).dx - other.dx, closeTo(w.placeOn(_before, 200, 150).dx - was.dx, 0.01));
    expect((points.before.length, points.after.length), (1, 1));
  });

  testWidgets('the name of a photo is beside it, and ends no line-up', (t) async {
    final w = await _open(t);
    for (final window in const [Size(1000, 700), Size(390, 740)]) {
      await w.pump(window: window);
      final origin = t.getTopLeft(w.surface);
      for (final side in PhotoSide.values) {
        final name = t.getRect(find.byKey(photosSideKey(side)));
        expect(w.state.areas.values.any((area) => area.shift(origin).overlaps(name)), isFalse, reason: '$window');
        await w.click(name.center);
      }
    }
    expect((w.input.lineUp?.isEmpty, w.active.photo!.id), (true, 'three'));
  });

  testWidgets('by keys alone', (t) async {
    final said = announced(t);
    final w = await _open(t), points = w.input.lineUp!;
    await w.key(LogicalKeyboardKey.enter);
    expect(w.input.lineUpCrosshair, isNotNull);
    for (var i = 0; i < 5; i++) {
      await w.key(LogicalKeyboardKey.arrowLeft);
    }
    await w.key(LogicalKeyboardKey.enter);
    expect((points.before.length, points.next), (1, _after));
    expect(said, contains('Point 1: now click the same spot on After.'));
    // It is about there on the other photo.
    await w.key(LogicalKeyboardKey.enter);
    expect(points.pairs, 1);
    _near(points.after.single, points.before.single.x, points.before.single.y);
    // Tab goes to a point, and the arrows move it.
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.tab);
    expect((w.input.lineUpPoint!.side, w.input.lineUpPoint!.index), (_after, 0));
    final was = points.after.single;
    await w.key(LogicalKeyboardKey.arrowUp);
    expect(points.after.single.y, lessThan(was.y));
    await w.key(LogicalKeyboardKey.escape);
    expect(w.input.lineUpPoint, isNull);
    expect(w.input.lineUp, same(points));
    // Enter finishes once there are two.
    for (var i = 0; i < 2; i++) {
      await w.key(LogicalKeyboardKey.enter);
      if (i > 0) break;
      for (var i = 0; i < 9; i++) {
        await w.key(LogicalKeyboardKey.arrowRight);
      }
      await w.key(LogicalKeyboardKey.enter);
    }
    expect(points.pairs, 2);
    await w.key(LogicalKeyboardKey.enter);
    expect((w.input.lineUp, w.saved.photo('three')!.align?.pairs.length), (null, 2));
  });

  group('Finish is refused in words, and the points stay:', () {
    Future<void> refused(PhotosWorld w, String words, {bool isOfPoints = true}) async {
      final points = w.input.lineUp!, start = w.saved;
      expect(_bar(w.t), contains(words), reason: 'it is what is said first');
      expect(find.text('Drag a point to move it.'), isOfPoints ? findsOneWidget : findsNothing);
      expect(_canFinish(w.t), isFalse);
      // By keys it is said again.
      await w.key(LogicalKeyboardKey.enter);
      expect(w.input.lineUp, same(points));
      expect(points.pairs, 2);
      expect((w.active.notice!.isProblem, w.active.notice!.text), (true, w.active.lineUpText));
      expect(w.active.notice!.text, contains(words));
      expect(w.saved, start);
      expect(w.c.canUndo, isFalse);
    }

    testWidgets('points that are too close', (t) async {
      final w = await _open(t);
      await _pair(w, 100, 100);
      await _pair(w, 300, 200);
      await w.drag([w.placeOn(_before, 300, 200), w.placeOn(_before, 200, 150), w.placeOn(_before, 104, 100)]);
      await refused(w, photosRefusalMessage(PhotosRefusalReason.pointsTooClose));
    });

    testWidgets('two that others are lined up without', (t) async {
      final others = [
        for (final (id, more) in [('x', frame), ('y', moved(1, 1))]) photo(id, date: '2026-01-01', more: more),
      ];
      final w = await _open(
        t,
        data: boxOf(
          photos: [
            ...others,
            photo('one', date: '2026-05-01'),
            photo('three', date: '2026-07-01'),
          ],
        ),
      );
      w.active.cancelLineUp();
      w.active
        ..goToOtherSide()
        ..choosePhoto('one')
        ..toggleLineUp();
      await w.settle();
      await _pair(w, 100, 100);
      await _pair(w, 300, 200);
      await refused(w, 'Line one of these up with', isOfPoints: false);
    });
  });

  testWidgets('Reset takes a photo out again', (t) async {
    final w = PhotosWorld(t, _house(more: {'one': frame, 'three': moved(40, 20)}), details: true);
    await w.pump(window: const Size(1300, 900));
    await w.enter();
    expect(find.text('2 points: the fit can\'t be checked'), findsOneWidget);
    Rect place(String text) => t.getRect(find.widgetWithText(OutlinedButton, text));
    final reset = place('Reset line-up'), start = place('Line up two photos');
    await w.click(reset.center);
    expect((w.saved.photo('three')!.align, w.saved.photo('one')!.align), (null, null));
    expect(t.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Reset line-up')).enabled, isFalse);
    expect((place('Reset line-up'), place('Line up two photos')), (reset, start));
    w.active.undo();
    await w.settle();
    expect(w.saved.photo('three')!.align, isNotNull);
    // A double click does it once, and resets nothing.
    await t.tapAt(start.center, kind: _mouse);
    await t.pump(const Duration(milliseconds: 50));
    await t.pump();
    await t.tapAt(start.center, kind: _mouse);
    await w.settle();
    expect((w.active.mode, w.input.lineUp?.isEmpty), (CompareMode.sideBySide, true));
    expect(w.saved.photo('three')!.align, isNotNull);
  });

  group('the points that are placed', () {
    /// [event] with one pair and one point there.
    void row(String name, Future<void> Function(PhotosWorld w) event, {bool stays = false, bool isDragged = false}) {
      testWidgets('${stays ? 'stay through' : 'go with'} $name', (t) async {
        final w = await _open(t), points = w.input.lineUp!, active = w.active;
        await _pair(w, 100, 100);
        await w.click(w.placeOn(_before, 300, 200));
        TestGesture? press;
        if (isDragged) {
          press = await t.startGesture(w.placeOn(_after, 60, 80), kind: _mouse, pointer: 60);
          await press.moveBy(const Offset(20, 0));
          await press.moveBy(const Offset(20, 10));
          expect(w.input.draggedLineUpPoint, isNotNull);
        }
        final was = [...points.before, ...points.after];
        await event(w);
        await w.settle();
        if (stays) {
          expect(active.input.lineUp, same(points));
          expect([...points.before, ...points.after], was);
          expect(active.input.draggedLineUpPoint, isNull);
        } else {
          expect((active.input.lineUp, active.input.isBusy), (null, false));
        }
        await press?.up();
        w.c
          ..readOnly = false
          ..disallowedTypes = const {};
        await w.settle();
        if (stays) expect([...points.before, ...points.after], was, reason: 'the drag is over');
        expect(w.record == null || w.saved.photos.every((photo) => photo.align == null), isTrue);
        expect(w.c.canUndo, isFalse);
        expect(t.takeException(), isNull);
      });
    }

    row('a second finger', (w) async {
      final one = await w.t.startGesture(w.placeOn(_before, 200, 150), kind: _touch, pointer: 71);
      final two = await w.t.startGesture(w.placeOn(_before, 260, 150), kind: _touch, pointer: 72);
      await two.moveBy(const Offset(40, 0));
      await one.up();
      await two.up();
    }, stays: true);
    row('a pointer that is cancelled', (w) async {
      final press = await w.t.startGesture(w.placeOn(_before, 100, 100), kind: _touch, pointer: 81);
      await press.moveBy(const Offset(30, 0));
      await press.moveBy(const Offset(30, 0));
      await press.cancel();
    }, stays: true);
    row(
      'the app losing focus',
      (w) async {
        w.t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await w.settle();
        w.t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      },
      stays: true,
      isDragged: true,
    );
    row('a zoom', (w) => w.wheel(w.placeOn(_before, 200, 150), -300), stays: true);
    row('Escape', (w) => w.key(LogicalKeyboardKey.escape));
    row('Cancel', (w) async => w.click(w.t.getCenter(find.byKey(photosLineUpCancelKey))));
    row('its key', (w) => w.key(LogicalKeyboardKey.keyU));
    row('leaving Focus view', (w) async => w.c.leaveFocusView());
    row('undo', (w) async => w.active.undo());
    row('the page turning read-only', (w) async => w.c.readOnly = true);
    row('the type disallowed', (w) async => w.c.disallowedTypes = {PhotosCodec.id});
    row('the host\'s commit before a page switch', (w) async {
      w.c.commitOpenEditors();
      w.c.leaveFocusView();
    });
    row('the box deleted by sync', (w) async => w.c.applyExternal(w.c.page.removeNode(w.id), save: false));
    row('another photo', (w) async => w.active.choosePhoto('two'));
    row('a swap', (w) async => w.active.swap());
    row('another mode', (w) async => w.active.setMode(CompareMode.slider));
    row('a tool', (w) => w.key(LogicalKeyboardKey.keyL));
  });

  testWidgets('an outside change drops the points and says so', (t) async {
    final w = await _open(t);
    await _pair(w, 100, 100);
    w.outside(_house(caption: 'Changed'));
    await w.settle();
    expect(w.input.lineUp, isNull);
    expect(
      t.widget<Text>(find.descendant(of: find.byKey(photosNoticeKey), matching: find.byType(Text)).first).data,
      'The photos changed, so the line-up you began was dropped.',
    );
    expect(w.saved, _house(caption: 'Changed'));
  });
}
