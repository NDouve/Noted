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
        expect(frame.labels.length + frame.hiddenLabels, wanted.length);
      }
    });

    test('names go before symbols, symbols before lengths, a long wall before a short one', () {
      // Everything wants the same place.
      final data = planOf(
        walls: [wall('short', 0, 0.02, 0.6, 0.02), wall('long', -1, 0, 1.6, 0)],
        rooms: [
          room('r', 'Hall', ['x'], 0.3, 0.12),
        ],
      );
      final labels = _frame(
        data,
        viewport: const PlanViewport(size: Size(120, 60), center: PlanPoint(0.3, 0.1), scale: 40),
      ).labels;
      expect(text(labels.first), startsWith('Hall'));
      expect(labels.map(text), isNot(contains('0.60')));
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
        ['Hall / not on a closed room'],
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

    test('a turned and mirrored symbol is where its corners are', () {
      final shape =
          PlanScene(planOf(symbols: [symbol('s', 'chair', 'furniture', 2, 1, angle: 90, mirrored: true)])).shapes.single
              as SymbolShape;
      // Its back is to the left, its right side was flipped to the lower side.
      expectPoint(shape.at(const Offset(0, 0.5)), 1.75, 1);
      expectPoint(shape.at(const Offset(0.5, 0)), 2, 0.75);
    });

    test('a wall is broken where its openings are', () {
      final shape = PlanScene(
        planOf(
          walls: [wall('w', 0, 0, 10, 0)],
          openings: [
            window('c', 'w', 9.5, 3),
            window('b', 'w', 2, 2),
            window('a', 'w', 1, 2),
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
              marks: const PlanMarks(selected: {'w0', 'w1', 's0', 'o0', 'r', 'p'}, hovered: 's1'),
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

    test('its boxes fill Focus view, and it exports nothing yet', () {
      expect(module.focusLayout, FocusLayout.fill);
      expect(module.exportFormats(PlanData.empty()), isEmpty);
      expect(module.codec.typeId, 'noted.plan');
    });
  });
}
