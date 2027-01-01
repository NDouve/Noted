// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';

import 'plan_rig.dart';
import 'plan_test_support.dart';
import 'plan_ui_support.dart' show PlanWorld;

const String _prompt = 'Pick the closed room for this name.';

/// A closed room without a name, and a name that is on none.
final PlanData _data = planOf(
  walls: rectangle(1, 1, 4, 3),
  rooms: [
    room('r', 'Pantry', ['gone'], 6, 5),
  ],
);

/// "Put it on a room" was pressed for that name.
PlanRig _asked() {
  final rig = PlanRig(_data);
  rig.plan.select(['r']);
  rig.plan.assignRoom('r');
  expect(rig.plan.notice!.text, _prompt);
  return rig;
}

/// Expects a click on the room to ask for its name, and to move none there.
void _expectNew(PlanRig rig) {
  expect(rig.plan.notice?.text, isNot(_prompt));
  if (rig.plan.tool != PlanTool.room) rig.plan.setTool(PlanTool.room);
  rig.click(3, 2);
  expect(rig.plan.text?.target, isA<NewRoomName>());
  expect(rig.saved.rooms.single.face, ['gone']);
}

void main() {
  group('A name that waits for a room waits no more after', () {
    final ends = <String, void Function(PlanRig rig)>{
      'Escape': (rig) => rig.key(LogicalKeyboardKey.escape),
      'its notice is closed': (rig) => rig.plan.closeNotice(),
      'another tool': (rig) => rig.plan.setTool(PlanTool.wall),
      'the same tool, picked again': (rig) => rig.plan.setTool(PlanTool.room),
      'a symbol to place': (rig) => rig.plan.setSymbol(SymbolKind.bed),
      'another selection': (rig) => rig.plan.select(['s']),
      'an item of the list': (rig) => rig.plan.pick(id: 's'),
      'all items selected': (rig) => rig.plan.selectAll(),
      'the scale is asked for': (rig) => rig.plan.askScale(),
      'the box is left': (rig) => rig.plan.leave(),
    };
    ends.forEach((name, end) {
      test(name, () {
        final rig = _asked();
        end(rig);
        _expectNew(rig);
      });
    });

    test('the eraser on an item', () {
      final rig = _asked();
      final pen = rig.pointer(PointerDeviceKind.invertedStylus);
      rig
        ..down(pen, 3, 1)
        ..up(pen);
      expect(rig.plan.selection.selected, {'s'});
      _expectNew(rig);
    });

    test('the page turns read-only, or shows another box, and back', () {
      for (final leave in <void Function(PlanRig rig)>[
        (rig) => rig.canvas.readOnly = true,
        (rig) => rig.canvas.leaveFocusView(rig.id),
      ]) {
        final rig = _asked();
        // As the view does at once.
        rig.canvas.addListener(rig.plan.leave);
        leave(rig);
        rig.canvas
          ..removeListener(rig.plan.leave)
          ..readOnly = false
          ..enterFocusView(rig.id);
        _expectNew(rig);
      }
    });

    test('the name is gone', () {
      final rig = _asked();
      rig.outside(planOf(walls: rectangle(1, 1, 4, 3)));
      rig.plan.load(rig.saved);
      expect(rig.plan.notice?.text, isNot(_prompt));
      rig.click(3, 2);
      expect(rig.plan.text?.target, isA<NewRoomName>());
    });
  });

  test('It waits, and says so, after a press that names no room', () {
    final rig = _asked();
    rig.click(3, 2, buttons: kSecondaryButton);
    expect(rig.plan.notice!.text, _prompt);
    rig.click(7, 5.5);
    expect(rig.plan.notice!.isProblem, isTrue);
    rig.plan.closeNotice();
    expect(rig.plan.notice!.text, _prompt);
    rig.click(3, 2);
    expect((rig.plan.notice, rig.plan.text), (null, null));
    expect(rig.saved.rooms.single.face.toSet(), {'s', 'e', 'n', 'w'});
    expect(rig.said.where((words) => words == _prompt), hasLength(1));
  });

  testWidgets('The button of the notice ends it, and the notice goes with a name that is put', (t) async {
    for (final closes in [true, false]) {
      final w = PlanWorld(t, _data);
      await w.pump();
      await w.enter();
      w.plan.assignRoom('r');
      await w.settle();
      expect(find.text(_prompt), findsOneWidget);
      if (closes) {
        await t.tap(find.byKey(planNoticeCloseKey));
        await w.settle();
        expect(find.byKey(planNoticeKey), findsNothing);
      }
      await w.click(w.place(const PlanPoint(3, 2)));
      expect(find.byKey(planNoticeKey), findsNothing);
      expect(find.byKey(planTextKey), closes ? findsOneWidget : findsNothing);
      expect(w.saved.rooms.single.face.length, closes ? 1 : 4);
      w.plan.dropText();
      await w.settle();
    }
  });
}
