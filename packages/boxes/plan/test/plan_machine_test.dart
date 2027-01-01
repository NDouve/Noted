// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/model/plan_limits.dart' show refusalMessage;
import 'package:noted_box_plan/src/ui/plan_hits.dart';
import 'package:noted_box_plan/src/ui/plan_index.dart';
import 'package:noted_box_plan/src/ui/plan_frame.dart' show PlanTexts;
import 'package:noted_box_plan/src/ui/plan_overlay.dart';
import 'package:noted_box_plan/src/ui/plan_scene.dart';
import 'package:noted_box_plan/src/ui/plan_summary.dart' show layerOf;
import 'package:noted_core/noted_core.dart' show BoxRecord, BoxSeal;

import 'plan_rig.dart';
import 'plan_test_support.dart';

const _touch = PointerDeviceKind.touch;
const _pen = PointerDeviceKind.stylus;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Wall', () {
    test('clicks chain, each wall is one step, and the first corner ends it', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      rig.click(1, 1);
      expect(rig.canvas.canUndo, isFalse);
      rig
        ..click(3, 1)
        ..click(3, 3);
      expect(rig.input.isAnchored, isTrue);
      rig.click(1, 1);
      expect(rig.input.isAnchored, isFalse, reason: 'the room is closed');
      expect(rig.saved.walls, hasLength(3));
      expect(rig.saved, rig.data);
      expect(hasWall(rig.saved, 3, 3, 1, 1), isTrue);
      expect(rig.undoAll(), 3);
    });

    test('a drag from nothing is one wall, committed on release', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      final mouse = rig.pointer();
      rig
        ..down(mouse, 1, 1)
        ..move(mouse, 2, 1)
        ..move(mouse, 3, 1);
      expect(rig.data.walls, isEmpty);
      expect(lineOf(rig).to!.point, const PlanPoint(3, 1));
      rig.up(mouse);
      expect(hasWall(rig.saved, 1, 1, 3, 1), isTrue);
    });

    test('a drag back to its start is nothing, and a click on the anchor ends a chain', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      final mouse = rig.pointer();
      rig
        ..down(mouse, 1, 1)
        ..move(mouse, 2, 1)
        ..move(mouse, 1, 1)
        ..up(mouse);
      expect(rig.input.isAnchored, isFalse);
      rig
        ..click(1, 1)
        ..click(1, 1);
      expect(rig.input.isAnchored, isTrue, reason: 'nothing is drawn yet');
      rig
        ..click(3, 1)
        ..click(3, 1);
      expect(rig.input.isAnchored, isFalse);
      expect(rig.saved.walls, hasLength(1));
    });

    test('snaps to a corner within 8 pixels of a mouse and 14 of a finger, and holds it 3 more', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.wall);
      rig.hover(4.92, 4);
      expect((rig.input.preview! as SpotPreview).at.point, const PlanPoint(5, 4));
      rig.hover(4.9, 4);
      expect((rig.input.preview! as SpotPreview).at.kind, PlanSnapKind.endpoint, reason: 'held');
      rig.hover(4.88, 4);
      expect((rig.input.preview! as SpotPreview).at.kind, PlanSnapKind.wall);
      rig.hover(4.9, 4);
      expect((rig.input.preview! as SpotPreview).at.kind, PlanSnapKind.wall, reason: 'never held');

      final finger = rig.pointer(_touch);
      rig.down(finger, 4.87, 4.03);
      expect((rig.input.preview! as SpotPreview).at.point, const PlanPoint(5, 4));
    });

    test('snapping off takes the point as it is', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.wall);
      rig.plan.snapping = false;
      rig.hover(4.96, 4.02);
      expect((rig.input.preview! as SpotPreview).at.kind, PlanSnapKind.none);
      rig.plan.snapping = true;
      expect((rig.input.preview! as SpotPreview).at.kind, PlanSnapKind.endpoint, reason: 'at once');
    });

    test('a typed length and angle set the end', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      rig
        ..click(1, 1)
        ..hover(3, 1);
      for (final character in ['2', '.', '5']) {
        expect(rig.key(LogicalKeyboardKey.digit2, character: character), KeyEventResult.handled);
      }
      expect(lineOf(rig).to!.point, const PlanPoint(3.5, 1));
      rig.key(LogicalKeyboardKey.tab);
      rig.type('90');
      expect(rig.input.typed!.angle, '90');
      rig.key(LogicalKeyboardKey.enter);
      expect(hasWall(rig.saved, 1, 1, 1, 3.5), isTrue);
      expect(rig.input.typed, isNull);
      expect(rig.input.isAnchored, isTrue);
    });

    test('letters of a unit are typed, and pick no tool', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      rig
        ..click(1, 1)
        ..hover(3, 1);
      rig
        ..key(LogicalKeyboardKey.digit9, character: '9')
        ..key(LogicalKeyboardKey.digit0, character: '0')
        ..key(LogicalKeyboardKey.keyC, character: 'c')
        ..key(LogicalKeyboardKey.keyM, character: 'm');
      expect(rig.plan.tool, PlanTool.wall);
      rig.key(LogicalKeyboardKey.enter);
      expect(hasWall(rig.saved, 1, 1, 1.9, 1), isTrue);
    });

    test('Backspace takes typed characters, then the number is gone', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.wall);
      rig
        ..click(6, 1)
        ..type('12')
        ..key(LogicalKeyboardKey.backspace);
      expect(rig.input.typed!.length, '1');
      rig.key(LogicalKeyboardKey.backspace);
      expect(rig.input.typed, isNull);
      expect(rig.input.isAnchored, isTrue);
    });

    test('a refusal is told once, writes nothing, and the anchor stays', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.wall);
      rig
        ..click(1, 1)
        ..said.clear()
        ..click(5, 1);
      expect(rig.plan.notice!.text, 'Two walls would lie on each other.');
      expect(rig.plan.notice!.isProblem, isTrue);
      expect(rig.said.where((words) => words.startsWith('Two walls')), hasLength(1));
      expect(lineOf(rig).isRefused, isTrue);
      expect(rig.canvas.canUndo, isFalse);
      rig.click(5, 3);
      expect(rig.plan.notice, isNull);
      expect(hasWall(rig.saved, 1, 1, 5, 3), isTrue);
    });

    test('a bad number is refused and stays to be corrected', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      rig
        ..click(1, 1)
        ..hover(3, 1)
        ..type('2,5')
        ..key(LogicalKeyboardKey.enter);
      expect(rig.plan.notice!.text, 'Use a point for decimals, such as 9.5.');
      expect(rig.input.typed!.length, '2,5');
      rig
        ..key(LogicalKeyboardKey.backspace)
        ..key(LogicalKeyboardKey.backspace)
        ..type('..')
        ..key(LogicalKeyboardKey.enter);
      expect(rig.plan.notice!.text, startsWith('Type a length'));
      expect(rig.data.walls, isEmpty);
    });

    test('Escape ends the number, then the chain, then the tool, then is the canvas\'s', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      rig
        ..click(1, 1)
        ..click(3, 1)
        ..type('2');
      expect(rig.key(LogicalKeyboardKey.escape), KeyEventResult.handled);
      expect((rig.input.typed, rig.input.isAnchored), (null, true));
      rig.key(LogicalKeyboardKey.escape);
      expect((rig.input.isAnchored, rig.plan.tool), (false, PlanTool.wall));
      rig.key(LogicalKeyboardKey.escape);
      expect(rig.plan.tool, PlanTool.select);
      expect(rig.key(LogicalKeyboardKey.escape), KeyEventResult.ignored);
      expect(rig.saved.walls, hasLength(1), reason: 'what was drawn stays');
    });

    test('with the keyboard alone', () {
      final rig = PlanRig(PlanData.empty())..key(LogicalKeyboardKey.keyW, character: 'w');
      expect(rig.plan.tool, PlanTool.wall);
      rig.key(LogicalKeyboardKey.enter);
      expect((rig.input.preview! as SpotPreview).at.point, const PlanPoint(4, 3), reason: 'the middle');
      rig.key(LogicalKeyboardKey.enter);
      for (var i = 0; i < 12; i++) {
        rig.key(LogicalKeyboardKey.arrowRight, repeat: i > 0);
      }
      rig
        ..keyUp(LogicalKeyboardKey.arrowRight)
        ..key(LogicalKeyboardKey.enter);
      expect(hasWall(rig.saved, 4, 3, 5.2, 3), isTrue);
    });

    test('the keyboard takes the nearest end within reach, as the pointer does', () {
      // 20 pixels long.
      final short = planOf(walls: [wall('w', 4, 3, 4.02, 3)]);
      PlanRig close(PlanData data) => PlanRig(data)
        ..view.restart((center: const PlanPoint(4, 3), scale: 1000))
        ..view.layout(const Size(800, 600), null);

      final rig = close(short)..plan.setTool(PlanTool.wall);
      rig
        ..key(LogicalKeyboardKey.enter)
        ..key(LogicalKeyboardKey.enter);
      expect(lineOf(rig).from, const PlanPoint(4, 3), reason: 'the end it is on');
      for (var i = 0; i < 4; i++) {
        rig.key(LogicalKeyboardKey.arrowUp, repeat: i > 0);
      }
      rig
        ..keyUp(LogicalKeyboardKey.arrowUp)
        ..key(LogicalKeyboardKey.enter);
      expect(hasWall(rig.saved, 4, 3, 4, 3.4), isTrue);

      PlanSnap at(PlanTool tool, List<Object?> walls) {
        final rig = close(planOf(walls: walls))
          ..plan.setTool(tool)
          ..key(LogicalKeyboardKey.enter);
        return switch (rig.input.preview) {
          SpotPreview(:final at) || SymbolPreview(:final at) || PinPreview(:final at) => at,
          final preview => throw StateError('$preview'),
        };
      }

      for (final tool in [PlanTool.wall, PlanTool.measure, PlanTool.symbol, PlanTool.pin]) {
        for (final isTurned in [false, true]) {
          List<Object?> ordered(List<Object?> walls) => isTurned ? walls.reversed.toList() : walls;
          final (reason, on) = ('${tool.name}, $isTurned', const PlanPoint(4, 3));
          final nearest = at(tool, ordered([wall('a', 4.006, 3, 5, 3), wall('b', 3.998, 3, 3, 3)]));
          expect((nearest.point, nearest.wall), (const PlanPoint(3.998, 3), 'b'), reason: reason);
          final same = at(tool, ordered([wall('a', 4, 3, 5, 3), wall('b', 4, 3, 3, 3)]));
          expect((same.point, same.wall), (on, 'a'), reason: reason);
          // 7 pixels to the side and 7 up are 9.9 away.
          final past = at(tool, ordered([wall('a', 4.007, 3.007, 5, 4), wall('b', 4.012, 3, 5, 3)]));
          expect((past.point, past.kind, past.wall), (on, PlanSnapKind.grid, null), reason: reason);
        }
      }
    });

    test('a hidden layer takes no wall, and the notice shows it again', () {
      final rig = PlanRig(PlanData.empty());
      rig.plan
        ..setLayer(PlanLayer.structure, visible: false)
        ..setTool(PlanTool.wall);
      rig.click(1, 1);
      expect(rig.input.isAnchored, isFalse);
      expect(rig.plan.notice!.text, 'The structure layer is hidden.');
      expect(rig.plan.notice!.actionLabel, 'Show');
      rig.plan.notice!.action!();
      expect(rig.saved.layer(PlanLayer.structure).visible, isTrue);
    });
  });

  group('Measure', () {
    test('a line stays to be read, and nothing is written', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.measure);
      rig
        ..click(1, 1)
        ..click(5, 1);
      expect(rig.input.measured, (const PlanPoint(1, 1), const PlanPoint(5, 1)));
      expect(rig.said.last, startsWith('4.00'));
      expect(rig.canvas.canUndo, isFalse);
      rig.key(LogicalKeyboardKey.escape);
      expect(rig.input.measured, isNull);
      expect(rig.plan.tool, PlanTool.measure);
    });

    test('its length sets the scale', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.measure);
      rig.drag((1, 1), (5, 1));
      expect(rig.plan.setScale('8'), isTrue);
      expect(rig.saved.scaled, isTrue);
      expect((rig.saved['s']! as PlanWall).length, 8);
      expect(rig.input.measured, isNull);
    });
  });

  group('Door and Window', () {
    test('a click on a wall places one around the pointer', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.window);
      rig.hover(2.5, 4.03);
      final preview = rig.input.preview! as OpeningPreview;
      expect((preview.wall.id, preview.refusal), ('n', null));
      rig.click(2.5, 4.03);
      final added = rig.saved.openings.last;
      expect((added.wall, added.kind, added.width), ('n', OpeningKind.window, 1.2));
      expect(added.offset, closeTo(1.9, 1e-9));
      expect(rig.plan.selection.selected, {added.id});
    });

    test('the middle of a wall takes it', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.door);
      rig.click(3.05, 4);
      expect(rig.saved.openings.last.offset, closeTo(1.55, 1e-9));
    });

    test('off a wall, past its end and over another one are refused', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.door);
      rig.click(3, 2);
      expect(rig.plan.notice!.text, 'A door goes on a wall.');
      rig.hover(1.2, 4);
      expect((rig.input.preview! as OpeningPreview).refusal, PlanRefusalReason.openingOutsideWall);
      rig.hover(2, 1);
      expect((rig.input.preview! as OpeningPreview).refusal, PlanRefusalReason.openingsOverlap);
      rig.click(2, 1);
      expect(rig.plan.notice!.text, 'Two doors or windows would overlap.');
      expect(rig.canvas.canUndo, isFalse);
    });

    test('a finger puts it there, and a second tap places it', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.door);
      rig.tap(2.5, 4.1);
      expect((rig.input.preview! as OpeningPreview).isPending, isTrue);
      expect(rig.saved.openings, hasLength(1));
      rig.tap(4, 4.1);
      expect((rig.input.preview! as OpeningPreview).offset, closeTo(0.55, 1e-9), reason: 'tapped elsewhere');
      expect(rig.saved.openings, hasLength(1));
      rig.tap(4.1, 4);
      expect(rig.saved.openings, hasLength(2));
      expect(rig.saved.openings.last.offset, closeTo(0.55, 1e-9), reason: 'where it was shown');
    });
  });

  group('Room', () {
    test('a click in a closed room opens the field for its name', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.room);
      rig.hover(3, 3);
      expect(rig.input.preview, isA<FacePreview>());
      rig.click(3, 3);
      rig.plan.text!.controller.text = 'Kitchen';
      expect(rig.plan.commitText(), isTrue);
      expect(rig.saved.rooms.single.name, 'Kitchen');
      rig.click(3, 3);
      expect(rig.plan.text!.controller.text, 'Kitchen', reason: 'its name can be changed');
      rig.plan.text!.controller.text = 'Study';
      rig.click(3, 3);
      expect(rig.saved.rooms.single.name, 'Study', reason: 'a press beside the field writes it');
      expect(rig.undoAll(), 2);
    });

    test('outside every room is refused', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.room);
      rig.click(7, 5);
      expect(rig.plan.notice!.text, 'The walls there don\'t close a room.');
      expect(rig.plan.text, isNull);
    });

    test('the inner of two rooms is picked', () {
      final data = planOf(
        walls: [
          ...rectangle(1, 1, 6, 4),
          ...rectangle(2, 2, 2, 2, prefix: 'i'),
        ],
      );
      final rig = PlanRig(data);
      expect(rig.plan.scene.faceAt(const PlanPoint(3, 3))!.area, closeTo(4, 1e-9));
      expect(rig.plan.scene.faceAt(const PlanPoint(6, 4))!.ambiguous, isTrue);
      expect(rig.plan.scene.faceAt(const PlanPoint(0, 0)), isNull);
    });

    for (final byTab in [false, true]) {
      test('Enter takes the room that is picked ${byTab ? 'with Tab' : 'under the pointer'}, not one inside it', () {
        final rig = PlanRig(
          planOf(
            walls: [
              ...rectangle(1, 0, 6, 6),
              ...rectangle(3, 2, 2, 2, prefix: 'i'),
            ],
          ),
        )..plan.setTool(PlanTool.room);
        bool isOuter() => (rig.input.preview! as FacePreview).face.ambiguous;
        if (byTab) {
          rig.key(LogicalKeyboardKey.tab);
          if (!isOuter()) rig.key(LogicalKeyboardKey.tab);
        } else {
          rig.hover(2, 1);
        }
        expect(isOuter(), isTrue);
        rig.key(LogicalKeyboardKey.enter);
        expect(rig.plan.text, isNull);
        expect(rig.plan.notice!.text, refusalMessage(PlanRefusalReason.ambiguousFace));
        rig
          ..hover(4, 3)
          ..key(LogicalKeyboardKey.enter);
        expect(rig.plan.text!.target, isA<NewRoomName>(), reason: 'the inner one can be named');
      });
    }

    test('Tab goes through the rooms, and Enter names one', () {
      final rig = PlanRig(planOf(walls: [...rectangle(1, 1, 2, 2), wall('x', 1, 2, 3, 2)]))
        ..plan.setTool(PlanTool.room);
      expect(rig.key(LogicalKeyboardKey.tab), KeyEventResult.handled);
      expect(rig.key(LogicalKeyboardKey.tab), KeyEventResult.handled);
      expect(rig.key(LogicalKeyboardKey.enter), KeyEventResult.handled);
      expect(rig.plan.text, isNotNull);
      rig.plan.dropText();
      rig
        ..key(LogicalKeyboardKey.tab)
        ..key(LogicalKeyboardKey.tab);
      expect(rig.key(LogicalKeyboardKey.tab), KeyEventResult.ignored, reason: 'on to the next control');
    });

    test('a name without its room is put on another', () {
      final rig = PlanRig(
        planOf(
          walls: rectangle(1, 1, 4, 3),
          rooms: [
            room('r', 'Pantry', ['gone'], 6, 5),
          ],
        ),
      )..plan.assignRoom('r');
      rig.click(3, 2);
      expect(rig.data.analysis.faceOfRoom.keys, ['r']);
      expect(rig.saved, rig.data);
    });
  });

  group('Symbol', () {
    test('is placed as it is turned and mirrored, and selected', () {
      final rig = PlanRig(PlanData.empty())..plan.setSymbol(SymbolKind.bed);
      rig.plan
        ..rotate(90)
        ..mirror(PlanFlip.leftToRight);
      rig.click(3, 3);
      final bed = rig.saved.symbols.single;
      expect((bed.kind, bed.at, bed.angle, bed.mirrored), (SymbolKind.bed, const PlanPoint(3, 3), 270.0, true));
      expect(rig.plan.selection.selected, {bed.id});
      expect(rig.undoAll(), 1);
    });
  });

  group('Select', () {
    test('an item under the pointer comes before a near one, then the one on top', () {
      final data = planOf(
        walls: [wall('w', 1, 1, 5, 1)],
        symbols: [
          {
            ...symbol('low', 'table', 'furniture', 3, 1.4),
            'size': [1, 0.7],
          },
          {
            ...symbol('top', 'chair', 'furniture', 3, 1.5),
            'size': [0.4, 0.4],
          },
        ],
      );
      final rig = PlanRig(data);
      String? id(num x, num y, [PlanAim aim = PlanAim.fine]) => rig.plan.hits.at(rig.at(x, y), aim)?.id;
      expect(id(3, 1.5), 'top');
      expect(id(2.6, 1.5), 'low');
      expect(id(2, 1.06), 'w');
      expect(id(2, 1.2), isNull);
      expect(id(2, 1.2, PlanAim.coarse), 'w');
      expect(id(2.45, 1.06), 'w');
    });

    test('hidden and locked items aren\'t hit', () {
      for (final state in [
        {'visible': false},
        {'locked': true},
      ]) {
        final data = planOf(
          symbols: [symbol('chair', 'chair', 'furniture', 2, 2)],
          more: {
            'layers': {'furniture': state},
          },
        );
        final rig = PlanRig(data)
          ..hover(2, 2)
          ..click(2, 2);
        expect(rig.input.hovered, isNull);
        expect(rig.plan.selection.isEmpty, isTrue);
        rig
          ..drag((1, 1), (3, 3))
          ..plan.selectAll()
          ..plan.select(['chair']);
        expect(rig.plan.selection.isEmpty, isTrue, reason: '$state');
      }
    });

    test('a click selects, the multi mode toggles, and a click on nothing clears', () {
      final rig = PlanRig(furnished)..click(2, 2.5);
      expect(rig.plan.selection.selected, {'chair'});
      rig.click(4, 2.5);
      expect(rig.plan.selection.selected, {'lamp'});
      rig.plan.adds = true;
      rig.click(2, 2.5);
      expect(rig.plan.selection.selected, {'chair', 'lamp'});
      rig.click(2, 2.5);
      expect(rig.plan.selection.selected, {'lamp'});
      rig.click(7, 5);
      expect(rig.plan.selection.selected, {'lamp'});
      rig.plan.adds = false;
      rig.click(7, 5);
      expect(rig.plan.selection.isEmpty, isTrue);
      expect(rig.canvas.canUndo, isFalse);
    });

    test('a marquee takes what is whole inside it', () {
      final rig = PlanRig(furnished)..drag((1.5, 3), (3, 2));
      expect(rig.plan.selection.selected, {'chair'});
      rig.drag((3.5, 4.5), (0.5, 0.5));
      expect(rig.plan.selection.selected, {'chair', 'w', 'd'});
    });

    test('a drag moves the item in one step, onto the grid', () {
      final rig = PlanRig(furnished);
      final mouse = rig.pointer();
      rig
        ..down(mouse, 2, 2.5)
        ..move(mouse, 2.4, 2.8)
        ..move(mouse, 2.52, 3.01);
      expect(rig.input.preview, isA<DragPreview>());
      expect((rig.data['chair']! as PlanSymbol).at, const PlanPoint(2, 2.5));
      rig.up(mouse);
      expect((rig.saved['chair']! as PlanSymbol).at, const PlanPoint(2.5, 3));
      expect(rig.undoAll(), 1);
    });

    test('a press that moves 6 pixels is a click, and a finger\'s 10', () {
      for (final (kind, moved) in [(PointerDeviceKind.mouse, 0.06), (_touch, 0.1)]) {
        final rig = PlanRig(furnished);
        final pointer = rig.pointer(kind);
        rig
          ..down(pointer, 2, 2.5)
          ..move(pointer, 2 + moved, 2.5)
          ..up(pointer);
        expect(rig.plan.selection.selected, {'chair'});
        expect(rig.canvas.canUndo, isFalse);
      }
    });

    test('Delete in the middle of a drag ends the drag', () {
      final rig = PlanRig(furnished);
      final mouse = rig.pointer();
      rig
        ..down(mouse, 2, 2.5)
        ..move(mouse, 3, 2.5)
        ..key(LogicalKeyboardKey.delete);
      expect(rig.input.preview, isNull);
      rig
        ..move(mouse, 3, 3)
        ..up(mouse);
      expect(rig.saved['chair'], isNull);
      expect(rig.plan.notice, isNull);
      expect(rig.undoAll(), 1);
    });

    test('a drag back to where it began writes nothing', () {
      final rig = PlanRig(furnished);
      final mouse = rig.pointer();
      rig
        ..down(mouse, 2, 2.5)
        ..move(mouse, 3, 2.5)
        ..move(mouse, 2, 2.5)
        ..up(mouse);
      expect(rig.canvas.canUndo, isFalse);
    });

    test('the end of a wall is dragged by its handle, with the walls joined to it', () {
      final rig = PlanRig(furnished)..click(5, 2);
      expect(rig.plan.selectedWall!.id, 'e');
      expect(rig.input.handles().keys, {PlanHandle.a, PlanHandle.b});
      rig.drag((5, 4), (6, 5));
      expect(hasWall(rig.saved, 5, 1, 6, 5), isTrue);
      expect(hasWall(rig.saved, 6, 5, 1, 4), isTrue);
      expect(rig.undoAll(), 1);
    });

    test('the handle above a selection turns it, in steps of 15 degrees', () {
      final rig = PlanRig(furnished)..click(2, 2.5);
      final turn = rig.input.handles()[PlanHandle.turn]!;
      final from = rig.view.viewport.toPlan(turn);
      expect(from.x, closeTo(2, 1e-9));
      rig.drag((from.x, from.y), (2 - 0.53, 2.51));
      expect((rig.saved['chair']! as PlanSymbol).angle, 90);
      expect(rig.undoAll(), 1);
    });

    test('a locked wall that goes along refuses the drag before it begins', () {
      final data = planOf(walls: [wall('w', 1, 1, 5, 1)], symbols: [symbol('chair', 'chair', 'furniture', 2, 2.5)]);
      final rig = PlanRig(data)..plan.select(['w', 'chair']);
      rig.outside(
        planOf(
          walls: [wall('w', 1, 1, 5, 1)],
          symbols: [symbol('chair', 'chair', 'furniture', 2, 2.5)],
          more: {
            'layers': {
              'structure': {'locked': true},
            },
          },
        ),
      );
      rig.drag((2, 2.5), (3, 3));
      expect(rig.plan.notice!.text, 'The plan changed. Try again.');
      expect(rig.plan.selection.selected, {'chair'}, reason: 'the wall can\'t be selected any more');
      expect((rig.saved['chair']! as PlanSymbol).at, const PlanPoint(2, 2.5));
    });

    test('an unusable item can be selected and deleted', () {
      final data = planOf(
        walls: [
          {
            'id': 'odd',
            'a': [1, 1],
            'b': ['x', 1],
          },
        ],
      );
      final rig = PlanRig(data);
      final shape = rig.plan.scene.shapes.single;
      rig.plan.selectShapes([shape]);
      expect(rig.plan.selection.places, hasLength(1));
      rig.key(LogicalKeyboardKey.delete);
      expect(rig.saved.walls, isEmpty);
      expect(rig.plan.scene.shapes, isEmpty);
    });

    test('an unusable entry is selected by its place only while the list is as it was', () {
      Map<String, Object?> odd(String id, num x) => {
        'id': id,
        'a': [x, 1],
        'b': ['x', 1],
      };
      final rig = PlanRig(planOf(walls: [odd('one', 1), odd('two', 3)]));
      rig.plan.selectShapes([rig.plan.scene.shapes.first]);
      expect(rig.plan.selection.places, hasLength(1));
      rig.outside(planOf(walls: [odd('one', 1), odd('two', 3)], symbols: [symbol('c', 'chair', 'furniture', 5, 5)]));
      expect(rig.plan.deleteSelection(), isFalse, reason: 'the change shows first');
      expect(rig.plan.selection.places, hasLength(1), reason: 'the list is the same');
      final other = planOf(walls: [odd('two', 3), odd('one', 1)]);
      rig.outside(other);
      expect(rig.plan.deleteSelection(), isFalse);
      expect(rig.plan.selection.isEmpty, isTrue);
      expect(rig.plan.deleteSelection(), isFalse);
      expect(rig.saved, other);
    });

    test('a double click opens the field for a label and for a length', () {
      final rig = PlanRig(furnished)..doubleClick(2, 2.5);
      rig.plan.text!.controller.text = 'Armchair';
      rig.click(7, 5);
      expect((rig.saved['chair']! as PlanSymbol).label, 'Armchair');
      rig.doubleClick(1, 2);
      expect(rig.plan.text!.isNumber, isTrue);
      rig.plan.text!.controller.text = '3.5';
      expect(rig.plan.commitText(), isTrue);
      expect((rig.saved['w']! as PlanWall).length, closeTo(3.5, 1e-9));
    });

    test('two clicks far apart in time are no double click', () {
      final rig = PlanRig(furnished)
        ..click(2, 2.5)
        ..click(2, 2.5);
      expect(rig.plan.text, isNull);
    });
  });

  group('keys', () {
    test('arrows move by a centimeter or ten, and one press is one step', () {
      final rig = PlanRig(furnished)..click(2, 2.5);
      rig.key(LogicalKeyboardKey.arrowRight);
      for (var i = 0; i < 4; i++) {
        rig.key(LogicalKeyboardKey.arrowRight, repeat: true);
      }
      expect(rig.canvas.canUndo, isFalse);
      rig.keyUp(LogicalKeyboardKey.arrowRight);
      expect((rig.saved['chair']! as PlanSymbol).at, const PlanPoint(2.05, 2.5));
      expect(rig.undoAll(), 1);
    });

    test('arrows move half an inch on an imperial plan', () {
      final rig = PlanRig(planOf(symbols: [symbol('c', 'chair', 'furniture', 2, 2)], more: {'units': 'imperial'}))
        ..click(2, 2)
        ..key(LogicalKeyboardKey.arrowUp)
        ..keyUp(LogicalKeyboardKey.arrowUp);
      expect((rig.saved['c']! as PlanSymbol).at.y, closeTo(2.0127, 1e-9));
    });

    test('arrows pan when nothing is selected, and in the Pan tool', () {
      final rig = PlanRig(furnished);
      final before = rig.view.viewport.center;
      rig.key(LogicalKeyboardKey.arrowRight);
      expect(rig.view.viewport.center.x, greaterThan(before.x));
      expect(rig.canvas.canUndo, isFalse);
    });

    test('Delete and Backspace delete the selection, and never reach the canvas', () {
      for (final key in [LogicalKeyboardKey.delete, LogicalKeyboardKey.backspace]) {
        final rig = PlanRig(furnished);
        expect(rig.key(key), KeyEventResult.handled);
        expect(rig.canvas.canUndo, isFalse);
        rig
          ..click(1, 2)
          ..plan.adds = true
          ..click(2, 2.5);
        expect(rig.key(key), KeyEventResult.handled);
        expect(rig.saved.walls.map((wall) => wall.id), ['s', 'e', 'n']);
        expect(rig.saved.symbols, hasLength(1));
        expect(rig.undoAll(), 1);
      }
    });

    test('Tab goes through the items, tells each, and ends after the last', () {
      final rig = PlanRig(furnished);
      final seen = <String>[];
      while (rig.key(LogicalKeyboardKey.tab) == KeyEventResult.handled) {
        seen.addAll(rig.plan.selection.selected);
      }
      expect(seen.toSet(), {'s', 'e', 'n', 'w', 'd', 'chair', 'lamp'});
      expect(seen, hasLength(7));
      expect(rig.plan.selection.isEmpty, isTrue);
      expect(rig.said, contains(startsWith('Wall, 4.00')));
    });

    test('each letter picks its tool, and with Shift none', () {
      for (final (key, tool) in [
        (LogicalKeyboardKey.keyW, PlanTool.wall),
        (LogicalKeyboardKey.keyD, PlanTool.door),
        (LogicalKeyboardKey.keyN, PlanTool.window),
        (LogicalKeyboardKey.keyR, PlanTool.room),
        (LogicalKeyboardKey.keyS, PlanTool.symbol),
        (LogicalKeyboardKey.keyM, PlanTool.measure),
        (LogicalKeyboardKey.keyI, PlanTool.pin),
        (LogicalKeyboardKey.keyH, PlanTool.pan),
        (LogicalKeyboardKey.keyZ, PlanTool.zoom),
        (LogicalKeyboardKey.keyV, PlanTool.select),
      ]) {
        final rig = PlanRig(furnished)..plan.setTool(tool == PlanTool.pan ? PlanTool.wall : PlanTool.pan);
        expect(rig.key(key), KeyEventResult.handled);
        expect(rig.plan.tool, tool);
      }
    });

    test('plus, minus and 0 in the Zoom tool', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.zoom);
      rig.key(LogicalKeyboardKey.equal, character: '+');
      expect(rig.view.viewport.scale, 125);
      rig.key(LogicalKeyboardKey.minus, character: '-');
      expect(rig.view.viewport.scale, closeTo(100, 1e-9));
      final at = rig.view.viewport.toPlan(const Offset(200, 200));
      rig.click(at.x, at.y);
      expect(rig.view.viewport.scale, 125);
      expect(rig.view.viewport.toPlan(const Offset(200, 200)).distanceTo(at), closeTo(0, 1e-9));
    });
  });

  group('fingers and pens', () {
    test('a second finger drops the drag, keeps the anchor and the number, and pans', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      rig
        ..tap(1, 1)
        ..type('2');
      final center = rig.view.viewport.center;
      final one = rig.pointer(_touch), two = rig.pointer(_touch);
      rig
        ..down(one, 3, 1)
        ..move(one, 3, 2)
        ..down(two, 5, 2);
      expect((rig.input.isAnchored, rig.input.typed!.length), (true, '2'));
      rig
        ..move(one, 4, 2)
        ..move(two, 6, 2)
        ..up(one)
        ..up(two);
      expect(rig.view.viewport.center, isNot(center));
      expect(rig.data.walls, isEmpty);
    });

    test('a second finger drops a line that began with the first one', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      final one = rig.pointer(_touch), two = rig.pointer(_touch);
      rig
        ..down(one, 1, 1)
        ..move(one, 3, 1)
        ..down(two, 5, 2)
        ..up(two)
        ..move(one, 4, 1)
        ..up(one);
      expect(rig.input.isAnchored, isFalse);
      expect(rig.data.walls, isEmpty);
    });

    test('a hold selects what is under it, and toggles nothing', () {
      final rig = PlanRig(furnished)..plan.select(['chair', 'lamp']);
      void hold(num x, num y) {
        final finger = rig.pointer(_touch);
        rig
          ..down(finger, x, y)
          ..wait(500)
          ..up(finger);
      }

      hold(2, 2.5);
      expect(rig.plan.selection.selected, {'chair', 'lamp'}, reason: 'a menu is for all of them');
      hold(5, 2);
      expect(rig.plan.selection.selected, {'e'});
    });

    test('a slow tap in another tool places its point, and selects nothing', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.wall);
      void hold(num x, num y) {
        final finger = rig.pointer(_touch);
        rig
          ..down(finger, x, y)
          ..wait(700)
          ..up(finger);
        expect(rig.plan.selection.isEmpty, isTrue);
      }

      hold(1, 1);
      expect(rig.input.isAnchored, isTrue);
      hold(5, 4);
      expect(hasWall(rig.saved, 1, 1, 5, 4), isTrue);
      rig.plan.setSymbol(SymbolKind.table);
      final finger = rig.pointer(_touch);
      rig
        ..down(finger, 2, 2.5)
        ..wait(700)
        ..up(finger);
      expect(rig.saved.symbols, hasLength(3));
    });

    test('a palm does nothing while a pen is down, nor 250 ms after', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.wall);
      final pen = rig.pointer(_pen), palm = rig.pointer(_touch), late = rig.pointer(_touch);
      final center = rig.view.viewport.center;
      rig
        ..down(pen, 6, 1)
        ..down(palm, 4, 4)
        ..move(palm, 3, 3)
        ..move(pen, 7, 1)
        ..up(pen)
        ..down(late, 2, 2)
        ..move(late, 3, 2)
        ..up(late)
        ..up(palm);
      expect(hasWall(rig.saved, 6, 1, 7, 1), isTrue);
      expect(rig.saved.walls, hasLength(5));
      expect(rig.view.viewport.center, center);
      rig
        ..wait(250)
        ..plan.setTool(PlanTool.select)
        ..tap(2, 2.5);
      expect(rig.plan.selection.selected, {'chair'});
    });

    test('a hand that was down first loses its work to the pen', () {
      final rig = PlanRig(furnished);
      final palm = rig.pointer(_touch), pen = rig.pointer(_pen);
      rig
        ..down(palm, 2, 2.5)
        ..move(palm, 3, 2.5)
        ..down(pen, 4, 2.5)
        ..up(pen)
        ..move(palm, 3.5, 2.5)
        ..up(palm);
      expect(rig.canvas.canUndo, isFalse);
      expect(rig.plan.selection.selected, {'lamp'});
    });

    test('pencil only: a finger pans in a drawing tool, and a pen draws', () {
      final pencilOnly = ValueNotifier(true);
      addTearDown(pencilOnly.dispose);
      final rig = PlanRig(furnished, pencilOnly: pencilOnly)..plan.setTool(PlanTool.wall);
      final center = rig.view.viewport.center;
      rig.drag((6, 1), (7, 1), kind: _touch);
      expect(rig.view.viewport.center.x, closeTo(center.x - 1, 1e-9));
      expect(rig.data.walls, hasLength(4));
      rig
        ..wait(1000)
        ..drag((6, 1), (7, 1), kind: _pen);
      expect(rig.data.walls, hasLength(5));
      pencilOnly.value = false;
      rig
        ..wait(1000)
        ..drag((6, 2), (7, 2), kind: _touch);
      expect(rig.data.walls, hasLength(6));
    });

    test('pencil only: a finger still selects', () {
      final pencilOnly = ValueNotifier(true);
      addTearDown(pencilOnly.dispose);
      final rig = PlanRig(furnished, pencilOnly: pencilOnly)..tap(2, 2.5);
      expect(rig.plan.selection.selected, {'chair'});
    });

    test('an eraser selects and offers to delete, in any tool, and rubs nothing out', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.wall);
      rig.drag((3, 2), (2, 2.5), kind: PointerDeviceKind.invertedStylus);
      expect(rig.plan.selection.selected, {'chair'});
      expect(rig.canvas.canUndo, isFalse);
      expect(rig.plan.notice!.text, 'Delete this chair?');
      rig.plan.notice!.action!();
      expect(rig.saved['chair'], isNull);
      expect(rig.undoAll(), 1);
    });

    test('what the eraser offers to delete is what goes', () {
      PlanRig offered() {
        final rig = PlanRig(furnished)..click(2, 2.5, kind: PointerDeviceKind.invertedStylus);
        expect(rig.plan.notice!.actionLabel, 'Delete');
        return rig;
      }

      // Another selection: the question goes, and its button, pressed before the
      // next frame, does nothing.
      var rig = offered();
      var delete = rig.plan.notice!.action!;
      rig.plan.select(['lamp']);
      expect(rig.plan.notice, isNull);
      delete();
      expect(rig.saved, furnished);

      // The same selection again isn't what was asked about.
      rig.plan.select(['chair']);
      delete();
      expect(rig.saved, furnished);

      // An edit of the plan.
      rig = offered();
      delete = rig.plan.notice!.action!;
      expect(rig.plan.setUnits(PlanUnits.imperial), isTrue);
      expect(rig.plan.notice, isNull);
      delete();
      expect(rig.saved['chair'], isNotNull);

      // One from outside that no frame has shown yet.
      rig = offered();
      rig.outside(planOf(walls: rectangle(1, 1, 4, 3), symbols: [symbol('chair', 'bed', 'furniture', 6, 5)]));
      rig.plan.notice!.action!();
      expect(rig.saved['chair'], isNotNull);
      expect(rig.plan.notice!.text, 'The plan changed. Try again.');
    });

    test('the second button selects what is under it, and moves nothing', () {
      final rig = PlanRig(furnished);
      final pen = rig.pointer(_pen);
      rig
        ..down(pen, 2, 2.5, buttons: kPrimaryButton | kPrimaryStylusButton)
        ..move(pen, 3, 3)
        ..up(pen);
      expect(rig.plan.selection.selected, {'chair'});
      expect(rig.canvas.canUndo, isFalse);
    });

    test('a pointer that is cancelled keeps the anchor and the number', () {
      final rig = PlanRig(PlanData.empty())..plan.setTool(PlanTool.wall);
      rig
        ..click(1, 1)
        ..type('2');
      final mouse = rig.pointer();
      rig
        ..down(mouse, 3, 1)
        ..move(mouse, 4, 1);
      rig.input.cancel(mouse.cancel(timeStamp: rig.now));
      expect((rig.input.isAnchored, rig.input.typed!.length), (true, '2'));
      expect(rig.data.walls, isEmpty);
    });
  });

  group('writing', () {
    test('an edit over other data is dropped, shows it, and is told once', () {
      final rig = PlanRig(furnished)..click(2, 2.5);
      rig.outside(planOf(walls: rectangle(1, 1, 4, 3), symbols: [symbol('chair', 'chair', 'furniture', 6, 5)]));
      rig.said.clear();
      expect(rig.plan.moveBy(1, 0), isFalse);
      expect((rig.data['chair']! as PlanSymbol).at, const PlanPoint(6, 5));
      expect(rig.said, ['The plan changed. Try again.']);
      expect(rig.plan.moveBy(1, 0), isTrue);
      expect((rig.saved['chair']! as PlanSymbol).at, const PlanPoint(7, 5));
    });

    test('a page that can\'t be changed takes nothing', () {
      final rig = PlanRig(furnished)..click(2, 2.5);
      rig.canvas.readOnly = true;
      expect(rig.live, LiveState.blocked);
      expect(rig.plan.deleteSelection(), isFalse);
      expect(rig.plan.notice!.text, 'This plan can\'t be changed now.');
      expect(rig.saved['chair'], isNotNull);
    });

    test('a type that isn\'t allowed takes nothing', () {
      final rig = PlanRig(furnished)..click(2, 2.5);
      rig.canvas.disallowedTypes = {PlanCodec.id};
      expect(rig.live, LiveState.blocked);
      expect(rig.plan.deleteSelection(), isFalse);
      expect(rig.saved['chair'], isNotNull);
    });

    test('a sealed box takes nothing', () {
      final rig = PlanRig(furnished)..click(2, 2.5);
      final box = rig.canvas.page.node(rig.id)! as BoxRecord;
      rig.canvas.applyExternal(
        rig.canvas.page.replaceNode(box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward'))),
        save: false,
      );
      expect(rig.live, LiveState.blocked);
      expect(rig.plan.deleteSelection(), isFalse);
      expect(rig.saved['chair'], isNotNull);
    });

    test('undo and redo show the page\'s plan at once', () {
      final rig = PlanRig(furnished)..click(2, 2.5);
      rig.plan
        ..deleteSelection()
        ..undo();
      expect(rig.data, furnished);
      expect(rig.plan.notice, isNull);
      rig.plan.redo();
      expect(rig.data['chair'], isNull);
      rig.plan.undo();
      expect(rig.plan.selectNext(), isTrue);
      expect(rig.plan.moveBy(1, 0), isTrue, reason: 'nothing is stale');
    });

    test('what can\'t be saved is offered for removal, which says it is for good', () {
      const far = '{"id":"far","a":[1e999,0],"b":[0,0]}';
      PlanRig rigOf(String more) => PlanRig(
        PlanData.empty(),
        raw:
            '{"v":1,"units":"metric","walls":[$far],'
            '"symbols":[{"id":"y","kind":"bed","layer":"furniture","at":[2,2],"size":[1,1]}]$more}',
      );
      final rig = rigOf('');
      expect(
        rig.plan.notice!.text,
        '1 item can\'t be saved, so this plan can\'t be changed. Removing it can\'t be undone.',
      );
      rig
        ..click(2, 2)
        ..key(LogicalKeyboardKey.delete);
      expect(rig.data['y'], isNotNull);
      expect(rig.plan.notice!.actionLabel, 'Remove', reason: 'it still stands');
      rig.plan.closeNotice();
      expect(rig.plan.notice, isNull);
      rig.drag((2, 2), (3, 3));
      expect(rig.plan.notice!.actionLabel, 'Remove', reason: 'back when it is in the way');
      rig.plan.notice!.action!();
      expect(rig.saved.walls, isEmpty);
      expect(rig.saved['y'], isNotNull);
      expect(rig.canvas.canUndo, isFalse);
      expect(rig.plan.notice!.text, contains('was removed. This can\'t be undone.'));

      // A field that can't be saved isn't an item to remove.
      final other = rigOf(',"later":1e999');
      expect(other.data.hasUnwritableField, isTrue);
      expect(other.plan.notice, isNull);

      // The image is taken out with the items.
      final both = rigOf(',"image":{"at":[0,0],"metersPerPixel":1e999}');
      expect(both.plan.notice!.text, startsWith('1 item and the tracing image can\'t be saved'));
      both.plan.notice!.action!();
      expect((both.saved.hasImage, both.saved.walls.length, both.canvas.canUndo), (false, 0, false));
    });
  });

  group('what a button does', () {
    test('a door changes its hinge and its swing', () {
      final rig = PlanRig(furnished)..plan.select(['d']);
      PlanOpening door() => rig.saved['d']! as PlanOpening;
      final before = door();
      expect(rig.plan.flipHinge(), isTrue);
      expect((door().hinge, door().swing), (WallEnd.b, before.swing));
      expect(rig.plan.flipSwing(), isTrue);
      expect((door().hinge, door().swing), (WallEnd.b, before.swing!.other));
      expect((door().offset, door().width), (before.offset, before.width));
      expect(rig.plan.selection.selected, {'d'});
      expect(rig.undoAll(), 2);
      rig.plan.select(['s']);
      expect((rig.plan.flipHinge(), rig.plan.flipSwing()), (false, false), reason: 'no door');
    });

    test('units, labels and the scale', () {
      final rig = PlanRig(furnished);
      expect(rig.plan.setUnits(PlanUnits.imperial), isTrue);
      expect((rig.saved.units, rig.saved.labels.feetInches), (PlanUnits.imperial, true));
      expect(rig.plan.setUnits(PlanUnits.imperial), isFalse, reason: 'nothing changes');
      expect(rig.plan.setDisplay(decimals: 1), isTrue);
      expect(rig.saved.labels.decimals, 1);
      expect(rig.plan.setDisplay(feetInches: false), isTrue);
      expect((rig.saved.labels.decimals, rig.saved.labels.feetInches), (1, false));
      expect(rig.plan.setUnits(PlanUnits.imperial), isFalse, reason: 'decimal feet stays a choice');
      expect(rig.plan.setDisplay(decimals: 9), isFalse);
      expect(rig.plan.notice!.text, 'Labels have 0 to 4 decimals.');
      expect(rig.saved.scaled, isFalse);
      expect(rig.plan.acceptScale(), isTrue);
      expect(rig.saved.scaled, isTrue);
      expect((rig.saved['s']! as PlanWall).length, 4, reason: 'its meters are real ones now');
      expect(rig.undoAll(), 4);
    });
  });

  group('previews', () {
    test('a refused door shows for as long as the notice does', () {
      for (final kind in [PointerDeviceKind.mouse, _touch]) {
        final rig = PlanRig(furnished)
          ..plan.setTool(PlanTool.door)
          ..click(2, 1, kind: kind);
        expect((rig.input.refused! as OpeningPreview).refusal, PlanRefusalReason.openingsOverlap);
        rig.plan.closeNotice();
        expect(rig.input.refused, isNull);
        rig.click(2, 1, kind: kind);
        expect(rig.input.refused, isNotNull);
        final notice = rig.plan.notice;
        rig.input.reset();
        expect(rig.plan.notice, same(notice));
        expect(rig.input.refused, isNull, reason: 'as after a change from outside');
        rig
          ..click(2, 1, kind: kind)
          ..plan.setTool(PlanTool.select);
        expect(rig.input.refused, isNull);
      }
    });

    test('a refused wall shows for as long as the notice does', () {
      final rig = PlanRig(furnished)
        ..plan.setTool(PlanTool.wall)
        ..tap(1, 1)
        ..tap(5, 1);
      final refused = rig.input.refused! as LinePreview;
      expect((refused.from, refused.to!.point), (const PlanPoint(1, 1), const PlanPoint(5, 1)));
      rig.tap(5, 3);
      expect(rig.input.refused, isNull);
    });

    test('a typed length has one unit, and none on a plan without a scale', () {
      final metric = planOf(more: {'scaled': true}), imperial = planOf(more: {'scaled': true, 'units': 'imperial'});
      for (final typed in ['', '3', '2.5', '1/2']) {
        expect((typedLengthUnit(typed, metric), typedLengthUnit(typed, imperial)), ('m', 'ft'));
        expect(typedLengthUnit(typed, PlanData.empty()), '');
      }
      for (final typed in ['3 m', '30c', '5\'', '6"', '5\u2019', '6\u2033', '2 FT']) {
        expect(typedLengthUnit(typed, metric), '', reason: typed);
      }
    });

    test('a selected item has no label when only the place under the handle is left', () {
      final data = planOf(
        symbols: [
          {...symbol('t', 'table', 'furniture', 4, 5.7), 'size': [7.9, 0.5], 'label': 'Counter'},
        ],
      );
      final rig = PlanRig(data);
      expect(rig.plan.frame.labels, hasLength(1));
      rig.plan.select(['t']);
      expect(rig.input.handles()[PlanHandle.turn]!.dy, greaterThan(55), reason: 'there is no room above');
      expect(rig.plan.frame.labels, isEmpty);
      expect(rig.plan.frame.hiddenLabels, 1);
    });

    test('what the overlay draws', () {
      void Function(Canvas) drawing(PlanRig rig) {
        final texts = PlanTexts();
        addTearDown(texts.dispose);
        return (canvas) => PlanOverlayPainter(rig.plan, rig.plan.frame, texts).paint(canvas, const Size(800, 600));
      }

      PaintPattern inColor(Color color) => paints
        ..something((_, args) => args.whereType<Paint>().any((paint) => paint.color.toARGB32() == color.toARGB32()));

      // A wall that isn't there yet is hollow.
      final wall = PlanRig(PlanData.empty())
        ..plan.setTool(PlanTool.wall)
        ..click(1, 1)
        ..hover(5, 1);
      final look = wall.plan.frame.look;
      expect(
        drawing(wall),
        paints
          ..path(color: look.accent.withValues(alpha: 0.15), style: PaintingStyle.fill)
          ..path(color: look.accent, style: PaintingStyle.stroke, strokeWidth: 1.5),
      );

      // A refused door: the ghost while the notice says why, and no second
      // reason beside it.
      final finger = PlanRig(furnished)
        ..plan.setTool(PlanTool.door)
        ..click(2, 1, kind: _touch);
      expect(finger.input.preview, isNull);
      expect(drawing(finger), inColor(look.error));
      finger.plan.closeNotice();
      expect(drawing(finger), isNot(inColor(look.error)));
      final mouse = PlanRig(furnished)
        ..plan.setTool(PlanTool.door)
        ..click(2, 1)
        ..hover(2, 1);
      expect((mouse.input.preview! as OpeningPreview).refusal, isNotNull);
      expect(mouse.plan.notice, isNotNull);
      expect(drawing(mouse), inColor(look.error));
      expect(drawing(mouse), isNot(paints..paragraph()));
      mouse.plan.closeNotice();
      expect(drawing(mouse), paints..paragraph());

      // A pin that has no page yet is hollow too, and stays while one is picked.
      final pin = PlanRig(furnished)
        ..plan.setTool(PlanTool.pin)
        ..hover(3, 2);
      final ghost = paints
        // Past the mark of the snap.
        ..something(
          (_, args) => args.whereType<Paint>().any(
            (paint) => paint.style == PaintingStyle.fill && paint.color.toARGB32() == look.background.toARGB32(),
          ),
        )
        ..path(color: look.accent.withValues(alpha: 0.15), style: PaintingStyle.fill)
        ..path(color: look.accent, style: PaintingStyle.stroke, strokeWidth: 2);
      expect(drawing(pin), ghost);
      pin
        ..click(3, 2)
        ..hover(1, 1);
      expect(drawing(pin), ghost);
      pin.key(LogicalKeyboardKey.escape);
      pin.input.leave();
      expect(drawing(pin), isNot(ghost));
    });

    test('no label is under the handle that turns a selection', () {
      final data = planOf(
        walls: rectangle(1, 1, 6, 4),
        rooms: [
          room('r', 'Living room', ['s', 'e', 'n', 'w']),
        ],
        symbols: [
          {...symbol('t', 'table', 'furniture', 4, 2.2), 'label': 'Table'},
          {...symbol('u', 'table', 'furniture', 4, 2.98), 'label': 'Lamp'},
        ],
      );
      for (final isTouch in [false, true]) {
        final rig = PlanRig(data);
        rig.plan.isTouch = isTouch;
        for (final ids in [
          ['t'],
          ['t', 'u'],
          ['u'],
        ]) {
          rig.plan.select(ids);
          final area = rig.input.turnArea;
          expect(area, hasLength(2));
          expect(area.first.contains(rig.input.handles()[PlanHandle.turn]!), isTrue);
          for (final label in rig.plan.frame.labels) {
            expect(area.any(label.rect.overlaps), isFalse, reason: '$ids ${label.shape.id} $isTouch');
          }
        }
        rig.plan.clearSelection();
        expect(rig.input.turnArea, isEmpty);
        expect(rig.plan.frame.labels.map((label) => label.shape.id), containsAll(['r', 't', 'u']));
      }
    });
  });

  group('hostile data', () {
    test('no gesture throws, and none writes when it can\'t', () {
      const huge = 1.7e308;
      final data = planOf(
        walls: [
          wall('w0', -huge, -huge, huge, huge),
          wall('w1', 1, 1, 1, 1),
          wall('w1', 1, 1, 5, 1),
          {'id': 7},
          'x',
        ],
        openings: [door('d', 'w0', huge, huge), window('o', 'none', -1, 0)],
        rooms: [
          room('r', 'a\u0000\ud800' * 60, ['w0'], huge, 0),
        ],
        symbols: [
          {
            ...symbol('s', 'bed', 'furniture', huge, huge),
            'size': [huge, huge],
          },
          symbol('t', 'chair', 'furniture', 3, 3, angle: huge),
        ],
        pins: [pin('p', 2, 2)],
      );
      final rig = PlanRig(data);
      for (final tool in PlanTool.values) {
        rig.plan.setTool(tool);
        for (final kind in [PointerDeviceKind.mouse, _touch, PointerDeviceKind.invertedStylus]) {
          rig
            ..wait(1000)
            ..click(1, 1, kind: kind)
            ..click(3, 3, kind: kind)
            ..drag((3, 3), (5, 4), kind: kind)
            ..drag((0, 0), (8, 6), kind: kind)
            ..plan.dropText();
        }
        rig.plan.selectAll();
        rig.plan
          ..moveBy(1, 1)
          ..rotate(90)
          ..mirror(PlanFlip.topToBottom)
          ..duplicate();
        while (rig.plan.selectNext()) {
          rig.input.handles();
          rig.plan
            ..editSelection()
            ..dropText();
        }
        rig.plan.setTool(tool);
        rig
          ..key(LogicalKeyboardKey.enter)
          ..key(LogicalKeyboardKey.arrowDown)
          ..key(LogicalKeyboardKey.tab)
          ..plan.dropText();
      }
      expect(rig.saved, rig.data);
    });

    test('a view millions of meters out writes nothing out of bounds', () {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.wall);
      rig.view.panBy(const Offset(-1e12, 0));
      final center = rig.view.viewport.center;
      expect(center.x, PlanLimits.coordinate);
      rig
        ..click(center.x - 1, center.y)
        ..hover(center.x + 1, center.y);
      expect(lineOf(rig).isRefused, isTrue);
      rig.click(center.x + 1, center.y);
      expect(rig.plan.notice!.text, startsWith('A plan reaches'));
      expect(rig.saved.walls, hasLength(4));
    });
  });

  group('counted work', () {
    final many = planOf(
      walls: [for (var i = 0; i < 1000; i++) wall('w$i', i % 40, i ~/ 40, i % 40 + 0.9, i ~/ 40)],
      symbols: [
        for (var i = 0; i < 5000; i++) symbol('s$i', 'chair', 'furniture', i % 100 * 0.4, i ~/ 100 * 0.5 + 0.2),
      ],
    );

    test('a move of the pointer asks only what is near it', () {
      final rig = PlanRig(many);
      for (final tool in [PlanTool.select, PlanTool.wall, PlanTool.door, PlanTool.symbol, PlanTool.measure]) {
        rig.plan.setTool(tool);
        rig.hover(4, 3);
        PlanHits.measured = 0;
        PlanIndex.looks = 0;
        rig.hover(4.05, 3.02);
        expect(PlanHits.measured, inInclusiveRange(1, 60), reason: '$tool');
        expect(PlanIndex.looks, lessThan(800), reason: '$tool');
      }
    });

    test('a drag of everything makes its outline once', () {
      final some = many.change(lists: {PlanList.symbols: many.symbols.take(2000).toList()});
      final rig = PlanRig(some)..plan.selectAll();
      final mouse = rig.pointer();
      rig
        ..down(mouse, 4, 3.2)
        ..move(mouse, 4.5, 3.2);
      expect(rig.plan.notice?.text, isNull);
      final preview = rig.input.preview! as DragPreview;
      final path = preview.ghost.pathIn(rig.view.viewport);
      PlanHits.measured = 0;
      rig.move(mouse, 5, 3.4);
      final next = rig.input.preview! as DragPreview;
      expect(identical(next.ghost.pathIn(rig.view.viewport), path), isTrue);
      expect(PlanHits.measured, lessThan(60));
      expect(rig.saved, some);
    });

    test('a search where any number of items lie in one place is bounded', () {
      final heap = planOf(symbols: [for (var i = 0; i < 20000; i++) symbol('s$i', 'chair', 'furniture', 4, 3)]);
      final rig = PlanRig(heap);
      PlanHits.measured = 0;
      rig.hover(4, 3);
      expect(PlanHits.measured, PlanHits.most);
    });
  });

  group('A hidden layer', () {
    PlanData hidden(PlanLayer layer) => planOf(
      walls: rectangle(1, 1, 4, 3),
      openings: [door('d', 's', 0.5, 0.9)],
      rooms: [
        room('r', 'Pantry', ['s', 'e', 'n', 'w'], 3, 2.5),
      ],
      symbols: [
        for (final (index, layer) in PlanLayer.values.skip(1).indexed) symbol(layer.name, 'chair', layer.name, 2, 1.5 + index / 2),
        for (final (index, layer) in PlanLayer.values.skip(1).indexed)
          symbol('odd-${layer.name}', 'later', layer.name, 4, 1.5 + index / 2),
      ],
      pins: [pin('p', 3, 3.5)],
      more: {
        'layers': {
          layer.name: {'visible': false},
        },
      },
    );

    test('has no room to point at, measure, reach with Tab or name', () {
      final rig = PlanRig(hidden(PlanLayer.structure))..plan.setTool(PlanTool.room);
      rig.said.clear();
      rig.hover(3, 2.5);
      expect(rig.input.preview, isNull);
      expect(rig.key(LogicalKeyboardKey.tab), KeyEventResult.ignored, reason: 'on to the next control');
      expect(rig.input.preview, isNull);
      rig.key(LogicalKeyboardKey.arrowRight);
      expect(rig.input.preview, isNull);
      expect(rig.said, isEmpty);
      rig.key(LogicalKeyboardKey.enter);
      expect(rig.plan.text, isNull);
      expect(rig.plan.notice!.text, 'The structure layer is hidden.');
    });

    for (final layer in PlanLayer.values) {
      test('gives no tool anything of ${layer.name}', () {
        final data = hidden(layer), rig = PlanRig(data);
        bool isHidden(PlanShape? shape) => shape != null && shape.layer == layer;
        final its = [
          for (final list in PlanList.values)
            for (final (index, item) in data.itemsOf(list).indexed)
              if (layerOf(item, list) == layer)
                switch (item) {
                  UsableItem(:final id) => (id, null),
                  UnusableItem() => (null, (list: list, index: index)),
                },
        ];
        expect(its, isNotEmpty);
        expect(rig.plan.scene.shapes.where(isHidden), isEmpty, reason: 'drawn');

        // Select: under the pointer, in a marquee, with Tab, all, and the list.
        for (var x = 0.5; x <= 5.5; x += 0.25) {
          for (var y = 0.5; y <= 4.5; y += 0.25) {
            rig.hover(x, y);
            expect(isHidden(rig.input.hovered), isFalse);
          }
        }
        void expectNone(String how) {
          final marks = rig.plan.selection;
          for (final (id, place) in its) {
            expect(id != null && marks.selected.contains(id) || marks.places.contains(place), isFalse, reason: how);
          }
        }

        rig.drag((0.2, 0.2), (5.8, 4.8));
        expect(rig.plan.selection.isEmpty, isFalse);
        expectNone('a marquee');
        rig.plan
          ..clearSelection()
          ..selectAll();
        expectNone('all');
        rig.plan.clearSelection();
        while (rig.plan.selectNext()) {
          expectNone('Tab');
        }
        for (final (id, place) in its) {
          expect(rig.plan.pick(id: id, place: place), isFalse);
          expect(rig.plan.notice!.text, 'The ${layer.name} layer is hidden.');
        }
        expectNone('the list');

        if (layer != PlanLayer.structure) return;
        // What the other tools take from it: a wall, or a point on one.
        for (final tool in [PlanTool.door, PlanTool.window, PlanTool.wall, PlanTool.measure, PlanTool.symbol, PlanTool.pin]) {
          rig.plan.setTool(tool);
          rig.hover(1.01, 1.01);
          switch (rig.input.preview) {
            case SpotPreview(:final at) || SymbolPreview(:final at) || PinPreview(:final at):
              expect((at.kind, at.wall), (PlanSnapKind.grid, null), reason: tool.name);
            case final preview:
              expect(preview, isNull);
              expect(tool.opening, isNotNull);
          }
        }
      });

      test('that is ${layer.name} takes its items out of the selection', () {
        final data = hidden(layer);
        final rig = PlanRig(data);
        expect(rig.plan.setLayer(layer, visible: true), isTrue);
        final its = [
          for (final shape in rig.plan.scene.shapes)
            if (shape.layer == layer) shape,
        ];
        rig.plan.selectShapes(its);
        expect(rig.plan.selection.length, its.length);
        expect(rig.plan.setLayer(layer, visible: false), isTrue);
        expect(rig.plan.selection.isEmpty, isTrue);
      });
    }

    test('that is hidden while a room is picked takes the room along', () {
      for (final elsewhere in [false, true]) {
        final rig = PlanRig(planOf(walls: rectangle(1, 1, 4, 3)))..plan.setTool(PlanTool.room);
        rig.hover(3, 2.5);
        expect(rig.input.preview, isA<FacePreview>());
        if (elsewhere) {
          rig.outside(changed(rig.data, edit(rig.data).setLayer(PlanLayer.structure, visible: false)).data);
          rig.plan.load(rig.saved);
        } else {
          rig.plan.setLayer(PlanLayer.structure, visible: false);
        }
        expect(rig.input.preview, isNull);
        rig.hover(3, 2.5);
        expect(rig.input.preview, isNull);
      }
    });
  });
}
