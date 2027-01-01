// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photo_pane.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_box_photos/src/ui/photos_detail_controls.dart';
import 'package:noted_box_photos/src/ui/photos_details.dart';
import 'package:noted_box_photos/src/ui/photos_overlay.dart';
import 'package:noted_box_photos/src/ui/photos_strip.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

// What each event does to what is under way, and each way to make a mark and to
// change it: mouse, pen, touch and keys.

const _mouse = PointerDeviceKind.mouse;
const _touch = PointerDeviceKind.touch;
const _pen = PointerDeviceKind.stylus;

/// Three photos, the first with a pin and a line, and a pin to delete.
PhotosData _house({
  List<List<num>> pin = const [
    [100, 100],
  ],
  bool hasLine = true,
}) => boxOf(
  tracks: [track('t1', 'Crack')],
  photos: [
    photo(
      'one',
      date: '2026-05-01',
      marks: [
        mark('pin', 'pin', pin),
        if (hasLine)
          mark('line', 'line', [
            [200, 200],
            [300, 200],
          ]),
        mark(
          'extra',
          'pin',
          [
            [350, 50],
          ],
          {'number': 7},
        ),
      ],
    ),
    photo(
      'two',
      date: '2026-06-01',
      marks: [
        mark('far', 'pin', [
          [10, 10],
        ]),
      ],
    ),
    photo('three'),
  ],
);

Future<PhotosWorld> _open(
  WidgetTester t, {
  PhotosData? data,
  String photo = 'one',
  bool details = false,
  ValueListenable<bool>? pencilOnly,
}) async {
  final w = PhotosWorld(t, data ?? _house(), details: details, pencilOnly: pencilOnly);
  await w.pump();
  await w.enter();
  w.active.choosePhoto(photo);
  await w.settle();
  return w;
}

PhotoMark? _mark(PhotosWorld w, String id) => w.saved.mark(id);
PhotoPoint _pinAt(PhotosWorld w) => _mark(w, 'pin')!.points.single;
Photo _one(PhotosWorld w) => w.saved.photo('one')!;

/// The marks of the first photo that weren't there at the start.
List<PhotoMark> _added(PhotosWorld w) => [
  for (final mark in _one(w).marks)
    if (!const {'pin', 'line', 'extra'}.contains(mark.id)) mark,
];

void _near(PhotoPoint at, num x, num y, [double most = 1.5]) =>
    expect(at.distanceTo(PhotoPoint(x.toDouble(), y.toDouble())), lessThan(most), reason: '$at');

/// What is under way when an event comes.
enum _Open {
  drag,
  outline,
  scaleStart,
  length(isText: true),
  date(isText: true),
  caption(isText: true),
  label(isText: true),
  name(isText: true);

  const _Open({this.isText = false});

  /// Something typed: a number counts as one.
  final bool isText;
}

Future<TestGesture?> _begin(PhotosWorld w, _Open what) async {
  final active = w.active;
  Future<void> type(String field, String text) async {
    await w.settle();
    await w.t.enterText(find.byKey(photosFieldKey(field)), text);
    await w.settle();
    expect(active.text, isNotNull);
  }

  switch (what) {
    case _Open.drag:
      final mouse = await w.t.startGesture(w.place(100, 100), kind: _mouse);
      await mouse.moveTo(w.place(130, 120));
      await mouse.moveTo(w.place(150, 150));
      await w.settle();
      expect(w.input.previews, isNotEmpty);
      return mouse;
    case _Open.outline:
      await w.tool(PhotosTool.outline);
      await w.click(w.place(50, 200));
      await w.click(w.place(90, 200));
      expect(w.input.isDrawing, isTrue);
    case _Open.scaleStart:
      await w.tool(PhotosTool.setScale);
      await w.click(w.place(50, 200));
      expect(w.input.isDrawing, isTrue);
    case _Open.length:
      await w.tool(PhotosTool.setScale);
      await w.drag([w.place(50, 250), w.place(100, 250), w.place(150, 250)]);
      await type('scale', '2 m');
    case _Open.date:
      active
        ..showDetailsTab(PhotosDetailsTab.photo)
        ..showsDetails = true;
      await type('date', '2020-02-02');
    case _Open.caption:
      active
        ..showDetailsTab(PhotosDetailsTab.photo)
        ..showsDetails = true;
      await type('caption', 'North wall');
    case _Open.label:
      active
        ..select(['pin'])
        ..editSelection();
      await w.settle();
      await w.t.enterText(find.byKey(photosTextKey), 'Damp');
    case _Open.name:
      active
        ..select(['line'])
        ..showsDetails = true;
      await type('follow', 'Gap');
  }
  return null;
}

/// Expects what [what] was for to be written, or not.
void _expectWritten(PhotosWorld w, _Open what, {required bool isWritten}) {
  final photo = _one(w), line = photo.marks.where((mark) => mark.id == 'line').firstOrNull;
  expect(photo.caption, isWritten && what == _Open.caption ? 'North wall' : '');
  expect(photo.date?.text, isWritten && what == _Open.date ? '2020-02-02' : '2026-05-01');
  expect(photo.scale != null, isWritten && what == _Open.length);
  expect(_mark(w, 'pin')?.label ?? '', isWritten && what == _Open.label ? 'Damp' : '');
  expect(line == null ? null : w.saved.trackOf(line)?.name, isWritten && what == _Open.name ? 'Gap' : null);
  expect(_added(w), isEmpty);
}

void main() {
  group('what an event does:', () {
    /// One row of the table: [event] with each thing under way. What is
    /// typed is written when [writes]. Placed points stay when
    /// [keepsPoints], for the user zooms in to place the next one.
    void row(
      String name,
      Future<void> Function(PhotosWorld w) event, {
      required bool writes,
      bool keepsText = false,
      bool keepsPoints = false,
      List<_Open> of = _Open.values,
      void Function(PhotosWorld w)? after,
    }) {
      for (final what in of) {
        testWidgets('$name, with a ${what.name} open', (t) async {
          final w = await _open(t);
          w.active
            ..select(['extra'])
            ..deleteSelection();
          await w.settle();
          final mouse = await _begin(w, what), active = w.active;
          await event(w);
          await w.settle();
          expect(_mark(w, 'extra'), isNull, reason: 'the edit before it is kept');
          if (keepsPoints && (what == _Open.outline || what == _Open.scaleStart)) {
            _near(active.input.previews.single.points.first, 50, 200);
          } else {
            expect(active.input.isDrawing, isFalse);
          }
          if (what == _Open.drag) {
            expect(active.input.previews, isEmpty);
            await mouse!.moveBy(const Offset(9, 9));
            await mouse.up();
            await w.settle();
          }
          expect(_pinAt(w), at(100, 100));
          final isOpen = keepsText && what.isText;
          expect(active.text != null, isOpen);
          _expectWritten(w, what, isWritten: writes && what.isText);
          after?.call(w);
          expect(t.takeException(), isNull);
          // A step for the edit, and one for a text that was written.
          w.c
            ..readOnly = false
            ..disallowedTypes = const {};
          var steps = 0;
          while (w.c.canUndo) {
            w.c.undo();
            steps++;
          }
          // Undo commits a text that is still open.
          expect(steps, (writes || keepsText) && what.isText ? 2 : 1);
          await w.settle();
        });
      }
    }

    row(
      'Escape',
      (w) => w.key(LogicalKeyboardKey.escape),
      writes: false,
      after: (w) => expect(w.c.focusViewId, w.id, reason: 'it ends the innermost thing only'),
    );
    row('leaving Focus view', (w) async => w.c.leaveFocusView(), writes: true);
    row('the host\'s commit before a page switch', (w) async {
      w.c.commitOpenEditors();
      w.c.leaveFocusView();
    }, writes: true);
    row('the page turning read-only', (w) async => w.c.readOnly = true, writes: true);
    row('the type disallowed', (w) async => w.c.disallowedTypes = {PhotosCodec.id}, writes: true);
    row(
      'a second finger',
      (w) async {
        final one = await w.t.startGesture(w.middle, kind: _touch, pointer: 71);
        final two = await w.t.startGesture(w.middle + const Offset(60, 0), kind: _touch, pointer: 72);
        await two.moveBy(const Offset(20, 0));
        await one.up();
        await two.up();
      },
      writes: false,
      keepsText: true,
      keepsPoints: true,
      after: (w) => expect(w.state.pane!.viewport.scale, greaterThan(0)),
    );
    row(
      'the app losing focus',
      (w) async {
        w.t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await w.settle();
        w.t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      },
      writes: false,
      keepsText: true,
      keepsPoints: true,
    );
    row(
      'a pointer that is cancelled',
      (w) async {
        final press = await w.t.startGesture(w.place(20, 280), kind: _touch, pointer: 81);
        await press.moveBy(const Offset(30, 0));
        await press.cancel();
      },
      writes: false,
      keepsText: true,
      keepsPoints: true,
      // A drag has its own pointer, below.
      of: [..._Open.values.skip(1)],
    );

    for (final what in _Open.values) {
      testWidgets('undo, with a ${what.name} open', (t) async {
        final w = await _open(t);
        w.active
          ..select(['extra'])
          ..deleteSelection();
        await w.settle();
        final mouse = await _begin(w, what);
        w.active.undo();
        await w.settle();
        await mouse?.up();
        await w.settle();
        // A text is a step of its own, and that is what is undone.
        expect(_mark(w, 'extra') == null, what.isText);
        _expectWritten(w, what, isWritten: false);
        expect(_pinAt(w), at(100, 100));
        expect((w.active.text, w.input.isBusy), (null, false));
        expect(w.c.canRedo, isTrue);
        w.active.redo();
        await w.settle();
        _expectWritten(w, what, isWritten: what.isText);
        expect(_mark(w, 'extra'), isNull);
      });

      testWidgets('an outside change, with a ${what.name} open', (t) async {
        final w = await _open(t), mouse = await _begin(w, what);
        final other = _house(
          pin: [
            [120, 90],
          ],
        );
        w.outside(other);
        await w.settle();
        await mouse?.up();
        await w.settle();
        expect(w.saved, other, reason: 'nothing of the old data is written');
        expect(w.active.data, other);
        // The line that was drawn waits with its length.
        expect(w.input.scaleLine != null, what == _Open.length);
        expect(w.input.isDrawing || w.input.previews.isNotEmpty, what == _Open.length);
        expect(w.active.text != null, what.isText);
        expect(find.byKey(photosNoticeKey), what.isText ? findsNothing : findsOneWidget);
        if (!what.isText) return;
        await t.testTextInput.receiveAction(TextInputAction.done);
        await w.settle();
        _expectWritten(w, what, isWritten: true);
        expect(_pinAt(w), at(120, 90), reason: 'the change stays');
      });

      testWidgets('an outside change that takes the item away, with a ${what.name} open', (t) async {
        final w = await _open(t), mouse = await _begin(w, what);
        final other = boxOf(photos: [photo('two', date: '2026-06-01')]);
        w.outside(other);
        await w.settle();
        await mouse?.up();
        await w.settle();
        expect((w.active.text, w.record!.isConflicted), (null, what.isText));
        if (what.isText) {
          // What was typed is an edit, so both versions are kept (0020).
          _expectWritten(w, what, isWritten: true);
          return;
        }
        expect(w.saved, other);
        expect(w.active.photo?.id, 'two');
        expect(find.byKey(photosNoticeKey), findsOneWidget);
        expect(w.active.selection, isEmpty);
      });

      testWidgets('the box deleted by sync, with a ${what.name} open', (t) async {
        final w = await _open(t), mouse = await _begin(w, what);
        w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
        await w.settle();
        await mouse?.up();
        await w.settle();
        // An edit beats a delete (0020), and only a text is one.
        expect(w.record != null, what.isText);
        if (what.isText) _expectWritten(w, what, isWritten: true);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('undo with nothing else to undo takes a number back too', (t) async {
      final w = await _open(t);
      for (final what in [_Open.length, _Open.date]) {
        await _begin(w, what);
        w.active.undo();
        expect(w.active.text, isNull);
        await w.settle();
      }
      expect((w.active.text, w.input.scaleLine), (null, null));
      expect(w.saved, _house());
    });

    testWidgets('a mouse that is cancelled drops its drag', (t) async {
      final w = await _open(t), mouse = await _begin(w, _Open.drag);
      await mouse!.cancel();
      await w.settle();
      expect(w.input.previews, isEmpty);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('the view taken away with a label open writes it', (t) async {
      final w = await _open(t);
      await _begin(w, _Open.label);
      await t.pumpWidget(const SizedBox());
      await w.settle();
      expect(_mark(w, 'pin')!.label, 'Damp');
      expect(t.takeException(), isNull);
    });

    testWidgets('another photo: a label is written, and what is half made goes', (t) async {
      final w = await _open(t);
      await _begin(w, _Open.label);
      w.active.choosePhoto('two');
      await w.settle();
      expect((_mark(w, 'pin')!.label, w.active.text, w.active.photo!.id), ('Damp', null, 'two'));
      w.active.choosePhoto('one');
      await _begin(w, _Open.outline);
      w.active.choosePhoto('two');
      expect(w.input.isBusy, isFalse);
    });
  });

  group('tools', () {
    testWidgets('a pin takes the next number, stays selected, and the tool stays', (t) async {
      final w = await _open(t);
      await w.key(LogicalKeyboardKey.keyP);
      expect(w.active.tool, PhotosTool.pin);
      await w.click(w.place(60, 60));
      final pin = _added(w).single;
      expect((pin.kind, pin.number, pin.color), (MarkKind.pin, 8, MarkColor.red));
      _near(pin.points.single, 60, 60);
      expect(w.active.selection, {pin.id});
      await w.click(w.place(80, 260));
      expect(_added(w).map((mark) => mark.number), [8, 9]);
    });

    for (final (tool, kind) in const [(PhotosTool.arrow, MarkKind.arrow), (PhotosTool.line, MarkKind.line)]) {
      testWidgets('${tool.name}: a drag, or two clicks', (t) async {
        final w = await _open(t);
        await w.tool(tool);
        await w.drag([w.place(50, 50), w.place(80, 60), w.place(150, 80)]);
        var mark = _added(w).single;
        expect(mark.kind, kind);
        _near(mark.points.first, 50, 50);
        _near(mark.points.last, 150, 80);
        await w.click(w.place(60, 260));
        expect((_added(w).length, w.input.previews.length), (1, 1));
        await w.click(w.place(160, 270));
        mark = _added(w).last;
        _near(mark.points.first, 60, 260);
        _near(mark.points.last, 160, 270);
        // A second click on the first is none.
        await w.click(w.place(60, 260));
        await w.click(w.place(60, 260) + const Offset(3, 0));
        expect(_added(w), hasLength(2));
        expect(w.input.isDrawing, isTrue);
      });
    }

    testWidgets('an outline by its corners: ended on the last, closed on the first', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.outline);
      for (final (x, y) in const [(50, 150), (90, 150), (90, 190)]) {
        await w.click(w.place(x, y));
      }
      expect(_added(w), isEmpty);
      await w.click(w.place(90, 190));
      expect((_added(w).single.points.length, _added(w).single.isClosed), (3, false));
      for (final (x, y) in const [(150, 30), (190, 30), (190, 70), (150, 30)]) {
        await w.click(w.place(x, y));
      }
      expect((_added(w).last.points.length, _added(w).last.isClosed), (3, true));
    });

    testWidgets('an outline ends with Enter by mouse, a double click, or its button by touch', (t) async {
      final w = await _open(t);
      Future<void> corners(PointerDeviceKind kind) async {
        for (final (x, y) in const [(50, 150), (90, 150), (90, 190)]) {
          await w.click(w.place(x, y), kind: kind);
        }
      }

      await w.tool(PhotosTool.outline);
      expect(w.line, contains('Enter or a double click'));
      await corners(_mouse);
      expect(find.byKey(photosFinishKey), findsNothing);
      // Wherever the pointer is by then.
      await t.sendEventToBinding(PointerHoverEvent(position: w.place(190, 60), kind: _mouse));
      await w.settle();
      await w.key(LogicalKeyboardKey.enter);
      expect((_added(w).single.points.length, _added(w).single.isClosed), (3, false));
      expect(w.input.isDrawing, isFalse);
      await w.click(w.place(150, 30));
      await t.tapAt(w.place(190, 70), kind: _mouse);
      await t.pump(const Duration(milliseconds: 60));
      await t.tapAt(w.place(190, 70), kind: _mouse);
      await w.settle();
      expect((_added(w).length, _added(w).last.points.length), (2, 2));

      final touch = PhotosWorld(t, _house());
      await t.pumpWidget(const SizedBox());
      await touch.pump(touch: true);
      await touch.enter();
      touch.active.choosePhoto('one');
      await touch.tool(PhotosTool.outline);
      expect(touch.line, contains('Finish'));
      expect(find.byKey(photosFinishKey), findsNothing);
      for (final (x, y) in const [(50, 150), (90, 150), (90, 190)]) {
        await touch.click(touch.place(x, y), kind: _touch);
      }
      await t.tap(find.byKey(photosFinishKey));
      await touch.settle();
      expect(_added(touch).single.points, hasLength(3));
      expect(find.byKey(photosFinishKey), findsNothing);
    });

    testWidgets('words make way for each other, and stay in the view', (t) async {
      final w = PhotosWorld(
        t,
        boxOf(
          photos: [
            photo(
              'one',
              date: '2026-05-01',
              marks: [
                for (final (index, y) in const [100, 106, 112].indexed)
                  {
                    ...mark('l$index', 'arrow', [
                      [200, y],
                      [100, y],
                    ]),
                    'label': 'A long label of the arrow $index',
                  },
              ],
            ),
          ],
        ),
      );
      await w.pump(window: const Size(420, 700), textScale: 2);
      await w.enter();
      // The strip of the canvas above the box, with the wide letters of a test.
      t.takeException();
      final areas = [for (final mark in w.pane.laid) mark.tagArea!];
      for (final (index, area) in areas.indexed) {
        expect(areas.skip(index + 1).any(area.overlaps), isFalse, reason: '$areas');
        expect((area.left >= 0, area.right <= w.viewport.size.width), (true, true), reason: '$area');
      }
    });

    testWidgets('an outline by hand is thinned, and closes when it comes back', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.outline);
      await w.drag([for (var x = 50; x <= 180; x++) w.place(x, 150) + Offset(0, x.isEven ? 0.3 : 0)]);
      expect(_added(w).single.points, hasLength(2), reason: 'a hand that shakes less than a pixel draws no corner');
      expect(_added(w).single.isClosed, isFalse);
      await w.drag([
        for (var x = 50; x <= 100; x += 2) w.place(x, 220),
        for (var y = 220; y <= 270; y += 2) w.place(100, y),
        for (var x = 100; x >= 50; x -= 2) w.place(x, 270),
        for (var y = 270; y >= 221; y -= 2) w.place(50, y),
      ]);
      expect(_added(w).last.isClosed, isTrue);
      expect(_added(w).last.points.length, inInclusiveRange(4, 7));
    });

    testWidgets('a text is written where it was asked for; an empty one is none', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.text);
      await w.click(w.place(60, 240));
      expect(_added(w), isEmpty);
      await t.enterText(find.byKey(photosTextKey), 'Seen from here');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      final mark = _added(w).single;
      expect((mark.kind, mark.label, w.hasFocus), (MarkKind.text, 'Seen from here', true));
      _near(mark.points.single, 60, 240);
      await w.click(w.place(200, 260));
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect((_added(w).length, w.active.text), (1, null));
    });

    testWidgets('the scale: a line, its length with a unit, and the tool goes back', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.setScale);
      await w.drag([w.place(50, 50), w.place(100, 50), w.place(150, 50)]);
      expect(find.byKey(photosDetailsKey), findsOneWidget);
      expect(find.text(scaleSentence), findsOneWidget);
      expect(t.widget<TextField>(find.byKey(photosFieldKey('scale'))).focusNode!.hasFocus, isTrue);
      await t.enterText(find.byKey(photosFieldKey('scale')), '2 m');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      final scale = _one(w).scale!;
      expect(scale.meters, 2);
      expect(scale.metersPerPixel, closeTo(0.02, 0.0005));
      expect((w.active.tool, w.input.scaleLine), (PhotosTool.select, null));
      expect(w.pane.laid.firstWhere((mark) => mark.mark!.id == 'line').shape.tag, endsWith(' cm'));
      // Its length alone, in the unit of the box.
      await t.enterText(find.byKey(photosFieldKey('scale')), '300');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(_one(w).scale!.meters, 3);
      expect(_one(w).scale!.a, scale.a);
      w.active.clearScale();
      await w.settle();
      expect(_one(w).scale, isNull);
      expect(_mark(w, 'line')!.points.last, at(300, 200), reason: 'no mark changes');
    });

    testWidgets('a length that isn\'t one, and a line too short, are refused', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.setScale);
      await w.drag([w.place(50, 50), w.place(100, 50), w.place(150, 50)]);
      await t.enterText(find.byKey(photosFieldKey('scale')), 'long');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(_one(w).scale, isNull);
      expect(w.active.text!.problem, isNotEmpty);
      expect(find.text(w.active.text!.problem!), findsOneWidget);
      expect(w.input.scaleLine, isNotNull);
      await w.key(LogicalKeyboardKey.escape);
      expect((w.active.text, w.input.scaleLine != null), (null, true));
      w.active.dropText();
      expect(w.active.escape(), isTrue);
      expect(w.input.scaleLine, isNull);
      // One and a half pixels of the photo.
      w.active.sight.view.scaleTo(16);
      await w.settle();
      final from = w.middle;
      await w.click(from);
      await w.click(from + const Offset(24, 0));
      expect((w.input.scaleLine, w.active.notice?.isProblem), (null, true));
    });

    testWidgets('beside the photo nothing is made, and the user is told', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.pin);
      await w.click(t.getTopLeft(w.surface) + const Offset(4, 4));
      expect(_added(w), isEmpty);
      expect(w.active.notice!.text, photosRefusalMessage(PhotosRefusalReason.outsidePhoto));
      // Just beside its edge is on it.
      await w.click(w.place(200, 0) - const Offset(0, 6));
      expect(_added(w).single.points.single.y, 0);
    });

    testWidgets('a mark is made in the color that was picked, and a selected one gets it', (t) async {
      final w = await _open(t);
      w.active.setColor(MarkColor.blue);
      expect(w.c.canUndo, isFalse);
      await w.tool(PhotosTool.pin);
      await w.click(w.place(60, 60));
      expect(_added(w).single.color, MarkColor.blue);
      w.active.setColor(MarkColor.white);
      expect(_added(w).single.color, MarkColor.white);
      expect(_mark(w, 'pin')!.color, MarkColor.red);
    });
  });

  group('selecting', () {
    testWidgets('a click selects, Shift adds and takes away, a click on nothing ends it', (t) async {
      final w = await _open(t);
      await w.click(w.place(100, 100));
      expect(w.active.selection, {'pin'});
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await w.click(w.place(250, 200));
      expect(w.active.selection, {'pin', 'line'});
      await w.click(w.place(100, 100));
      expect(w.active.selection, {'line'});
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await w.click(w.place(50, 280));
      expect(w.active.selection, isEmpty);
      w.active.adds = true;
      await w.click(w.place(100, 100));
      await w.click(w.place(250, 200));
      expect(w.active.selection, {'pin', 'line'});
    });

    testWidgets('a drag moves what is selected as one step, and stops at the edge', (t) async {
      final w = await _open(t);
      w.active.select(['pin', 'line']);
      await w.drag([w.place(100, 100), w.place(120, 110), w.place(140, 130)]);
      _near(_pinAt(w), 140, 130);
      _near(_mark(w, 'line')!.points.first, 240, 230);
      w.active.undo();
      expect((_pinAt(w), w.c.canUndo), (at(100, 100), false));
      final press = await t.startGesture(w.place(100, 100), kind: _mouse);
      await press.moveTo(w.place(200, 100));
      await press.moveTo(w.place(399, 100));
      expect(w.input.previews.last.points.last.x, 400);
      await press.up();
      await w.settle();
      // The line's end is at the edge.
      expect(_mark(w, 'line')!.points.last.x, 400);
      _near(_pinAt(w), 200, 100);
    });

    testWidgets('marks that lie outside the photo move as they are saved', (t) async {
      final w = await _open(
        t,
        data: boxOf(
          photos: [
            photo(
              'one',
              marks: [
                mark('line', 'line', [
                  [-20, 200],
                  [420, 200],
                ]),
              ],
            ),
          ],
        ),
      );
      final press = await t.startGesture(w.place(200, 200), kind: _mouse);
      await press.moveTo(w.place(220, 215));
      await press.moveTo(w.place(240, 230));
      final shown = w.input.previews.single.points;
      expect([for (final point in shown) point.x], [-20, 420], reason: 'there is no way inwards for both ends');
      _near(shown.first, -20, 230);
      await press.up();
      await w.settle();
      expect([for (final point in _mark(w, 'line')!.points) point.x], [-20, 420]);
      _near(_mark(w, 'line')!.points.first, -20, 230);
    });

    testWidgets('a drag on a point of the selected line moves that point', (t) async {
      final w = await _open(t);
      w.active.select(['line']);
      await w.settle();
      expect(w.input.handles.keys, [0, 1]);
      await w.drag([w.place(300, 200), w.place(320, 220), w.place(350, 250)]);
      _near(_mark(w, 'line')!.points.last, 350, 250);
      expect(_mark(w, 'line')!.points.first, at(200, 200));
    });

    testWidgets('a drag on the photo itself pans it once it is zoomed', (t) async {
      final w = await _open(t);
      await w.wheel(w.middle, -300);
      final before = w.viewport;
      await w.drag([w.middle, w.middle + const Offset(20, 0), w.middle + const Offset(50, 10)]);
      expect(w.viewport.scale, before.scale);
      expect((w.viewport.center.x - before.center.x) * before.scale, closeTo(-50, 0.5));
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('a double click and Enter edit the label', (t) async {
      final w = await _open(t);
      await t.tapAt(w.place(100, 100), kind: _mouse);
      await t.pump(const Duration(milliseconds: 60));
      await t.tapAt(w.place(100, 100), kind: _mouse);
      await w.settle();
      expect(w.active.text!.target, isA<LabelText>());
      await t.enterText(find.byKey(photosTextKey), 'Damp');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect((_mark(w, 'pin')!.label, w.hasFocus), ('Damp', true));
      await w.key(LogicalKeyboardKey.enter);
      expect(w.active.text!.start, 'Damp');
      await t.enterText(find.byKey(photosTextKey), '');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(_mark(w, 'pin')!.label, '');
    });

    testWidgets('the right button selects what it is on', (t) async {
      final w = await _open(t);
      await w.click(w.place(100, 100), buttons: kSecondaryButton);
      expect(w.active.selection, {'pin'});
      expect(w.saved, _house());
    });
  });

  group('pen and touch', () {
    testWidgets('a finger draws, unless only the pen does: it pans then', (t) async {
      final pencilOnly = ValueNotifier(false);
      addTearDown(pencilOnly.dispose);
      final w = await _open(t, pencilOnly: pencilOnly);
      await w.wheel(w.middle, -300);
      await w.tool(PhotosTool.line);
      Future<void> draw(PointerDeviceKind kind) =>
          w.drag([w.middle, w.middle + const Offset(30, 0), w.middle + const Offset(80, 0)], kind: kind);
      await draw(_touch);
      expect(_added(w), hasLength(1));
      pencilOnly.value = true;
      final before = w.viewport;
      await draw(_touch);
      expect((_added(w).length, w.viewport == before), (1, false));
      await t.pump(const Duration(seconds: 1));
      await draw(_pen);
      expect(_added(w), hasLength(2));
    });

    testWidgets('a hand on the glass beside the pen does nothing', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.line);
      final pen = await t.startGesture(w.place(50, 50), kind: _pen, pointer: 5);
      await pen.moveTo(w.place(80, 50));
      final palm = await t.startGesture(w.place(200, 280), kind: _touch, pointer: 6);
      final other = await t.startGesture(w.place(260, 280), kind: _touch, pointer: 7);
      await other.moveBy(const Offset(40, 0));
      await pen.moveTo(w.place(150, 50));
      final before = w.viewport;
      await pen.up();
      await palm.up();
      await other.up();
      await w.settle();
      expect((_added(w).length, w.viewport), (1, before));
      _near(_added(w).single.points.last, 150, 50);
    });

    testWidgets('two fingers zoom and pan, and make nothing', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.pin);
      final before = w.viewport.scale;
      final one = await t.startGesture(w.middle, kind: _touch, pointer: 1);
      final two = await t.startGesture(w.middle + const Offset(50, 0), kind: _touch, pointer: 2);
      await two.moveBy(const Offset(50, 0));
      await one.up();
      await two.up();
      await w.settle();
      expect(w.viewport.scale, closeTo(before * 2, 0.05));
      expect(_added(w), isEmpty);
    });

    testWidgets('two fingers zoom in between two points, which stay where they are on the photo', (t) async {
      final w = await _open(t);
      Future<void> tap(num x, num y) => w.click(w.place(x, y), kind: _touch);
      Future<void> zoom() async {
        final before = w.viewport.scale;
        final one = await t.startGesture(w.place(120, 200), kind: _touch, pointer: 1);
        final two = await t.startGesture(w.place(120, 200) + const Offset(50, 0), kind: _touch, pointer: 2);
        await two.moveBy(const Offset(25, 0));
        await two.up();
        await one.up();
        await w.settle();
        expect(w.viewport.scale, greaterThan(before * 1.3));
        final points = w.input.previews.single.points;
        expect(points.last, points[points.length - 2], reason: 'no line goes to where a finger was');
      }

      await w.tool(PhotosTool.outline);
      await tap(100, 150);
      await tap(140, 160);
      final before = [...w.input.previews.single.points.take(2)];
      await zoom();
      expect(w.input.previews.single.points.take(2), before);
      await tap(130, 220);
      await tap(130, 220);
      final outline = _added(w).single;
      expect(outline.kind, MarkKind.outline);
      for (final (index, (x, y)) in const [(100, 150), (140, 160), (130, 220)].indexed) {
        _near(outline.points[index], x, y);
      }
      w.active.fit();
      await w.tool(PhotosTool.setScale);
      await tap(100, 150);
      await zoom();
      await tap(130, 220);
      final (a, b) = w.input.scaleLine!;
      _near(a, 100, 150);
      _near(b, 130, 220);
    });

    for (final tool in [PhotosTool.line, PhotosTool.setScale, PhotosTool.outline]) {
      testWidgets('${tool.name}: a stroke that isn\'t over is dropped by a second finger, a cancel and focus loss', (t) async {
        final w = await _open(t);
        await w.tool(tool);
        for (final end in ['finger', 'cancel', 'focus']) {
          final stroke = await t.startGesture(w.place(50, 200), kind: _touch, pointer: 1);
          await stroke.moveTo(w.place(90, 200));
          await stroke.moveTo(w.place(120, 210));
          expect(w.input.isBusy, isTrue);
          switch (end) {
            case 'finger':
              final other = await t.startGesture(w.place(200, 250), kind: _touch, pointer: 2);
              await other.up();
            case 'cancel':
              await stroke.cancel();
            default:
              t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
              t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          }
          expect((w.input.isBusy, w.input.crosshair), (false, null), reason: end);
          if (end != 'cancel') await stroke.up();
          await w.settle();
          expect(w.saved, _house(), reason: end);
          expect(w.input.isBusy, isFalse, reason: end);
        }
      });
    }

    testWidgets('Escape drops the points that were placed, and then the tool', (t) async {
      final w = await _open(t);
      await _begin(w, _Open.outline);
      await w.key(LogicalKeyboardKey.escape);
      expect((w.input.isDrawing, w.active.tool), (false, PhotosTool.outline));
      await w.key(LogicalKeyboardKey.escape);
      expect(w.active.tool, PhotosTool.select);
    });

    testWidgets('the pen\'s eraser selects and asks', (t) async {
      final w = await _open(t);
      await w.click(w.place(100, 100), kind: PointerDeviceKind.invertedStylus);
      expect(_mark(w, 'pin'), isNotNull);
      await t.tap(find.byKey(photosNoticeActionKey));
      await w.settle();
      expect(_mark(w, 'pin'), isNull);
    });

    testWidgets('a long press selects, and a finger pans over a mark that isn\'t selected', (t) async {
      final w = await _open(t);
      final press = await t.startGesture(w.place(100, 100), kind: _touch);
      await t.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await press.up(timeStamp: kLongPressTimeout + const Duration(milliseconds: 50));
      await w.settle();
      expect(w.active.selection, {'pin'});
      await w.drag([w.place(250, 200), w.place(260, 200), w.place(290, 210)], kind: _touch);
      expect(w.saved, _house());
    });
  });

  group('keys', () {
    testWidgets('each letter picks its tool, and Escape goes back', (t) async {
      final w = await _open(t);
      for (final (key, tool) in const [
        (LogicalKeyboardKey.keyP, PhotosTool.pin),
        (LogicalKeyboardKey.keyA, PhotosTool.arrow),
        (LogicalKeyboardKey.keyL, PhotosTool.line),
        (LogicalKeyboardKey.keyO, PhotosTool.outline),
        (LogicalKeyboardKey.keyT, PhotosTool.text),
        (LogicalKeyboardKey.keyS, PhotosTool.setScale),
        (LogicalKeyboardKey.keyH, PhotosTool.pan),
        (LogicalKeyboardKey.keyV, PhotosTool.select),
      ]) {
        await w.key(key);
        expect(w.active.tool, tool);
      }
      await w.key(LogicalKeyboardKey.keyL);
      await w.key(LogicalKeyboardKey.escape);
      expect((w.active.tool, w.c.focusViewId), (PhotosTool.select, w.id));
      await w.key(LogicalKeyboardKey.escape);
      expect(w.c.focusViewId, isNull);
    });

    testWidgets('a line is drawn at the crosshair', (t) async {
      final w = await _open(t);
      await w.key(LogicalKeyboardKey.keyL);
      expect(w.input.crosshair, isNull);
      await w.key(LogicalKeyboardKey.enter);
      _near(w.input.crosshair!, 200, 150);
      await w.key(LogicalKeyboardKey.enter);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await w.key(LogicalKeyboardKey.arrowRight);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await w.key(LogicalKeyboardKey.enter);
      final line = _added(w).single;
      _near(line.points.first, 200, 150);
      expect(line.points.last.x - line.points.first.x, closeTo(40 / w.pane.scale, 0.01));
    });

    testWidgets('the arrows move what is selected, a held one as one step, and pan without it', (t) async {
      final w = await _open(t);
      w.active.select(['pin']);
      await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      for (var i = 0; i < 9; i++) {
        await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      }
      expect(_pinAt(w), at(100, 100));
      await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      expect(_pinAt(w).x, closeTo(100 + 10 / w.pane.scale, 0.01));
      w.active.undo();
      expect((_pinAt(w), w.c.canUndo), (at(100, 100), false));
      w.active.select(const []);
      await w.wheel(w.middle, -300);
      final before = w.viewport.center.x;
      await w.key(LogicalKeyboardKey.arrowRight);
      expect(w.viewport.center.x, greaterThan(before));
    });

    testWidgets('a held arrow whose key-up goes elsewhere writes nothing', (t) async {
      final w = await _open(t);
      w.active.select(['pin']);
      await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await w.settle();
      expect((_pinAt(w), w.input.isBusy), (at(100, 100), false));
    });

    testWidgets('Tab goes on from the marks through the strip and the details, with a ring, and back', (t) async {
      final w = PhotosWorld(t, _house(), details: true, store: MemoryStore());
      await w.pump();
      await w.enter();
      w.active.choosePhoto('one');
      w.active.showDetailsTab(PhotosDetailsTab.marks);
      await w.settle();
      Finder ring(Finder at) => find.descendant(
        of: at,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.position == DecorationPosition.foreground &&
              switch (widget.decoration) {
                ShapeDecoration(shape: RoundedRectangleBorder(:final side)) => side.width == 2 && side.style != BorderStyle.none,
                _ => false,
              },
        ),
      );
      bool isAt(Finder at) => at.evaluate().any((element) {
        final focus = FocusManager.instance.primaryFocus!.context!;
        var isIn = focus == element;
        focus.visitAncestorElements((one) => !(isIn = isIn || one == element));
        return isIn;
      });
      Future<void> tab() => w.key(LogicalKeyboardKey.tab);
      for (var i = 0; i < 4; i++) {
        await tab();
      }
      expect(isAt(find.byType(PhotosTile)), isTrue);
      expect(ring(find.byType(PhotosTile)), findsOneWidget);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tab();
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(w.hasFocus, isTrue, reason: 'back to the photo');
      w.active.select(const []);
      final add = find.ancestor(of: find.byKey(photosAddTileKey), matching: find.byType(PhotosFocusRing));
      final row = find.ancestor(of: find.text('Pin 1'), matching: find.byType(PhotosFocusRing));
      var stops = 0;
      final seen = <String>{};
      while (stops++ < 40 && !seen.contains('row')) {
        await tab();
        if (isAt(add)) {
          seen.add('add');
          expect(ring(add), findsOneWidget);
        }
        if (isAt(find.byKey(photosDetailsTabKey(PhotosDetailsTab.marks)))) seen.add('tabs');
        if (isAt(row)) {
          seen.add('row');
          expect(ring(row), findsOneWidget);
        }
      }
      expect(seen, ['add', 'tabs', 'row']);
    });

    testWidgets('Tab goes through the marks and on, Ctrl+A takes all, Delete deletes them', (t) async {
      final w = await _open(t);
      await w.key(LogicalKeyboardKey.tab);
      expect(w.active.selection, {'pin'});
      await w.key(LogicalKeyboardKey.tab);
      expect(w.active.selection, {'line'});
      await w.key(LogicalKeyboardKey.tab);
      expect(w.active.selection, {'extra'});
      await w.key(LogicalKeyboardKey.tab);
      expect(w.active.selection, isEmpty);
      expect(w.hasFocus, isFalse);
      w.state.surfaceFocus.requestFocus();
      await w.settle();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await w.key(LogicalKeyboardKey.keyA);
      expect(w.active.selection, hasLength(3));
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await w.key(LogicalKeyboardKey.delete);
      expect(_one(w).marks, isEmpty);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await w.key(LogicalKeyboardKey.keyZ);
      expect(_one(w).marks, hasLength(3));
      await w.key(LogicalKeyboardKey.keyY);
      expect(_one(w).marks, isEmpty);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    });

    testWidgets('on macOS Cmd is the key', (t) async {
      final w = await _open(t);
      await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await w.key(LogicalKeyboardKey.keyA);
      await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(w.active.selection, hasLength(3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('Page Up and Page Down go through the photos and stop', (t) async {
      final w = await _open(t);
      final seen = <String>[];
      for (final key in [
        LogicalKeyboardKey.pageUp,
        LogicalKeyboardKey.pageDown,
        LogicalKeyboardKey.pageDown,
        LogicalKeyboardKey.pageDown,
        LogicalKeyboardKey.pageUp,
      ]) {
        await w.key(key);
        seen.add(w.active.photo!.id);
      }
      expect(seen, ['one', 'two', 'three', 'three', 'two']);
    });

    testWidgets('+, - and 0 zoom', (t) async {
      final w = await _open(t), fitted = w.viewport.scale;
      await w.key(LogicalKeyboardKey.equal);
      expect(w.viewport.scale, closeTo(fitted * 1.25, 0.001));
      await w.key(LogicalKeyboardKey.equal);
      await w.key(LogicalKeyboardKey.minus);
      expect(w.viewport.scale, closeTo(fitted * 1.25, 0.001));
      await w.key(LogicalKeyboardKey.digit0);
      expect(w.viewport.scale, fitted);
    });

    testWidgets('the photo uses Delete with nothing selected, and takes the focus of the canvas', (t) async {
      final w = await _open(t);
      expect(await t.sendKeyEvent(LogicalKeyboardKey.delete), isTrue);
      expect(await t.sendKeyEvent(LogicalKeyboardKey.backspace), isTrue);
      final canvas = w.state.surfaceFocus.ancestors.firstWhere(
        (node) => node.canRequestFocus && node is! FocusScopeNode,
      );
      canvas.requestFocus();
      await w.settle();
      expect((w.hasFocus, canvas.skipTraversal), (true, true));
      w.c.leaveFocusView();
      await w.settle();
      expect((canvas.hasPrimaryFocus, canvas.skipTraversal), (true, false), reason: 'its keys are its own again');
    });

    testWidgets('a pasted label is one line of what the box holds', (t) async {
      final w = await _open(t);
      w.active
        ..select(['pin'])
        ..editSelection();
      await w.settle();
      await t.enterText(find.byKey(photosTextKey), 'a\tb${'c' * 900}');
      final text = w.active.text!.controller.text;
      expect((text.startsWith('a bc'), text.length), (true, PhotosLimits.labelLength));
    });
  });

  testWidgets('a notice is announced once, and goes with its button', (t) async {
    final semantics = t.ensureSemantics(), w = await _open(t), said = announced(t);
    w.active.refuse('No.');
    await w.settle();
    expect(said, ['No.']);
    expect(find.byKey(photosNoticeKey), findsOneWidget);
    await t.tap(find.byKey(photosNoticeCloseKey));
    await w.settle();
    expect(find.byKey(photosNoticeKey), findsNothing);
    await w.click(w.place(100, 100));
    expect(said.last, 'Pin 1, selected');
    semantics.dispose();
  });

  testWidgets('a move of the pointer paints the overlay and not the photo', (t) async {
    final w = await _open(t);
    await w.tool(PhotosTool.line);
    await w.click(w.place(50, 50));
    final mouse = await t.createGesture(kind: _mouse);
    await mouse.moveTo(w.place(60, 60));
    await w.settle();
    final photos = PhotoPanePainter.paints, overlays = PhotosOverlayPainter.paints;
    for (var i = 0; i < 10; i++) {
      await mouse.moveTo(w.place(70 + 5 * i, 80));
      await t.pump();
    }
    expect((PhotoPanePainter.paints - photos, PhotosOverlayPainter.paints - overlays), (0, 10));
    // A drag of a mark too.
    await w.tool(PhotosTool.select);
    final drag = await t.startGesture(w.place(100, 100), kind: _mouse);
    await drag.moveTo(w.place(120, 100));
    await w.settle();
    final before = PhotoPanePainter.paints;
    await drag.moveTo(w.place(140, 100));
    await t.pump();
    expect(PhotoPanePainter.paints, before);
    await drag.up();
  });
}
