// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The picture an export makes of a plan, and what is said with it.

import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_frame.dart';
import 'package:noted_box_plan/src/ui/plan_legend.dart';
import 'package:noted_box_plan/src/ui/plan_painter.dart';
import 'package:noted_box_plan/src/ui/plan_picture.dart';
import 'package:noted_box_plan/src/ui/plan_scene.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'plan_test_support.dart';
import 'plan_ui_support.dart';

const Map<String, Object?> _scaled = {'scaled': true};

PlanData _room({
  Map<String, Object?> more = _scaled,
  List<Object?> symbols = const [],
  List<Object?> pins = const [],
}) => planOf(
  more: more,
  walls: rectangle(0, 0, 4, 3),
  rooms: [
    room('r', 'Kitchen', ['s', 'e', 'n', 'w']),
  ],
  symbols: symbols,
  pins: pins,
);

Map<String, Object?> _hide(List<String> layers) => {
  'scaled': true,
  'layers': {
    for (final layer in layers) layer: {'visible': false},
  },
};

final List<Object?> _symbols = [
  symbol('lamp', 'light', 'electrical', 1, 1),
  symbol('sink', 'sink', 'plumbing', 2, 1),
  symbol('chair', 'chair', 'furniture', 3, 1),
];

PlanFrame _frame(WidgetTester t) => (t.widget<CustomPaint>(find.byKey(planPictureKey)).painter! as PlanPainter).frame;

PlanLegendPainter _legend(WidgetTester t) =>
    t.widget<CustomPaint>(find.byKey(planLegendKey)).painter! as PlanLegendPainter;

List<String> _texts(WidgetTester t) => _legend(t).legend.textsIn(_legend(t).view);

List<String> _labels(PlanFrame frame) => [
  for (final label in frame.labels)
    for (final line in label.lines) line.plainText,
];

final class _Host {
  _Host({this.png = const [1, 2, 3], this.size = newPlanBoxSize});

  final List<int>? png;
  final Size size;
  int renders = 0;

  Future<ExportedFile?> export(PlanData data, [ExportFormat format = ExportFormat.png]) => PlanModule().hostExport(
    data,
    format,
    ExportContext(
      size: size,
      viewRenderer: () async {
        renders++;
        return png == null ? null : Uint8List.fromList(png!);
      },
    ),
  );
}

Future<String?> _notice(PlanData data, {Size size = newPlanBoxSize}) async =>
    (await _Host(size: size).export(data))!.notice;

void main() {
  group('the picture', () {
    testWidgets('has the drawing and the legend, and nothing of the box around them', (t) async {
      await pumpPicture(t, _room());
      expect(find.byType(PlanBoxView), findsNothing);
      expect(find.byKey(planStatusKey), findsNothing);
      expect(find.byType(IconButton), findsNothing);
      expect(find.byType(Text), findsNothing);
      final painter = t.widget<CustomPaint>(find.byKey(planPictureKey)).painter! as PlanPainter;
      expect((painter.showGrid, painter.frame.marks.isEmpty), (false, true));
      expect(_labels(painter.frame), containsAll(['Kitchen', '12.00 m²', '4.00 m', '3.00 m']));
    });

    testWidgets('has the legend under the drawing, not on it', (t) async {
      for (final size in const [newPlanBoxSize, Size(300, 900), Size(1400, 200)]) {
        await pumpPicture(t, _room(symbols: _symbols), size: size);
        final drawing = t.getRect(find.byKey(planPictureKey)), legend = t.getRect(find.byKey(planLegendKey));
        final box = t.getRect(find.byType(PlanPicture));
        expect(legend.height, greaterThan(0));
        expect(drawing.bottom, moreOrLessEquals(legend.top));
        expect(drawing.expandToInclude(legend), rectMoreOrLessEquals(box));
        expect(_frame(t).viewport.size, drawing.size);
      }
    });

    testWidgets('shows the whole plan with its pins, whatever the shape of either', (t) async {
      final plans = [
        _room(pins: [pin('p', 0, 3), pin('q', 4, 3)]),
        planOf(walls: [wall('w', 0, 0, 90, 0)], pins: [pin('p', 0, 0), pin('q', 90, 0)]),
        planOf(walls: [wall('w', 0, 0, 0, 90)], pins: [pin('p', 0, 0), pin('q', 0, 90)]),
        planOf(pins: [pin('p', 7, 7)]),
        // Low, so a pin is at its largest and has the least space.
        planOf(walls: rectangle(0, 0, 6, 1), pins: [pin('p', 0, 1), pin('q', 6, 1)]),
      ];
      for (final size in const [newPlanBoxSize, Size(300, 900), Size(1400, 200), Size(200, 160)]) {
        for (final (i, data) in plans.indexed) {
          await pumpPicture(t, data, size: size);
          final frame = _frame(t);
          expect(frame.shapes, hasLength(frame.scene.shapes.length));
          for (final shape in frame.shapes) {
            final drawn = frame.drawnRect(shape), view = Offset.zero & frame.viewport.size;
            expect(view.expandToInclude(drawn), view, reason: 'plan $i in $size: ${shape.runtimeType} at $drawn');
          }
        }
      }
    });

    testWidgets('shows a symbol at the edge of the plan\'s bounds', (t) async {
      for (final (x, y) in [(PlanLimits.coordinate, 0), (0, -PlanLimits.coordinate)]) {
        final data = planOf(symbols: [symbol('s', 'chair', 'furniture', x, y)]);
        await pumpPicture(t, data);
        final frame = _frame(t), view = Offset.zero & frame.viewport.size;
        final drawn = frame.drawnRect(frame.shapes.single);
        expect(view.expandToInclude(drawn), view, reason: '$drawn');
        expect(drawn.shortestSide, greaterThan(10));
      }
    });

    testWidgets('has a pin as its mark, and asks nobody for the page', (t) async {
      final pages = PlanPages();
      await pumpPicture(t, _room(pins: [pin('p', 1, 1)]));
      await t.pump();
      expect(_frame(t).shapes.whereType<PinShape>(), hasLength(1));
      expect(pages.reads, 0);
      expect([..._labels(_frame(t)), ..._texts(t)].join(' '), isNot(contains('Kitchen quotes')));
    });

    testWidgets('leaves a hidden layer out', (t) async {
      await pumpPicture(t, _room(more: _hide(['electrical', 'plumbing']), symbols: _symbols));
      expect([for (final shape in _frame(t).shapes.whereType<SymbolShape>()) shape.id], ['chair']);
      expect(_texts(t), ['1 m', 'Centerline areas', 'Structure', 'Furniture']);
    });

    testWidgets('of a plan that shows nothing has no words on it for the screen', (t) async {
      for (final data in [PlanData.empty(), _room(more: _hide(PlanLayer.values.asNameMap().keys.toList()))]) {
        await pumpPicture(t, data);
        expect(_frame(t).shapes, isEmpty);
        expect(find.byType(Text), findsNothing);
        expect(t.takeException(), isNull);
      }
      expect(_texts(t), ['1 m']);
    });

    testWidgets('has nothing that is there for the one who edits', (t) async {
      final data = planOf(
        more: _scaled,
        walls: [
          ...rectangle(0, 0, 4, 3),
          wall('over', 1, 0, 6, 0),
          // Its id is taken.
          wall('s', 0, 5, 4, 5),
          {
            'id': 'half',
            'a': [0, 40],
            'b': ['x', 3],
          },
        ],
        openings: [door('out', 'n', 3.5, 1)],
        rooms: [
          room('r', 'Attic', ['gone'], 2, 30),
          room('one', 'Study', ['e', 'n', 'w', 'over'], 1, 1),
        ],
        symbols: [
          {...symbol('odd', 'fountain', 'plumbing', 30, 1)},
        ],
      );
      await pumpPicture(t, data);
      final frame = _frame(t);
      expect(frame.shapes.any((shape) => shape.needsRepair), isFalse);
      expect(frame.signs, isEmpty);
      expect(frame.shapes.whereType<RoomShape>(), isEmpty);
      // The walls that can be drawn are, and what can't takes no space.
      expect(frame.shapes.whereType<WallShape>(), hasLength(5));
      expect(frame.shapes.whereType<UnusableShape>(), hasLength(1));
      expect(frame.shapes.whereType<OpeningShape>(), hasLength(1));
      expect(frame.scene.content, const Rect.fromLTRB(-0.5, 0, 6, 5));
      final painted = PaintedCanvas();
      PlanPainter(frame, showGrid: false).paint(painted, frame.viewport.size);
      expect(painted.lines.where((line) => (line.width - frame.wallWidth).abs() < 0.01), hasLength(6));
      expect(_labels(frame).join(' '), isNot(contains('Attic')));
      expect(_texts(t), ['2 m', 'Structure']);
    });

    testWidgets('has both names of a room with two, without a remark', (t) async {
      await pumpPicture(
        t,
        planOf(
          walls: rectangle(0, 0, 4, 3),
          rooms: [
            room('a', 'Study', ['s', 'e', 'n', 'w'], 2, 1),
            room('b', 'Office', ['s', 'e', 'n', 'w'], 2, 2),
          ],
        ),
      );
      expect(_labels(_frame(t)), containsAll(['Study', 'Office']));
      expect(_labels(_frame(t)), isNot(contains('two names for one room')));
      expect(_frame(t).labels.any((label) => label.signWidth > 0), isFalse);
    });

    testWidgets('has all of a door on a slanted wall', (t) async {
      for (final hinge in ['a', 'b']) {
        for (final swing in ['left', 'right']) {
          await pumpPicture(
            t,
            planOf(
              walls: [wall('w', 0, 0, 1, 1)],
              openings: [door('d', 'w', 0.1, 1.2, hinge: hinge, swing: swing)],
            ),
            size: const Size(800, 600),
          );
          final frame = _frame(t), painted = PaintedCanvas();
          PlanPainter(frame, showGrid: false).paint(painted, frame.viewport.size);
          for (final line in painted.lines) {
            for (final end in [line.a, line.b]) {
              expect((Offset.zero & frame.viewport.size).contains(end), isTrue, reason: '$hinge $swing $end');
            }
          }
        }
      }
    });

    testWidgets('of a large box has texts of the size they have on the screen', (t) async {
      for (final size in const [Size(5000, 4000), Size(5800, 400)]) {
        await pumpPicture(t, _room(), size: size);
        // Pixels of the file for each of the drawing's.
        final pixels = exportRasterSize(size, 2).scale * size.width / _frame(t).viewport.size.width;
        expect(pixels, moreOrLessEquals(1, epsilon: 1e-6), reason: '$size');
        expect(t.getRect(find.byKey(planLegendKey)).right, moreOrLessEquals(t.getRect(find.byType(PlanPicture)).right));
      }
    });

    testWidgets('doesn\'t depend on the text size of the device', (t) async {
      await pumpPicture(t, _room());
      final height = _legend(t).legend.height, labels = _labels(_frame(t));
      await pumpPicture(t, _room(), textScale: 3);
      expect(_legend(t).legend.height, height);
      expect(_labels(_frame(t)), labels);
    });

    testWidgets('of a box of any size throws nothing', (t) async {
      for (final size in const [Size.zero, Size(0, 200), Size(200, 0), Size(1, 1), Size(60, 24), Size(5000, 40)]) {
        await pumpPicture(t, _room(symbols: _symbols), size: size);
        expect(t.takeException(), isNull, reason: '$size');
      }
    });

    testWidgets('of a plan over the caps is drawn with bounded labels', (t) async {
      final many = planOf(
        symbols: [
          for (var i = 0; i < 20000; i++) {...symbol('s$i', 'bed', 'furniture', i % 200, i ~/ 200), 'label': 'Bed $i'},
        ],
      );
      final laidOut = PlanTexts.layouts;
      await pumpPicture(t, many, size: const Size(900, 700));
      expect(PlanPainter.painted, 20000);
      expect(_frame(t).labels.length + _frame(t).hiddenLabels, 20000);
      expect(PlanTexts.layouts - laidOut, lessThanOrEqualTo(PlanFrame.mostLabels));
    });
  });

  group('the legend', () {
    testWidgets('has the scale, or that there is none', (t) async {
      for (final (more, text) in [
        (_scaled, '1 m'),
        (const {'units': 'imperial', 'scaled': true}, '2 ft'),
        // The labels' decimals are not for the bar.
        (
          const {
            'units': 'imperial',
            'scaled': true,
            'display': {'feetInches': true, 'decimals': 0},
          },
          '2 ft',
        ),
        (const <String, Object?>{}, 'Unscaled'),
        (const {'units': 'imperial'}, 'Unscaled'),
      ]) {
        await pumpPicture(t, planOf(more: more, walls: rectangle(0, 0, 4, 3)));
        expect(_texts(t), [text, 'Structure'], reason: '$more');
      }
    });

    testWidgets('has a bar as long as the drawing has it', (t) async {
      await pumpPicture(t, _room());
      final painter = _legend(t), frame = _frame(t);
      final wall = frame.screenRect(const Rect.fromLTRB(0, 0, 4, 0)).width;
      final bar = painter.legend.barAt(painter.view.scale)!;
      expect(bar.meters * painter.view.scale, moreOrLessEquals(wall * bar.meters / 4));
      // As it is painted.
      final lines = PaintedCanvas();
      painter.paint(lines, t.getSize(find.byKey(planLegendKey)));
      expect(lines.longest, moreOrLessEquals(wall / 4, epsilon: 0.01));
    });

    test('has a bar of 1, 2 or 5 of a power of ten', () {
      for (final (most, units, text) in [
        (0.25, PlanUnits.metric, '0.2 m'),
        (0.09, PlanUnits.metric, '0.05 m'),
        (1.0, PlanUnits.metric, '1 m'),
        (4.99, PlanUnits.metric, '2 m'),
        (5.0, PlanUnits.metric, '5 m'),
        (1000.0, PlanUnits.metric, '1,000 m'),
        (60000.0, PlanUnits.metric, '50,000 m'),
        (0.25, PlanUnits.imperial, '0.5 ft'),
        (3.1, PlanUnits.imperial, '10 ft'),
        (60000.0, PlanUnits.imperial, '100,000 ft'),
      ]) {
        final bar = scaleBar(most, units);
        expect(bar.text, text, reason: '$most $units');
        expect(bar.meters, inExclusiveRange(most * 0.39, most * 1.0000001));
      }
    });

    testWidgets('names the layers with something on them', (t) async {
      for (final (data, names) in [
        (_room(symbols: _symbols), ['Centerline areas', 'Structure', 'Electrical', 'Plumbing', 'Furniture']),
        (_room(symbols: _symbols.sublist(1, 2)), ['Centerline areas', 'Structure', 'Plumbing']),
        (planOf(more: _scaled, symbols: _symbols.sublist(2)), ['Furniture']),
        // On its layer, but not in the picture.
        (
          planOf(
            more: _scaled,
            symbols: _symbols.sublist(2),
            rooms: [
              room('r', 'Attic', ['gone']),
            ],
          ),
          ['Furniture'],
        ),
        (PlanData.empty(), <String>[]),
      ]) {
        await pumpPicture(t, data);
        expect(_texts(t).skip(1), names);
      }
    });

    testWidgets('has the line of a layer only where something is drawn with it', (t) async {
      Map<String, Object?> wide(String id, String kind, String layer, double x, double size) => {
        ...symbol(id, kind, layer, x, 10),
        'size': [size, size],
      };
      // The scale has three lines, and the structure one.
      for (final (symbols, names, hasMore) in [
        ([wide('a', 'chair', 'furniture', 5, 0.5)], ['Furniture'], false),
        ([wide('a', 'chair', 'furniture', 5, 0.5), wide('b', 'chair', 'furniture', 20, 8)], ['Furniture'], true),
        ([wide('a', 'sink', 'plumbing', 5, 0.01)], ['Plumbing'], false),
        // Large enough for its details, not for the pattern.
        ([wide('a', 'light', 'electrical', 5, 1.2)], ['Electrical'], false),
        ([wide('a', 'light', 'electrical', 5, 8)], ['Electrical'], true),
      ]) {
        await pumpPicture(t, planOf(more: _scaled, walls: rectangle(0, 0, 40, 30), symbols: symbols));
        final painter = _legend(t), painted = PaintedCanvas(), size = t.getSize(find.byKey(planLegendKey));
        painter.paint(painted, size);
        expect(_texts(t).skip(1), ['Structure', ...names]);
        expect(painted.lines.length, hasMore ? greaterThan(4) : 4, reason: '$symbols');
        expect(painted.lines.where((line) => line.width == 4), hasLength(1));
        // Without a line before it, the name is where the line would be.
        final gap = painted.texts[2].left - painted.texts[1].right;
        expect(gap, moreOrLessEquals(hasMore ? 46 : 16, epsilon: 0.5));
        expect(size.height + _frame(t).viewport.size.height, moreOrLessEquals(newPlanBoxSize.height));
      }
    });

    testWidgets('has the line of the structure only with a wall', (t) async {
      for (final (data, count) in [
        (planOf(more: _scaled, pins: [pin('p', 1, 1)]), 0),
        (planOf(more: _scaled, walls: [wall('w', 0, 0, 4, 0)]), 1),
      ]) {
        await pumpPicture(t, data);
        final painter = _legend(t), painted = PaintedCanvas();
        painter.paint(painted, t.getSize(find.byKey(planLegendKey)));
        expect(_texts(t).skip(1), ['Structure']);
        expect(painted.lines.where((line) => line.width == 4), hasLength(count));
      }
    });

    testWidgets('names the kind of area only where one shows', (t) async {
      await pumpPicture(t, planOf(walls: rectangle(0, 0, 4, 3)));
      expect(_texts(t), isNot(contains('Centerline areas')));
      await pumpPicture(t, _room());
      expect(_texts(t), contains('Centerline areas'));
      await pumpPicture(t, _room(more: _hide(['structure']), symbols: _symbols));
      expect(_texts(t), ['0.5 m', 'Electrical', 'Plumbing', 'Furniture']);
    });

    testWidgets('leaves half of a small box to the plan, the layers out first', (t) async {
      final seen = <PlanLegendContent>[];
      for (var height = 500.0; height >= 24; height -= 2) {
        await pumpPicture(t, _room(symbols: _symbols), size: Size(480, height));
        final legend = _legend(t).legend;
        expect(legend.height, lessThanOrEqualTo(height / 2));
        if (seen.lastOrNull != legend.content) seen.add(legend.content);
      }
      expect(seen, PlanLegendContent.values);
      expect(_texts(t), isEmpty);
    });

    testWidgets('keeps every entry within its width and rows', (t) async {
      for (var width = 1200.0; width >= 270; width -= 20) {
        await pumpPicture(t, _room(symbols: _symbols), size: Size(width, 900));
        final painter = _legend(t), texts = PaintedCanvas();
        painter.paint(texts, Size(width, painter.legend.height));
        expect(texts.texts, hasLength(6), reason: '$width');
        for (final (i, rect) in texts.texts.indexed) {
          expect(
            (Offset.zero & Size(width, painter.legend.height)).expandToInclude(rect),
            Offset.zero & Size(width, painter.legend.height),
          );
          expect(texts.texts.skip(i + 1).any(rect.overlaps), isFalse, reason: '$width');
        }
      }
    });
  });

  group('the file', () {
    test('is a PNG, from which the host makes JPEG and PDF', () async {
      final module = PlanModule(), host = _Host();
      expect(module.hostExportFormats(_room()), [ExportFormat.png]);
      final file = (await host.export(_room()))!;
      expect(file.bytes, [1, 2, 3]);
      expect((file.notice, file.name), (null, ''));
      expect(await host.export(_room(), ExportFormat.text), isNull);
      expect(host.renders, 1);
    });

    test('is none when the host has no picture', () async {
      expect(await _Host(png: null).export(_room(more: _hide(['electrical']), symbols: _symbols)), isNull);
    });

    test('has a notice of the hidden layers that hold something', () async {
      expect(await _notice(_room(more: _hide(['electrical']))), isNull);
      expect(
        await _notice(_room(more: _hide(['electrical']), symbols: _symbols)),
        'Hidden layer left out: electrical.',
      );
      expect(
        await _notice(_room(more: _hide(['furniture', 'electrical', 'plumbing']), symbols: _symbols)),
        'Hidden layers left out: electrical, plumbing, furniture.',
      );
      // One this version can't use is on its layer too.
      final odd = {...symbol('odd', 'fountain', 'plumbing', 1, 1)};
      expect(
        await _notice(_room(more: _hide(['plumbing']), symbols: [odd])),
        'Hidden layer left out: plumbing; 1 item needs repair.',
      );
    });

    test('has a notice of what needs repair', () async {
      final data = planOf(walls: [wall('a', 0, 0, 4, 0), wall('b', 1, 0, 5, 0)]);
      expect(await _notice(data), '2 items need repair; 2 labels left out: the box is too small.');
      expect(await _notice(planOf(openings: [door('d', 'gone', 0, 1)])), '1 item needs repair.');
    });

    test('says of an image that can\'t be read that it isn\'t there', () async {
      expect(await _notice(_room(more: {..._scaled, 'image': {'width': 5}})), 'The tracing image isn\'t there.');
      final data = planOf(
        more: {..._scaled, 'image': {'file': 'x'}},
        openings: [door('d', 'gone', 0, 1)],
      );
      expect(await _notice(data), 'The tracing image isn\'t there; 1 item needs repair.');
    });

    test('of a plan that is too large to check says so', () async {
      final many = planOf(walls: [for (var i = 0; i < 1001; i++) wall('w$i', 0, i, 4, i)]);
      expect(
        await _notice(many),
        'The plan is too large to check for repairs; 1,001 labels left out: the box is too small.',
      );
    });

    test('has a notice of the names without a room', () async {
      PlanData lost(int count, [Map<String, Object?> more = _scaled]) => planOf(
        more: more,
        walls: [wall('w', 0, 0, 4, 0)],
        rooms: [
          for (var i = 0; i < count; i++) room('r$i', 'Attic', ['gone$i']),
        ],
      );
      expect(await _notice(lost(1)), '1 room name left out: not in a closed room.');
      expect(await _notice(lost(2)), '2 room names left out: not in a closed room.');
      expect(await _notice(lost(2, _hide(['structure']))), 'Hidden layer left out: structure.');
    });

    testWidgets('has a notice of the labels without room, as the picture has it', (t) async {
      final many = planOf(
        more: _scaled,
        walls: [for (var i = 0; i < 40; i++) ...rectangle(i % 8 * 4, i ~/ 8 * 4, 3, 3, prefix: 'r$i')],
        rooms: [
          for (var i = 0; i < 40; i++) room('n$i', 'Room $i', ['r${i}s', 'r${i}e', 'r${i}n', 'r${i}w']),
        ],
      );
      final said = <String?>{};
      for (final size in const [Size(300, 400), newPlanBoxSize, Size(960, 700), Size(4000, 3000)]) {
        await pumpPicture(t, many, size: size);
        final hidden = _frame(t).hiddenLabels, notice = await _notice(many, size: size);
        expect(notice, hidden == 0 ? isNull : '$hidden labels left out: the box is too small.', reason: '$size');
        said.add(notice);
      }
      expect(said, containsAll(['200 labels left out: the box is too small.', null]));
      expect(said.length, greaterThan(2));
      expect(
        await _notice(planOf(walls: [wall('long', 0, 0, 100, 0), wall('short', 0, 5, 0.5, 5)])),
        '1 label left out: the box is too small.',
      );
    });

    testWidgets('counts an area that has no room below its name', (t) async {
      final low = planOf(
        more: _scaled,
        walls: rectangle(0, 0, 10, 1),
        rooms: [
          room('r', 'Hall', ['s', 'e', 'n', 'w'], 5, 0.5),
        ],
      );
      final seen = <int>{};
      for (var width = 100.0; width < 900; width += 20) {
        final size = Size(width, 400);
        await pumpPicture(t, low, size: size);
        final labels = _frame(t).labels, room = labels.where((label) => label.shape is RoomShape).firstOrNull;
        if (room == null) continue;
        // Of its four lengths, and the area.
        final left = 5 - labels.length + (room.lines.length == 2 ? 0 : 1);
        expect(
          await _notice(low, size: size),
          left == 0 ? isNull : '$left ${left == 1 ? 'label' : 'labels'} left out: the box is too small.',
          reason: '$width',
        );
        seen.add(room.lines.length);
      }
      expect(seen, {1, 2});
    });

    test('of a small box says what of the legend has no room', () async {
      final one = planOf(more: _scaled, symbols: _symbols);
      const full = 'left out: the box is too small.';
      expect(await _notice(one, size: const Size(480, 70)), 'Layer names $full');
      expect(await _notice(one, size: const Size(60, 24)), 'Scale, layer names $full');
      expect(await _notice(PlanData.empty(), size: const Size(60, 24)), 'Scale $full');
      expect(
        await _notice(
          planOf(more: _scaled, walls: rectangle(0, 0, 4, 3)),
          size: const Size(60, 24),
        ),
        'Scale, layer names, 4 labels $full',
      );
    });
    test('of a plan with nothing drawn, or only hidden layers', () async {
      expect(await _notice(PlanData.empty()), isNull);
      expect(await _notice(_room(more: _hide(['structure']))), 'Hidden layer left out: structure.');
    });

    test('of a plan that can\'t be saved is made as any other', () async {
      final data = codec.decode({
        'v': 1,
        'units': 'metric',
        'walls': [
          {...wall('w', 0, 0, 4, 0), 'x': double.infinity},
        ],
      }, 1);
      expect(data.isWritable, isFalse);
      final file = (await _Host().export(data))!;
      expect(file.bytes, [1, 2, 3]);
      expect(file.notice, isNull);
    });

    test('has nothing in its notice that the user or a page gave', () async {
      final data = _room(
        more: _hide(['structure', 'furniture']),
        symbols: [
          {...symbol('chair', 'chair', 'furniture', 3, 1), 'label': 'Heirloom'},
        ],
        pins: [
          pin('thepin', 1, 1),
          {...pin('other', 1, 1), 'at': 'x'},
        ],
      );
      PlanPages();
      expect(await _notice(data), 'Hidden layers left out: structure, furniture; 1 item needs repair.');
    });
  });

  testWidgets('with a draft open is of the committed plan, and changes nothing', (t) async {
    final w = PlanWorld(t, _room(symbols: _symbols));
    await w.pump();
    await w.enter();
    w.plan.view.zoomBy(3);
    w.plan
      ..select(['s'])
      ..setTool(PlanTool.wall);
    final press = await t.startGesture(w.place(const PlanPoint(1, 1)), kind: PointerDeviceKind.mouse);
    await press.moveTo(w.place(const PlanPoint(2, 2)));
    await w.settle();
    expect(w.plan.input.isBusy, isTrue);

    final record = w.record!, page = w.c.page;
    final frame = w.state.frame, preview = w.plan.input.preview, canUndo = w.c.canUndo;
    final box = BoxBinding(
      boxId: w.id,
      data: w.module.codec.decode(record.data!.decode(), 1),
      bounds: Offset.zero & newPlanBoxSize,
      readOnly: true,
      autoHeight: false,
      autofocus: false,
      commit: (_) => fail('committed'),
      requestBounds: (_) => fail('asked for bounds'),
      offscreen: true,
    );
    final entry = OverlayEntry(builder: (context) => Center(child: w.module.hostBuild(context, box)));
    t.state<NavigatorState>(find.byType(Navigator).first).overlay!.insert(entry);
    await w.settle();
    final drawn = _frame(t);
    expect(drawn.shapes.whereType<WallShape>(), hasLength(4));
    expect(drawn.marks.isEmpty, isTrue);
    expect(drawn.viewport.center, const PlanPoint(2, 1.5));
    expect(drawn.viewport.scale, isNot(w.viewport.scale));
    expect(find.descendant(of: find.byType(PlanPicture), matching: find.byType(CustomPaint)), findsNWidgets(2));
    entry.remove();
    await w.settle();
    entry.dispose();

    expect(w.c.page, same(page));
    expect(w.state.frame, same(frame));
    expect((w.c.canUndo, w.c.focusViewId), (canUndo, w.id));
    expect(w.plan.input.isBusy, isTrue);
    expect(w.plan.input.preview.runtimeType, preview.runtimeType);
    expect(w.module.active.plan, same(w.plan));
    await press.cancel();
  });
}
