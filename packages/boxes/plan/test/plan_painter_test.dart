// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/model/plan_analysis.dart' show debugProblemsFound;
import 'package:noted_box_plan/src/model/plan_walls.dart' show debugSegmentTests;
import 'package:noted_box_plan/src/ui/plan_frame.dart';
import 'package:noted_box_plan/src/ui/plan_index.dart';
import 'package:noted_box_plan/src/ui/plan_look.dart';
import 'package:noted_box_plan/src/ui/plan_painter.dart';
import 'package:noted_box_plan/src/ui/plan_scene.dart';
import 'package:noted_box_plan/src/ui/plan_strokes.dart';
import 'package:noted_box_plan/src/ui/plan_symbols.dart';
import 'package:noted_box_plan/src/ui/plan_viewport.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'plan_test_support.dart';
import 'plan_ui_support.dart';

final ColorScheme _scheme = notedColorScheme(Brightness.light);

final PlanLook _look = PlanLook(
  background: _scheme.surface,
  text: _scheme.onSurface,
  muted: _scheme.onSurfaceVariant,
  error: _scheme.error,
  accent: _scheme.primary,
  accentSoft: _scheme.primaryContainer,
  grid: NotedColors.light.paperLine,
  small: NotedTypography.withColor(_scheme.onSurface).small,
  scaler: TextScaler.noScaling,
);

const Size _size = Size(1000, 700);

PlanFrame _frame(
  PlanData data, {
  PlanMarks marks = const PlanMarks(),
  Size size = _size,
  PlanViewport? viewport,
  PlanScene? scene,
  PlanTexts? texts,
}) {
  final shown = scene ?? PlanScene(data);
  final kept = texts ?? PlanTexts();
  if (texts == null) addTearDown(kept.dispose);
  return PlanFrame(
    scene: shown,
    viewport: viewport ?? PlanViewport.fitted(size, shown.content),
    marks: marks,
    look: _look,
    texts: kept,
  );
}

void _paint(PlanFrame frame, {bool showGrid = true}) {
  final recorder = ui.PictureRecorder();
  PlanPainter(frame, showGrid: showGrid).paint(Canvas(recorder), frame.viewport.size);
  recorder.endRecording().dispose();
}

/// A plan at every cap: 1,000 walls that close 480 rooms, 1,000 openings, 2,000
/// symbols, 500 names and 200 pins.
final PlanData _full = () {
  final walls = [for (var i = 0; i < 250; i++) ...rectangle(i % 25 * 6, i ~/ 25 * 5, 5, 4, prefix: 'r$i')];
  return planOf(
    more: {'scaled': true},
    walls: walls,
    openings: [
      for (final (i, wall) in walls.indexed)
        i.isEven ? door('o$i', '${wall['id']}', 1, 0.9) : window('o$i', '${wall['id']}', 1, 1),
    ],
    rooms: [
      for (var i = 0; i < 250; i++) room('n$i', 'Room $i', ['r${i}s', 'r${i}e', 'r${i}n', 'r${i}w']),
    ],
    symbols: [
      for (var i = 0; i < 2000; i++)
        {
          ...symbol(
            'y$i',
            SymbolKind.values[i % 9].id,
            const ['electrical', 'plumbing', 'furniture'][i % 3],
            i % 250 % 25 * 6 + 0.6 + i ~/ 250 * 0.55,
            i % 250 ~/ 25 * 5 + 2.5,
          ),
          'label': 'Item $i',
        },
    ],
    pins: [for (var i = 0; i < 200; i++) pin('p$i', i % 25 * 6 + 1, i ~/ 25 * 5 + 3.4)],
  );
}();

void main() {
  group('work', () {
    testWidgets('a pan and a zoom of a plan at the caps work out nothing again', (t) async {
      expect(_full.walls, hasLength(PlanLimits.walls));
      expect(_full.openings, hasLength(PlanLimits.openings));
      expect(_full.symbols, hasLength(PlanLimits.symbols));
      expect(_full.analysis.isChecked, isTrue);
      final w = PlanWorld(t, _full);
      await w.pump();
      await w.enter();
      final view = w.state.view;
      // Once over the plan, so every text was laid out that has room there.
      view.scaleTo(60, w.viewport.toScreen(const PlanPoint(10, 10)));
      await t.pump();
      for (var i = 0; i < 5; i++) {
        view.panBy(const Offset(-40, 0));
        await t.pump();
      }
      debugSegmentTests = debugProblemsFound = 0;
      final built = PlanScene.built, laidOut = PlanTexts.layouts;
      for (var i = 0; i < 5; i++) {
        view.panBy(const Offset(40, 0));
        await t.pump();
      }
      expect(PlanTexts.layouts, laidOut);
      expect(PlanPainter.painted, inInclusiveRange(20, 400), reason: 'of ${w.state.frame!.scene.shapes.length}');
      // Zoomed about, the texts are the same ones.
      for (final scale in [55.0, 50.0, 60.0]) {
        view.scaleTo(scale);
        await t.pump();
      }
      final zoomed = PlanTexts.layouts;
      for (final scale in [55.0, 50.0, 60.0]) {
        view.scaleTo(scale);
        await t.pump();
      }
      expect(PlanTexts.layouts, zoomed);
      expect(PlanScene.built, built);
      expect(debugSegmentTests, 0);
      expect(debugProblemsFound, 0);
    });

    test('only what is in the view is looked at', () {
      final scene = PlanScene(_full);
      final whole = _frame(_full, scene: scene);
      expect(whole.shapes, hasLength(scene.shapes.length));
      final part = _frame(
        _full,
        scene: scene,
        viewport: const PlanViewport(size: _size, center: PlanPoint(8, 7), scale: 200),
      );
      expect(part.shapes.length, lessThan(100));
      expect(part.shapes, isNotEmpty);
      PlanIndex.looks = 0;
      scene.index.any(const Rect.fromLTRB(8, 7, 10, 9), (_) => false);
      expect(PlanIndex.looks, lessThan(scene.shapes.length / 10));
    });

    test('the index finds what a look at each entry finds, and stops', () {
      final random = math.Random(7);
      for (final count in [0, 1, 7, 8, 9, 64, 65, 700]) {
        final bounds = [
          for (var i = 0; i < count; i++)
            Rect.fromLTWH(
              random.nextDouble() * 100,
              random.nextDouble() * 100,
              random.nextInt(3) * random.nextDouble() * 20,
              random.nextInt(3) * random.nextDouble() * 20,
            ),
        ];
        final index = PlanIndex(bounds);
        for (var i = 0; i < 40; i++) {
          final area = Rect.fromLTWH(random.nextDouble() * 110 - 5, random.nextDouble() * 110 - 5, 15, 10);
          final found = <int>[];
          expect(
            index.any(area, (entry) {
              found.add(entry);
              return false;
            }),
            isFalse,
          );
          expect(found..sort(), [
            for (var i = 0; i < count; i++)
              if (bounds[i].inflate(1e-12).overlaps(area)) i,
          ]);
          var asked = 0;
          expect(
            index.any(area, (_) {
              asked++;
              return true;
            }),
            found.isNotEmpty,
          );
          expect(asked, math.min(1, found.length));
        }
      }
    });

    // Each wall's rectangle has all of the view, and no length has room.
    final slanted = planOf(walls: [for (var i = 0; i < 1000; i++) wall('w$i', i * 0.5, 0, i * 0.5 + 283, 283)]);

    // Most labels are tried in vain, and some near the end would have room.
    final crowded = planOf(
      symbols: [
        for (var i = 0; i < 2000; i++)
          {...symbol('s$i', 'table', 'furniture', i % 50 * 2, i ~/ 50 * 2), 'label': 'Label $i'},
      ],
    );

    test('the looks for the labels of one view are bounded, and the labels left out count', () {
      for (final data in [slanted, crowded]) {
        expect(data.analysis.isChecked, isTrue);
        final scene = PlanScene(data);
        var most = 0;
        for (final scale in [1.5, 2.0, 5.0, 10.0]) {
          final frame = _frame(
            data,
            scene: scene,
            viewport: PlanViewport(size: const Size(1600, 1000), center: const PlanPoint(200, 40), scale: scale),
          );
          expect(frame.looks, lessThanOrEqualTo(PlanFrame.mostLooks));
          expect(frame.labels.length + frame.hiddenLabels, frame.shapes.length);
          most = math.max(most, frame.looks);
        }
        expect(most, PlanFrame.mostLooks, reason: 'the bound is needed');
      }
      // A wall is asked only near its line, not in all of its rectangle.
      final near = _frame(
        slanted,
        viewport: const PlanViewport(size: Size(1600, 1000), center: PlanPoint(200, 40), scale: 10),
      );
      expect(near.looks, lessThan(PlanFrame.mostLooks));
      // A plan at the caps that can be read doesn't come near it.
      for (final scale in [6.0, 20.0, 60.0]) {
        final frame = _frame(
          _full,
          viewport: PlanViewport(size: const Size(1600, 1000), center: const PlanPoint(75, 25), scale: scale),
        );
        expect(frame.looks, lessThan(PlanFrame.mostLooks), reason: '$scale');
      }
    });

    test('the squares one view enters its items into are bounded, on a large screen too', () {
      final large = planOf(
        symbols: [
          for (var i = 0; i < 2000; i++)
            {
              ...symbol('s$i', 'rectangle', 'furniture', 0, 0),
              'size': [500, 500],
              'label': 'Hall',
            },
        ],
      );
      final swings = planOf(
        walls: [for (var i = 0; i < 1000; i++) wall('w$i', 0, i * 0.02, 60, i * 0.02)],
        openings: [for (var i = 0; i < 1000; i++) door('d$i', 'w$i', 1, 50)],
      );
      for (final (data, center) in [
        (large, const PlanPoint(0, 0)),
        (swings, const PlanPoint(30, 10)),
        (slanted, const PlanPoint(200, 40)),
      ]) {
        expect(data.analysis.isChecked, isTrue);
        final scene = PlanScene(data);
        for (final size in const [Size(1600, 1000), Size(3840, 2160)]) {
          for (final scale in [2.0, 10.0, 40.0]) {
            PlanFrame at(double pan) => _frame(
              data,
              scene: scene,
              viewport: PlanViewport(size: size, center: center + PlanPoint(pan, 0), scale: scale),
            );
            final frame = at(0);
            printOnFailure('$size at $scale: ${frame.filled} squares, ${frame.looks} looks');
            expect(frame.filled, lessThanOrEqualTo(PlanFrame.mostFilled));
            expect(frame.looks, lessThanOrEqualTo(PlanFrame.mostLooks));
            // What covers much of the screen is in no square at all.
            if (identical(data, large)) expect(frame.filled, lessThan(PlanFrame.mostLabels));
            expect(
              frame.labels.length + frame.hiddenLabels,
              frame.shapes.where((shape) => shape is! OpeningShape).length,
            );
            // The order is the plan's, so a small pan leaves the same labels.
            expect([for (final label in at(0).labels) label.shape.id], [for (final label in frame.labels) label.shape.id]);
          }
        }
      }
    });

    test('labels are clear of an item that covers much of the screen', () {
      final data = planOf(
        walls: [wall('w', -1, 0, 1, 0)],
        symbols: [
          for (final (id, y) in [('a', 2.5), ('b', -2.5)])
            {
              ...symbol(id, 'rectangle', 'furniture', 0, y),
              'size': [8, 4.9],
            },
        ],
      );
      final frame = _frame(
        data,
        viewport: const PlanViewport(size: _size, center: PlanPoint(0, 0), scale: 120),
      );
      expect(frame.labels, isEmpty);
      expect(frame.hiddenLabels, 1);
    });

    test('an area without room below its name is a hidden label', () {
      // A name is there at a height that has no second line.
      PlanFrame room4(double height, {List<String> walls = const ['s', 'e', 'n', 'w']}) => _frame(
        planOf(
          walls: rectangle(0, 0, 4, height),
          rooms: [room('r', 'Den', walls, 2, height / 2)],
        ),
        viewport: PlanViewport(size: _size, center: PlanPoint(2, height / 2), scale: 40),
      );
      List<int> linesOf(PlanFrame frame) => [
        for (final label in frame.labels)
          if (label.shape is RoomShape) label.lines.length,
      ];
      final seen = <int>{};
      for (var height = 0.3; height < 3; height += 0.05) {
        final frame = room4(height), lines = linesOf(frame), others = frame.labels.length - lines.length;
        seen.add(lines.firstOrNull ?? 0);
        // Its four lengths, and the name with the area.
        expect(4 - others + (lines.firstOrNull == 2 ? 0 : 1), frame.hiddenLabels, reason: '$height');
      }
      expect(seen, {0, 1, 2});
      // A room that isn't there has no area to leave out.
      final lost = room4(1, walls: ['gone']);
      expect(lost.hiddenLabels, 4 - (lost.labels.length - linesOf(lost).length));
    });

    test('a pan over the bound keeps the labels it has', () {
      final scene = PlanScene(crowded);
      var looks = 0;
      List<String> at(double x) {
        final frame = _frame(
          crowded,
          scene: scene,
          viewport: PlanViewport(size: const Size(1600, 1000), center: PlanPoint(50 + x, 40), scale: 3),
        );
        looks = frame.looks;
        return [for (final label in frame.labels) label.shape.id];
      }

      final first = at(0);
      expect(first, isNotEmpty);
      expect(looks, PlanFrame.mostLooks);
      expect(at(0), first);
      for (var step = 1; step <= 40; step++) {
        final now = at(step * 0.2);
        // In the same order, but for one or two where the looks end.
        final shared = math.min(now.length, first.length);
        expect(shared, greaterThan(first.length - 3));
        expect(now.take(shared), first.take(shared));
      }
    });

    test('a line is broken into dashes only where it shows', () {
      final strokes = PlanStrokes(Offset.zero & _size)
        ..line(const Offset(-5e12, 10), const Offset(5e12, 10), PlanPen(_look.text, 2, PlanPattern.dashed));
      expect(strokes.pieces, inInclusiveRange(90, 115));
      strokes.line(const Offset(-10, -500), const Offset(-1000, 500), PlanPen(_look.text, 2, PlanPattern.dashed));
      expect(strokes.pieces, lessThan(115));
    });

    test('dashes have a limit, and the lines after it are whole', () {
      final strokes = PlanStrokes(Offset.zero & _size);
      final pen = PlanPen(_look.text, 2, PlanPattern.dotted);
      for (var i = 0; i < 2000; i++) {
        strokes.line(Offset(0, i / 3), Offset(1000, i / 3), pen);
      }
      expect(strokes.pieces, lessThan(PlanStrokes.mostDashes + 2300));
    });
  });

  group('labels', () {
    String text(PlacedLabel label) => [for (final line in label.lines) line.text!.toPlainText()].join(' / ');

    test('never touch each other, a wall, or the edge, but for a selected one', () {
      for (final scale in [6.0, 20.0, 47.0, 130.0]) {
        final frame = _frame(
          _full,
          viewport: PlanViewport(size: _size, center: const PlanPoint(20, 20), scale: scale),
        );
        for (final (i, label) in frame.labels.indexed) {
          expect((Offset.zero & _size).intersect(label.rect), label.rect);
          for (final other in frame.labels.skip(i + 1)) {
            expect(label.rect.overlaps(other.rect), isFalse, reason: '${text(label)}, ${text(other)}');
          }
          for (final shape in frame.shapes.whereType<WallShape>()) {
            final a = frame.viewport.toScreen(shape.wall.a), b = frame.viewport.toScreen(shape.wall.b);
            expect(clipSegment(a, b, label.rect), isNull);
          }
        }
        final wanted = frame.shapes.where((shape) => shape is WallShape || shape is SymbolShape || shape is RoomShape);
        // An area that is left out below its room's name is one more.
        final areas = frame.labels.where(
          (label) => switch (label.shape) {
            RoomShape(:final face, isLost: false, sharesFace: false) => face?.area != null && label.lines.length == 1,
            _ => false,
          },
        );
        expect(frame.labels.length + frame.hiddenLabels, wanted.length + areas.length);
      }
    });

    test('names go before symbols, symbols before lengths, a long wall before a short one', () {
      final data = planOf(
        walls: [...rectangle(0, 0, 6, 4), wall('short', 8, 0, 10, 0), wall('long', 8, 2, 13, 2)],
        rooms: [
          room('lost', 'Attic', ['x'], 10, 3),
          room('r', 'Hall', ['s', 'e', 'n', 'w']),
        ],
        symbols: [
          {...symbol('y', 'chair', 'furniture', 11, 0.8), 'label': 'Chair'},
        ],
      );
      // The order they get their place in.
      final ids = [for (final label in _frame(data).labels) label.shape.id];
      expect(ids, hasLength(9));
      expect(ids.take(3), ['r', 'lost', 'y']);
      expect(ids.indexOf('long'), lessThan(ids.indexOf('short')));
    });

    test('a selected item\'s label always shows', () {
      final data = planOf(walls: [for (var i = 0; i < 40; i++) wall('w$i', 0, i * 0.02, 1 + i * 0.01, i * 0.02)]);
      final view = PlanViewport.fitted(const Size(300, 200), PlanScene(data).content!.inflate(3));
      final plain = _frame(data, viewport: view);
      expect(plain.labels.map((label) => label.shape.id), isNot(contains('w0')));
      final marked = _frame(
        data,
        viewport: view,
        marks: const PlanMarks(selected: {'w0', 'w7'}),
      );
      expect(marked.labels.take(2).map((label) => label.shape.id).toSet(), {'w0', 'w7'});
      expect(marked.labels.first.lines.single.text!.style!.color, _look.accent);
      for (final label in marked.labels) {
        expect((Offset.zero & const Size(300, 200)).intersect(label.rect), label.rect);
      }
    });

    test('a length is outside the only room at its wall, clear of its openings', () {
      final data = planOf(walls: rectangle(0, 0, 6, 4), openings: [window('o', 's', 1, 4.8)]);
      final frame = _frame(
        data,
        viewport: const PlanViewport(size: _size, center: PlanPoint(3, 2), scale: 100),
      );
      final room = frame.screenRect(const Rect.fromLTRB(0, 0, 6, 4));
      for (final label in frame.labels) {
        expect(room.contains(label.rect.center), isFalse, reason: '${label.shape.id} ${label.rect}, $room');
      }
      final south = frame.labels.firstWhere((label) => label.shape.id == 's');
      expect(frame.viewport.toPlan(south.rect.center).x, closeTo(0.5, 0.01));
    });

    test('are clear of symbols and pins at every scale, or hidden', () {
      final data = planOf(
        walls: rectangle(0, 0, 6, 5),
        rooms: [
          room('r', 'Living room', ['s', 'e', 'n', 'w']),
        ],
        symbols: [
          for (var i = 0; i < 12; i++) symbol('y$i', 'outlet', 'electrical', 0.7 + i % 4 * 1.5, 0.8 + i ~/ 4 * 1.6),
        ],
        pins: [pin('p', 3, 3.3)],
      );
      var shown = 0, hidden = 0;
      for (var scale = 10.0; scale < 200; scale += 3) {
        final frame = _frame(
          data,
          viewport: PlanViewport(size: _size, center: const PlanPoint(3, 2.5), scale: scale),
        );
        final names = frame.labels.where((label) => label.shape is RoomShape);
        names.isEmpty ? hidden++ : shown++;
        for (final label in frame.labels) {
          for (final shape in frame.shapes) {
            if (shape is! SymbolShape && shape is! PinShape) continue;
            expect(frame.drawnRect(shape).overlaps(label.rect), isFalse, reason: '${shape.id} at $scale');
          }
        }
      }
      expect(shown, greaterThan(0));
      expect(hidden, greaterThan(0));
    });

    test('a length is by its own wall only, or hidden', () {
      PlanFrame narrow(double width) => _frame(
        planOf(walls: [wall('long', 0, 0, 0, 4), wall('top', 0, 4, 9, 4), wall('near', width, 0, width, 3.9)]),
        viewport: const PlanViewport(size: _size, center: PlanPoint(3, 2), scale: 40),
      );
      Iterable<Rect> lengthOf(PlanFrame frame, String id) => [
        for (final label in frame.labels)
          if (label.shape.id == id) label.rect,
      ];
      for (final width in [0.4, 1.0, 1.6, 2.2, 4.0]) {
        final frame = narrow(width);
        for (final label in frame.labels) {
          for (final other in frame.shapes.whereType<WallShape>()) {
            if (identical(other, label.shape)) continue;
            final a = frame.viewport.toScreen(other.wall.a), b = frame.viewport.toScreen(other.wall.b);
            final rect = label.rect;
            final across = [
              Rect.fromLTRB(rect.left - 16, rect.top, rect.right + 16, rect.bottom),
              Rect.fromLTRB(rect.left, rect.top - 16, rect.right, rect.bottom + 16),
            ];
            for (final area in across) {
              expect(clipSegment(a, b, area), isNull, reason: '${label.shape.id} by ${other.id}, $width');
            }
          }
        }
        expect(lengthOf(frame, 'top'), hasLength(1));
      }
      // Longer than its wall, it would be at the next one too.
      final pieces = _frame(
        planOf(walls: [for (var i = 0; i < 6; i++) wall('w$i', i, 0, i + 1, 0)], more: {'scaled': true}),
        viewport: const PlanViewport(size: _size, center: PlanPoint(3, 0), scale: 24),
      );
      expect(pieces.labels, isEmpty);
      expect(pieces.hiddenLabels, 6);
      final alone = _frame(
        planOf(walls: [wall('w', 0, 0, 1, 0)], more: {'scaled': true}),
        viewport: const PlanViewport(size: _size, center: PlanPoint(0, 0), scale: 24),
      );
      expect(alone.labels, isEmpty);
      expect(alone.hiddenLabels, 1);
      // And by a table it could be the table's.
      final table = _frame(
        planOf(
          walls: [wall('w', 0, 0, 2, 0)],
          symbols: [
            for (final y in [-0.72, 0.72])
              {
                ...symbol('t$y', 'table', 'furniture', 1, y),
                'size': [2, 0.5],
              },
          ],
        ),
        viewport: const PlanViewport(size: _size, center: PlanPoint(1, 0), scale: 50),
      );
      expect(table.labels, isEmpty);
    });

    test('what needs repair has a sign that is no color', () {
      final data = planOf(
        walls: [...rectangle(0, 0, 4, 3), wall('a', 6, 0, 9, 0), wall('b', 7, 0, 10, 0)],
        openings: [window('o1', 'w', 1, 1), window('o2', 'w', 1.5, 1), door('d', 's', 3.5, 1)],
        rooms: [
          room('r1', 'Study', ['s', 'e', 'n', 'w'], 1, 1),
          room('r2', 'Office', ['s', 'e', 'n', 'w'], 2, 2),
          room('gone', 'Pantry', ['x'], 8, 2),
        ],
      );
      final scene = PlanScene(data);
      final repairs = {
        for (final shape in scene.shapes)
          if (shape.needsRepair) shape.id,
      };
      expect(repairs, {'a', 'b', 'o1', 'o2', 'd', 'r1', 'r2'});
      final dropped = <String>{};
      for (final scale in [3.0, 8.0, 15.0, 30.0, 60.0, 100.0, 140.0]) {
        final frame = _frame(
          data,
          scene: scene,
          viewport: PlanViewport(size: _size, center: const PlanPoint(5, 1.5), scale: scale),
        );
        final signed = {for (final sign in frame.signs) sign.shape.id};
        for (final label in frame.labels) {
          final id = label.shape.id, words = label.lines.length > 1;
          if (label.signWidth > 0) signed.add(id);
          if (label.shape is RoomShape) {
            // The words or the sign, for a name on no room too.
            expect(label.signWidth > 0, !words, reason: '$id at $scale');
            if (!words) dropped.add(id);
            if (words) signed.add(id);
          }
        }
        // Zoomed in more, some are out of the view.
        if (scale <= 100) expect(signed, containsAll(repairs), reason: 'at $scale');
      }
      expect(dropped, containsAll(['r1', 'gone']));

      final far = _frame(
        planOf(pins: [pin('p', 200000, 0)], symbols: [symbol('y', 'chair', 'furniture', 200001, 0)]),
        viewport: const PlanViewport(size: _size, center: PlanPoint(200000, 0), scale: 50),
      );
      expect({for (final sign in far.signs) sign.shape.id}, {'p', 'y'});
    });

    testWidgets('the signs are painted, in a label and at an item', (t) async {
      final frame = _frame(
        planOf(walls: [wall('a', 0, 0, 5, 0), wall('b', 4, 0, 9, 0)]),
        viewport: const PlanViewport(size: _size, center: PlanPoint(4.5, 0), scale: 100),
      );
      final far = _frame(
        planOf(symbols: [symbol('y', 'chair', 'furniture', 200000, 0)]),
        viewport: const PlanViewport(size: _size, center: PlanPoint(200000, 0), scale: 20),
      );
      final label = frame.labels.firstWhere((label) => label.signWidth > 0);
      final left = label.rect.center.dx - (label.lines.first.width + label.signWidth) / 2;
      for (final (shown, sign) in [
        (frame, Offset(left + label.signWidth / 2 - 1.5, label.rect.top + label.lines.first.height / 2)),
        (far, far.signs.single.center),
      ]) {
        final recorder = ui.PictureRecorder();
        PlanPainter(shown, showGrid: false).paint(Canvas(recorder), _size);
        final picture = recorder.endRecording();
        final pixels = await t.runAsync(() async {
          final image = await picture.toImage(_size.width.toInt(), _size.height.toInt());
          final bytes = await image.toByteData();
          image.dispose();
          return bytes;
        });
        picture.dispose();
        Color at(Offset place) {
          final from = (place.dy.floor() * _size.width.toInt() + place.dx.floor()) * 4;
          return Color.fromARGB(
            pixels!.getUint8(from + 3),
            pixels.getUint8(from),
            pixels.getUint8(from + 1),
            pixels.getUint8(from + 2),
          );
        }

        // Filled at both sides of the mark, which isn't.
        expect(at(sign + const Offset(-2.5, 2.5)), _look.error);
        expect(at(sign + const Offset(2.5, 2.5)), _look.error);
        expect(at(sign), isNot(_look.error));
      }
    });

    test('a selected pin has a ring too, in every size', () {
      final scene = PlanScene(planOf(pins: [pin('p', 0, 0), pin('q', 2, 0)]));
      for (final scale in [10.0, 100.0]) {
        void Function(Canvas) drawing(PlanMarks marks) {
          final frame = _frame(
            scene.data,
            scene: scene,
            marks: marks,
            viewport: PlanViewport(size: _size, center: const PlanPoint(1, 0), scale: scale),
          );
          return (canvas) => PlanPainter(frame, showGrid: false).paint(canvas, _size);
        }

        final ring = paints
          ..circle(color: _look.accentSoft)
          ..circle(color: _look.accent, style: PaintingStyle.stroke, strokeWidth: 2);
        expect(drawing(const PlanMarks(selected: {'p'})), ring);
        expect(drawing(const PlanMarks()), isNot(ring));
      }
    });
    test('a pin is smaller in a small drawing, but can be made out', () {
      double height(double scale) => _frame(
        planOf(pins: [pin('p', 0, 0)]),
        viewport: PlanViewport(size: _size, center: const PlanPoint(0, 0), scale: scale),
      ).pinHeight;
      expect(
        [
          for (final scale in [0.01, 17.0, 45.0, 100.0, 5000.0]) height(scale),
        ],
        [12, 12, 18, 24, 24],
      );
    });

    test('a length follows the part of its wall that shows', () {
      final data = planOf(walls: [wall('w', 0, 0, 1000, 0)]);
      final frame = _frame(
        data,
        viewport: const PlanViewport(size: _size, center: PlanPoint(900, 0), scale: 100),
      );
      expect(text(frame.labels.single), '1000.00');
      expect(frame.labels.single.rect.center.dx, closeTo(500, 1));
    });

    test('a room says its area, or why it has none', () {
      List<String> labels(PlanData data) => [
        for (final label in _frame(data).labels)
          if (label.shape is RoomShape) text(label),
      ];
      final walls = rectangle(0, 0, 8, 8);
      const face = ['s', 'e', 'n', 'w'];
      expect(labels(planOf(walls: walls, rooms: [room('r', 'Hall', face)], more: {'scaled': true})), [
        'Hall / 64.00 m²',
      ]);
      expect(
        labels(
          planOf(
            walls: [
              ...walls,
              ...rectangle(3, 3, 1, 1, prefix: 'in'),
            ],
            rooms: [room('r', 'Hall', face)],
          ),
        ),
        ['Hall / no area'],
      );
      expect(
        labels(
          planOf(
            walls: walls,
            rooms: [
              room('r', 'Hall', ['s'], 4, 4),
            ],
          ),
        ),
        ['Hall / not in a closed room'],
      );
      expect(
        labels(planOf(walls: walls, rooms: [room('a', 'One', face, 4, 2), room('b', 'Two', face, 4, 6)])).toSet(),
        {'One / two names for one room', 'Two / two names for one room'},
      );
    });

    test('of any length and content are one line of bounded width', () {
      final data = planOf(
        walls: [wall('w', 0, 0, 9, 0)],
        symbols: [
          {...symbol('s', 'table', 'furniture', 4, 4), 'label': 'a\nb\u2028${'long ' * 20000}'},
        ],
        rooms: [
          room('r', '\n\n', ['x'], 4, 2),
        ],
      );
      for (final label in _frame(data).labels) {
        expect(label.rect.width, lessThan(200));
        expect(text(label), isNot(contains('\n')));
      }
      expect(_frame(data).labels.map(text), contains(startsWith('Room without a name')));
    });
  });

  group('what is drawn', () {
    test('a hidden layer isn\'t, nor counted, and its items with it', () {
      final data = planOf(
        walls: rectangle(0, 0, 4, 3),
        openings: [door('d', 's', 1, 0.9)],
        rooms: [
          room('r', 'Hall', ['s', 'e', 'n', 'w']),
        ],
        symbols: [
          symbol('y1', 'outlet', 'electrical', 1, 1),
          symbol('y2', 'sink', 'plumbing', 2, 1),
          {...symbol('bad', 'fountain', 'plumbing', 3, 1)},
        ],
        pins: [pin('i', 1, 2)],
      );
      Set<Type> shown(String layer) => {
        for (final shape in PlanScene(
          data.change(
            keys: {
              'layers': {
                layer: {'visible': false},
              },
            },
          ),
        ).shapes)
          shape.runtimeType,
      };
      expect(PlanScene(data).shapes, hasLength(4 + 1 + 1 + 3 + 1));
      expect(shown('structure'), {SymbolShape, UnusableShape});
      expect(shown('plumbing'), isNot(contains(UnusableShape)));
      expect(shown('electrical'), contains(UnusableShape));
    });

    test('layers and problems have patterns of their own', () {
      expect({for (final layer in PlanLayer.values) PlanPattern.of(layer).lengths.join(' ')}, hasLength(4));
      expect(PlanPattern.of(PlanLayer.structure), PlanPattern.solid);
      expect(PlanPattern.values.map((pattern) => pattern.lengths.join(' ')).toSet(), hasLength(5));
    });

    test('each symbol has lines of its own, inside its square', () {
      final seen = <String>{};
      for (final kind in SymbolKind.values) {
        final lines = symbolLines(kind), all = [...lines.outline, ...lines.details];
        expect(seen.add('$all'), isTrue);
        for (final point in all.expand((line) => line)) {
          expect(math.max(point.dx.abs(), point.dy.abs()), lessThanOrEqualTo(0.5000001), reason: kind.id);
        }
      }
    });

    test('a door opens from its hinge to its side', () {
      OpeningShape opening(Map<String, Object?> json) =>
          PlanScene(planOf(walls: [wall('w', 0, 0, 4, 0)], openings: [json])).shapes.whereType<OpeningShape>().single;
      for (final (hinge, swing, at, end) in [
        ('a', 'left', (1, 0), (1, 1)),
        ('a', 'right', (1, 0), (1, -1)),
        ('b', 'left', (2, 0), (2, 1)),
        ('b', 'right', (2, 0), (2, -1)),
      ]) {
        final shape = opening(door('d', 'w', 1, 1, hinge: hinge, swing: swing));
        expectPoint(shape.hinge, at.$1, at.$2);
        expectPoint(shape.leafEnd!, end.$1, end.$2);
        expectPoint(shape.latch, 3 - at.$1, 0);
      }
      expect(opening(window('o', 'w', 1, 1)).leafEnd, isNull);
    });

    test('a door has its arc in its bounds', () {
      OpeningShape on(List<num> end, {String hinge = 'a', String swing = 'left'}) => PlanScene(
        planOf(
          walls: [wall('w', 0, 0, end[0], end[1])],
          openings: [door('d', 'w', 0, 1, hinge: hinge, swing: swing)],
        ),
      ).shapes.whereType<OpeningShape>().single;
      final side = math.sqrt1_2;
      // Up from its hinge, between its two ends.
      final bounds = on([3, 3]).bounds;
      expect(bounds.left, near(-side));
      expect(bounds.right, near(side));
      expect(bounds.top, near(0));
      expect(bounds.bottom, near(1));
      final down = on([-3, -3]).bounds;
      expect(down.top, near(-1));
      final right = on([3, 3], swing: 'right').bounds;
      expect(right.right, near(1));
      expect(right.top, near(-side));
      final left = on([3, 3], hinge: 'b').bounds;
      expect(left.left, near(side - 1));
      expect(left.right, near(side));
      expect(on([4, 0]).bounds, const Rect.fromLTRB(0, 0, 1, 1));
    });

    test('the arc of a door is round at any size', () {
      final data = planOf(walls: [wall('w', 0, 0, 4, 0)], openings: [door('d', 'w', 1, 1)]);
      for (final scale in [10.0, 30.0, 67.0, 150.0, 400.0, 1200.0]) {
        final view = PlanViewport(size: const Size(6000, 6000), center: const PlanPoint(1, 0), scale: scale);
        final painted = PaintedCanvas(), hinge = view.toScreen(const PlanPoint(1, 0));
        PlanPainter(_frame(data, viewport: view), showGrid: false).paint(painted, view.size);
        bool isOn(Offset point) => ((point - hinge).distance - scale).abs() < 0.01;
        final arc = painted.lines.where((line) => isOn(line.a) && isOn(line.b)).toList();
        expect(arc, isNotEmpty);
        for (final (:a, :b, width: _) in arc) {
          // Less than a tenth of a pixel of an export from round.
          expect(scale - ((a + b) / 2 - hinge).distance, lessThan(0.051), reason: '$scale');
        }
      }
    });

    test('a symbol has the pattern of its layer from where each outline holds five of it', () {
      // The share of an outline that is painted.
      double share(String kind, String layer, double pixels) {
        final data = planOf(
          symbols: [
            {...symbol('s', kind, layer, 0, 0), 'size': [1, 1]},
          ],
        );
        final view = PlanViewport(size: _size, center: const PlanPoint(0, 0), scale: pixels);
        final painted = PaintedCanvas();
        PlanPainter(_frame(data, viewport: view), showGrid: false).paint(painted, view.size);
        final all = painted.lines.where((line) => line.width == 1.5);
        final drawn = all.fold(0.0, (sum, line) => sum + (line.b - line.a).distance);
        final whole = symbolLines(SymbolKind.values.firstWhere((other) => other.id == kind)).outline.fold(0.0, (
          sum,
          line,
        ) {
          for (var i = 1; i < line.length; i++) {
            sum += (line[i] - line[i - 1]).distance * pixels;
          }
          return sum;
        });
        return drawn / whole;
      }

      for (final (kind, layer, solid, broken) in [
        // 50 pixels round a circle and round a square, 82.5, and 22.5.
        ('outlet', 'electrical', 15.0, 17.0),
        ('light', 'electrical', 26.0, 28.0),
        ('rectangle', 'electrical', 12.4, 12.6),
        ('rectangle', 'plumbing', 20.5, 20.7),
        ('toilet', 'plumbing', 30.0, 40.0),
        ('rectangle', 'furniture', 9.9, 10.1),
      ]) {
        expect(share(kind, layer, solid), closeTo(1, 0.01), reason: '$kind $solid');
        expect(share(kind, layer, broken), lessThan(0.85), reason: '$kind $broken');
      }
    });

    test('the label of a symbol is clear of the symbol', () {
      var beside = 0, inside = 0;
      for (final kind in ['table', 'rectangle', 'chair']) {
        for (final angle in [0, 30, 45, 90]) {
          for (final blocked in [false, true]) {
            final data = planOf(
              walls: [
                // Above and below it, so only its sides have room.
                if (blocked) ...[wall('up', -1.2, 1.25, 1.2, 1.25), wall('down', -1.2, -1.25, 1.2, -1.25)],
              ],
              symbols: [
                {
                  ...symbol('s', kind, 'furniture', 0, 0, angle: angle),
                  'size': [2, 1.4],
                  'label': 'Table',
                },
              ],
            );
            for (final scale in [40.0, 50.0, 60.0, 80.0]) {
              final frame = _frame(
                data,
                viewport: PlanViewport(size: _size, center: const PlanPoint(0, 0), scale: scale),
              );
              final label = frame.labels.where((label) => label.shape is SymbolShape).firstOrNull;
              if (label == null) continue;
              final shape = label.shape as SymbolShape, painted = label.rect.inflate(2);
              for (final line in symbolLines(shape.symbol.kind).outline) {
                for (var i = 1; i < line.length; i++) {
                  expect(
                    clipSegment(
                      frame.viewport.toScreen(shape.at(line[i - 1])),
                      frame.viewport.toScreen(shape.at(line[i])),
                      painted,
                    ),
                    isNull,
                    reason: '$kind at $angle, $scale',
                  );
                }
              }
              if (label.rect.center.dx != _size.width / 2) beside++;
              if (label.rect.contains(_size.center(Offset.zero))) inside++;
            }
          }
        }
      }
      expect(beside, greaterThan(0));
      expect(inside, greaterThan(0));
    });

    test('a turned and mirrored symbol is where its corners are', () {
      final shape =
          PlanScene(planOf(symbols: [symbol('s', 'chair', 'furniture', 2, 1, angle: 90, mirrored: true)])).shapes.single
              as SymbolShape;
      // Its back is to the left, its right side was flipped to the lower side.
      expectPoint(shape.at(const Offset(0, 0.5)), 1.75, 1);
      expectPoint(shape.at(const Offset(0.5, 0)), 2, 0.75);
      final unit = shape.unitAt(shape.at(const Offset(0.2, -0.4)));
      expect(unit.dx, near(0.2));
      expect(unit.dy, near(-0.4));
    });

    test('a wall is broken where its openings are', () {
      final shape = PlanScene(
        planOf(
          walls: [wall('w', 0, 0, 10, 0)],
          openings: [
            window('c', 'w', 9.5, 3),
            window('b', 'w', 2, 2),
            window('a', 'w', 1, 2),
            window('in', 'w', 1.2, 0.5),
            window('z', 'w', -1, 1.5),
          ],
        ),
      ).shapes.whereType<WallShape>().single;
      expect([for (final (:from, :to) in shape.solid) (from, to)], [(0.5, 1.0), (4.0, 9.5)]);
    });

    test('lines of the grid are never closer than 8 pixels', () {
      for (final units in ['metric', 'imperial']) {
        final data = planOf(walls: [wall('w', 0, 0, 0.01, 0)], more: {'units': units});
        for (final scale in [0.004, 0.3, 5.0, 26.0, 79.0, 81.0, 5000.0]) {
          final view = PlanViewport(size: _size, center: const PlanPoint(3, 3), scale: scale);
          _paint(_frame(data, viewport: view), showGrid: false);
          final without = PlanPainter.pieces;
          _paint(_frame(data, viewport: view));
          final lines = PlanPainter.pieces - without;
          expect(lines, lessThanOrEqualTo((_size.width + _size.height) / closestGridLines + 2), reason: '$scale');
          // Nor far apart, while the cells are small.
          if (scale < 80) expect(lines, greaterThan(40), reason: '$scale');
        }
      }
    });
  });

  group('hostile data', () {
    const huge = 1.7e308;
    final wild = <Object?>[
      0, 1, -1, 1e-320, 1e-7, 1e5, 1e9, 1e12, -1e300, huge, -huge, null, 'x', true, <Object?>[], //
    ];

    testWidgets('any numbers anywhere are drawn or left out', (t) async {
      final random = math.Random(3);
      Object? any() => wild[random.nextInt(wild.length)];
      Object? point() => random.nextInt(9) == 0 ? any() : [any(), any()];
      for (var round = 0; round < 150; round++) {
        num number() => [0, 1, 4, 1e-320, 1e5, 1e9, -1e300, huge][random.nextInt(8)];
        final data = planOf(
          walls: [
            {
              'id': 'w0',
              'a': [0, 0],
              'b': [number(), number()],
            },
            for (var i = 1; i < 6; i++) {'id': 'w$i', 'a': point(), 'b': point()},
            any(),
          ],
          openings: [
            for (var i = 0; i < 4; i++) door('o$i', 'w$i', number(), number(), hinge: i.isEven ? 'a' : 'b'),
            window('o9', 'w0', number(), number()),
          ],
          rooms: [
            room('r', 'Hall', ['w0'], number(), number()),
            any(),
          ],
          symbols: [
            for (var i = 0; i < 4; i++)
              {
                ...symbol('s$i', SymbolKind.values[i].id, 'furniture', number(), number(), angle: number()),
                'size': [number(), number()],
                'label': 'Label',
              },
            {'at': point()},
          ],
          pins: [pin('p', number(), number())],
        );
        final scene = PlanScene(data);
        for (final viewport in [
          PlanViewport.fitted(_size, scene.content),
          const PlanViewport(size: _size, center: PlanPoint(0, 0), scale: 5000),
          const PlanViewport(size: _size, center: PlanPoint(1e5, -1e5), scale: 0.004),
        ]) {
          expect(viewport.scale.isFinite && viewport.scale > 0, isTrue);
          _paint(
            _frame(
              data,
              scene: scene,
              viewport: viewport,
              marks: const PlanMarks(selected: {'w0', 'w1', 's0', 'o0', 'r', 'p'}),
            ),
          );
          expect(PlanPainter.pieces, lessThan(20000));
        }
        expect(t.takeException(), isNull);
      }
      await pumpView(t, planOf(walls: [wall('w', 0, 0, huge, huge)], symbols: [any()]));
      expect(t.takeException(), isNull);
    });

    test('something out of the plan\'s bounds doesn\'t take the fit with it', () {
      final data = planOf(walls: [...rectangle(0, 0, 4, 3), wall('far', 0, 0, 1e8, 0)]);
      expect(PlanScene(data).content, const Rect.fromLTRB(0, 0, 4, 3));
    });

    test('a symbol and a door at the edge of the bounds are in the fit when they are accepted', () {
      const most = PlanLimits.coordinate;
      Map<String, Object?> sized(num x, num y, num width, num height, {num angle = 0}) => {
        ...symbol('s', 'chair', 'furniture', x, y, angle: angle),
        'size': [width, height],
      };
      for (final (json, content) in [
        (sized(most, 0, 0.5, 0.5), const Rect.fromLTRB(most - 0.25, -0.25, most + 0.25, 0.25)),
        (sized(0, -most, 2, 1), const Rect.fromLTRB(-1, -most - 0.5, 1, -most + 0.5)),
        (sized(-most, most, 2, 1, angle: 90), const Rect.fromLTRB(-most - 0.5, most - 1, -most + 0.5, most + 1)),
        (sized(most, 0, most, 1), const Rect.fromLTRB(most / 2, -0.5, most * 1.5, 0.5)),
      ]) {
        final data = planOf(symbols: [json]);
        expect(data.analysis.problems, isEmpty);
        expect(PlanScene(data).content, rectMoreOrLessEquals(content, epsilon: 1e-6));
      }
      // Its leaf opens past the bounds.
      final doored = planOf(walls: [wall('w', most, 0, most, 3)], openings: [door('d', 'w', 1, 1, swing: 'right')]);
      expect(doored.analysis.problems, isEmpty);
      expect(PlanScene(doored).content!.right, closeTo(most + 1, 1e-6));

      // What is out of them needs repair, and takes no fit with it.
      for (final json in [sized(most + 1, 0, 0.5, 0.5), sized(0, 0, most + 1, 1)]) {
        final data = planOf(symbols: [json]);
        expect(data.analysis.problems.single.kind, PlanProblemKind.outOfBounds);
        expect(PlanScene(data).content, isNull);
      }
    });

    testWidgets('50,000 items are drawn, with a bounded number of labels', (t) async {
      final many = planOf(
        walls: [for (var i = 0; i < 20000; i++) wall('w$i', i % 200, i ~/ 200, i % 200 + 0.9, i ~/ 200)],
        symbols: [
          for (var i = 0; i < 30000; i++) {...symbol('s$i', 'bed', 'furniture', i % 200, i ~/ 200), 'label': 'Bed $i'},
        ],
      );
      expect(many.analysis.isChecked, isFalse);
      final laidOut = PlanTexts.layouts;
      final state = await pumpView(t, many, size: const Size(900, 700));
      expect(t.takeException(), isNull);
      expect(PlanPainter.painted, 50000);
      expect(state.frame!.labels.length + state.frame!.hiddenLabels, 50000);
      expect(PlanTexts.layouts - laidOut, lessThanOrEqualTo(PlanFrame.mostLabels));
    });

    test('30,000 large symbols in one place are drawn with bounded dashes', () {
      final many = planOf(
        symbols: [
          for (var i = 0; i < 30000; i++)
            {
              ...symbol('s$i', 'rectangle', 'furniture', 0, 0),
              'size': [500, 500],
            },
        ],
      );
      _paint(_frame(many));
      expect(PlanPainter.painted, 30000);
      expect(PlanPainter.pieces, lessThan(PlanStrokes.mostDashes + 4 * 30000 + 5000));
    });
  });

  group('the module', () {
    final module = PlanModule();

    test('a template box has the plan\'s proportions, within bounds', () {
      Size? sized(PlanData data) => module.templateSize(data, const Size(1, 1));
      expect(sized(PlanData.empty()), isNull);
      expect(sized(planOf(walls: rectangle(0, 0, 10, 6))), const Size(612, 412));
      expect(sized(planOf(walls: rectangle(0, 0, 1, 1))), const Size(320, 240));
      expect(sized(planOf(walls: [wall('w', 0, 0, 90000, 0)])), const Size(960, 240));
      final large = sized(planOf(walls: rectangle(0, 0, 60, 60)))!;
      expect(large.height, 640);
      expect(large.width, closeTo(640, 1));
    });

    test('its boxes fill Focus view', () {
      expect(module.focusLayout, FocusLayout.fill);
      expect(module.codec.typeId, 'noted.plan');
    });
  });
}
