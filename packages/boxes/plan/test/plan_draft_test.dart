// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'plan_test_support.dart';
import 'plan_ui_support.dart';

// What is typed in a field of the plan and not submitted yet is a change of the
// plan it was typed in: when another version comes, both land, or the box holds
// the other one (0020, 0051).

final PlanData _plan = planOf(
  walls: [
    ...rectangle(1, 1, 4, 3),
    ...rectangle(6, 1, 2, 2, prefix: 'b'),
  ],
  openings: [door('d', 's', 1, 0.9)],
  rooms: [
    room('r', 'Office', ['s', 'e', 'n', 'w'], 3, 2),
  ],
  symbols: [symbol('chair', 'chair', 'furniture', 2, 2.5), symbol('lamp', 'light', 'electrical', 4, 3)],
  pins: [pin('p', 2, 3)],
  more: {'image': tracing()},
);

PlanData _after(PlanData data, PlanOutcome Function(PlanCommands commands) change) =>
    changed(data, change(edit(data))).data;

/// A field of the plan: how it is opened, what is typed in it, and what another
/// device does with what it is for.
final class _Field {
  const _Field(
    this.name,
    this.typed,
    this.wrong, {
    this.select = const [],
    this.key,
    this.open,
    required this.has,
    required this.clash,
    required this.gone,
  });

  final String name;
  final String typed;

  /// What it refuses.
  final String wrong;

  final List<String> select;

  /// In the panel; null for the one over the drawing.
  final String? key;
  final void Function(ActivePlan plan)? open;

  /// Whether a plan has what was typed.
  final bool Function(PlanData data) has;

  final PlanOutcome Function(PlanCommands commands) clash;
  final PlanOutcome Function(PlanCommands commands) gone;

  bool get isNumber => wrong == 'long';

  Finder get finder => find.byKey(key == null ? planTextKey : planFieldKey(key!));
}

final String _tooLong = 'a' * 101;

PlanWall _wall(PlanData data, String id) => data[id]! as PlanWall;
PlanSymbol _symbol(PlanData data, String id) => data[id]! as PlanSymbol;
bool _isNear(double? a, double b) => a != null && (a - b).abs() < 1e-6;

void _editOver(ActivePlan plan) => expect(plan.editSelection(), isTrue);
void _toPlanTab(ActivePlan plan) => plan.showDetailsTab(PlanDetailsTab.plan);

final List<_Field> _fields = [
  for (final over in [false, true]) ...[
    _Field(
      'a room\'s name${over ? ' over the drawing' : ''}',
      'Library',
      _tooLong,
      select: ['r'],
      key: over ? null : 'name',
      open: over ? _editOver : null,
      has: (data) => (data['r'] as PlanRoom?)?.name == 'Library',
      clash: (c) => c.renameRoom('r', 'Studio'),
      gone: (c) => c.delete(['r']),
    ),
    _Field(
      'a symbol\'s label${over ? ' over the drawing' : ''}',
      'Armchair',
      _tooLong,
      select: ['chair'],
      key: over ? null : 'label',
      open: over ? _editOver : null,
      has: (data) => (data['chair'] as PlanSymbol?)?.label == 'Armchair',
      clash: (c) => c.changeSymbol('chair', label: 'Stool'),
      gone: (c) => c.delete(['chair']),
    ),
    _Field(
      'a wall\'s length${over ? ' over the drawing' : ''}',
      '5',
      'long',
      select: ['s'],
      key: over ? null : 'length',
      open: over ? _editOver : null,
      has: (data) => _isNear((data['s'] as PlanWall?)?.length, 5),
      clash: (c) => c.setWallLength('s', 3.5),
      gone: (c) => c.delete(['s']),
    ),
  ],
  _Field(
    'the name of a new room',
    'Pantry',
    _tooLong,
    open: (plan) => plan.nameRoomAt(const PlanPoint(7, 2)),
    has: (data) => data.rooms.any((room) => room.name == 'Pantry'),
    clash: (c) => c.nameRoom(const PlanPoint(7, 2), 'Store'),
    gone: (c) => c.delete(['be']),
  ),
  _Field(
    'a symbol\'s place',
    '3',
    'long',
    select: ['chair'],
    key: 'x',
    has: (data) => _isNear((data['chair'] as PlanSymbol?)?.at.x, 3),
    clash: (c) => c.move(['chair'], 0.5, 0),
    gone: (c) => c.delete(['chair']),
  ),
  _Field(
    'a symbol\'s width',
    '0.7',
    'long',
    select: ['chair'],
    key: 'width',
    has: (data) => _isNear((data['chair'] as PlanSymbol?)?.width, 0.7),
    clash: (c) => c.changeSymbol('chair', width: 0.9),
    gone: (c) => c.delete(['chair']),
  ),
  _Field(
    'a symbol\'s angle',
    '30',
    'long',
    select: ['chair'],
    key: 'angle',
    has: (data) => _isNear((data['chair'] as PlanSymbol?)?.angle, 30),
    clash: (c) => c.rotate(['chair'], 45),
    gone: (c) => c.delete(['chair']),
  ),
  _Field(
    'a door\'s place on its wall',
    '2',
    'long',
    select: ['d'],
    key: 'offset',
    has: (data) => _isNear((data['d'] as PlanOpening?)?.offset, 2),
    clash: (c) => c.changeOpening('d', offset: 1.5),
    gone: (c) => c.delete(['d']),
  ),
  _Field(
    'a pin\'s place',
    '2.4',
    'long',
    select: ['p'],
    key: 'x',
    has: (data) => _isNear((data['p'] as PlanPin?)?.at.x, 2.4),
    clash: (c) => c.move(['p'], 1, 0),
    gone: (c) => c.delete(['p']),
  ),
  _Field(
    'how far the selection moves',
    '0.4',
    'long',
    select: ['chair', 'lamp'],
    key: 'right',
    has: (data) =>
        _isNear((data['chair'] as PlanSymbol?)?.at.x, 2.4) && _isNear((data['lamp'] as PlanSymbol?)?.at.x, 4.4),
    clash: (c) => c.move(['chair'], 0, 0.2),
    gone: (c) => c.delete(['lamp']),
  ),
  _Field(
    'the image\'s place',
    '1',
    'long',
    key: 'image-x',
    open: _toPlanTab,
    has: (data) => _isNear(data.image?.at.x, 1),
    clash: (c) => c.changeImage(at: const PlanPoint(2, 3)),
    gone: (c) => c.removeImage(),
  ),
  _Field(
    'the image\'s opacity',
    '40',
    'long',
    key: 'image-opacity',
    open: _toPlanTab,
    has: (data) => _isNear(data.image?.opacity, 0.4),
    clash: (c) => c.showImage(opacity: 0.2),
    gone: (c) => c.removeImage(),
  ),
  _Field(
    'the scale',
    '8',
    'long',
    select: ['s'],
    key: 'scale',
    open: _toPlanTab,
    has: (data) => _isNear((data['s'] as PlanWall?)?.length, 8),
    clash: (c) => c.setScale(const PlanPoint(1, 1), const PlanPoint(5, 1), 2),
    gone: (c) => c.delete(['s']),
  ),
  _Field(
    'the image\'s scale',
    '8',
    'long',
    select: ['s'],
    key: 'scale',
    open: (plan) {
      _toPlanTab(plan);
      plan.scalesImage = true;
    },
    has: (data) => _isNear(data.image?.metersPerPixel, 0.02),
    clash: (c) => c.scaleImage(const PlanPoint(1, 1), const PlanPoint(5, 1), 2),
    gone: (c) => c.removeImage(),
  ),
];

/// The page with [field] open, and [text] or what it takes typed in it.
Future<PlanWorld> _typed(WidgetTester t, _Field field, {String? text}) async {
  final w = PlanWorld(t, _plan, details: field.key != null);
  await w.pump(window: const Size(1200, 1600));
  await w.enter();
  w.plan.select(field.select);
  await w.settle();
  field.open?.call(w.plan);
  await w.settle();
  await t.ensureVisible(field.finder);
  await t.enterText(field.finder, field.typed);
  // The fields take no name that the plan refuses: this stands for any refusal.
  if (text != null) w.plan.text!.controller.text = text;
  await w.settle();
  expect(w.saved, _plan, reason: 'nothing is written before it is submitted');
  expect(w.plan.text!.controller.text, text ?? field.typed);
  return w;
}

Future<void> _enter(PlanWorld w) async {
  await w.t.testTextInput.receiveAction(TextInputAction.done);
  await w.settle();
}

String _shown(PlanWorld w, _Field field) => w.t.widget<TextField>(field.finder).controller!.text;

/// The other version that the box holds.
PlanData _other(PlanWorld w) {
  final node = readNode(w.record!.conflicts.single.node!, fallbackId: w.id) as BoxRecord;
  return const PlanCodec().decode(node.data!.decode(), 1);
}

/// The box has what was typed, and [theirs] beside it.
void _expectBoth(PlanWorld w, _Field field, PlanData theirs) {
  expect(field.has(w.saved), isTrue, reason: 'what was typed is there');
  expect(_other(w), theirs, reason: 'the other version is held whole');
  expect(w.plan.data, w.saved);
  expect(w.plan.text, isNull);
  expect(w.plan.notice!.text, 'The plan changed elsewhere too. Both versions are kept.');
}

/// What is typed in the boxes that came to the page since.
List<String> _kept(PlanWorld w) => [
  for (final node in w.c.page.nodes)
    if (node is BoxRecord && node.id != w.id)
      for (final symbol in const PlanCodec().decode(node.data!.decode(), 1).symbols) symbol.label,
];

void main() {
  for (final field in _fields) {
    group('${field.name}, typed and not submitted:', () {
      test('the changes are what the cases need', () {
        expect(field.has(_plan), isFalse);
        expect(field.has(_after(_plan, field.clash)), isFalse);
        expect(field.has(_after(_plan, field.gone)), isFalse);
      });

      for (final (what, change) in [('is changed', field.clash), ('is deleted', field.gone)]) {
        testWidgets('what it is for $what elsewhere: both versions are kept', (t) async {
          final w = await _typed(t, field);
          final theirs = _after(_plan, change);
          w.outside(theirs);
          await w.settle();
          _expectBoth(w, field, theirs);
          expect(t.takeException(), isNull);
        });

        testWidgets('what it is for $what elsewhere, and it is submitted before the next frame', (t) async {
          final w = await _typed(t, field);
          final theirs = _after(_plan, change);
          w.outside(theirs);
          expect(w.plan.commitText(), isTrue);
          _expectBoth(w, field, theirs);
          await w.settle();
          _expectBoth(w, field, theirs);
        });
      }

      testWidgets('something else is changed elsewhere: it stays open, and both land', (t) async {
        final w = await _typed(t, field);
        w.outside(_after(_plan, (c) => c.addPin(const PlanPoint(4.5, 1.5), pageLink)));
        await w.settle();
        expect(w.plan.text!.controller.text, field.typed);
        expect(_shown(w, field), field.typed);
        expect((w.saved.pins.length, w.plan.data.pins.length), (2, 2));
        await _enter(w);
        expect((field.has(w.saved), w.saved.pins.length, w.c.hasConflicts), (true, 2, false));
        expect(w.plan.text, isNull);
        w.c.undo();
        await w.settle();
        expect((field.has(w.saved), w.saved.pins.length, w.c.canUndo), (false, 2, false));
      });

      testWidgets('the box is deleted elsewhere: it stays, with it', (t) async {
        final w = await _typed(t, field);
        w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
        await w.settle();
        expect(field.has(w.saved), isTrue);
        expect(w.record!.conflicts.single.deleted, isTrue);
        expect(t.takeException(), isNull);
      });

      for (final (what, stop) in <(String, void Function(CanvasController))>[
        ('the page turns read-only', (c) => c.readOnly = true),
        ('the type is disallowed', (c) => c.disallowedTypes = const {PlanCodec.id}),
      ]) {
        testWidgets('$what: it is written first', (t) async {
          final w = await _typed(t, field);
          stop(w.c);
          await w.settle();
          expect(field.has(w.saved), isTrue);
          expect(t.takeException(), isNull);
        });

        testWidgets('$what with a refused text in it: it is said when the plan can be changed again', (t) async {
          final w = await _typed(t, field, text: field.wrong);
          stop(w.c);
          await w.settle();
          expect(w.saved, _plan);
          w.c
            ..readOnly = false
            ..disallowedTypes = const {}
            ..enterFocusView(w.id);
          await w.settle();
          expect(w.plan.notice!.text, 'This wasn\'t saved: ${field.wrong}');
          expect(t.takeException(), isNull);
        });
      }

      for (final what in ['a newer version of Noted saved', 'the steward sealed']) {
        testWidgets('$what the box: that isn\'t touched, and it is in a new box', (t) async {
          final w = await _typed(t, field);
          final old = w.record!;
          final BoxRecord next = what.startsWith('a newer')
              ? BoxRecord.create(
                  id: old.id,
                  typeId: old.typeId,
                  dataVersion: 2,
                  bounds: old.bounds,
                  data: RawJson.encode({'v': 2, 'more': 'x'}),
                  snapshotText: '',
                  rev: 'newer',
                )
              : old.withSeal(BoxSeal(rev: old.rev, at: 5, by: 'steward'));
          w.c.applyExternal(w.c.page.replaceNode(next), save: false);
          await w.settle();
          expect(w.record!.toRaw(), next.toRaw());
          expect(_kept(w), [field.typed]);
          expect(t.takeException(), isNull);
        });
      }

      testWidgets('a refused text stays open over a change of what it is for, until it is right', (t) async {
        final w = await _typed(t, field, text: field.wrong);
        final theirs = _after(_plan, field.clash);
        w.outside(theirs);
        await w.settle();
        expect((w.saved, _shown(w, field)), (theirs, field.wrong));
        expect(w.plan.text!.problem ?? w.plan.notice!.text, isNotEmpty, reason: 'it is said why');
        await t.enterText(field.finder, field.typed);
        await w.settle();
        await _enter(w);
        _expectBoth(w, field, theirs);
      });

      testWidgets('a refused text that is dropped gives way to the other version', (t) async {
        final w = await _typed(t, field, text: field.wrong);
        final theirs = _after(_plan, field.gone);
        w.outside(theirs);
        await w.settle();
        expect(_shown(w, field), field.wrong);
        w.plan.dropText();
        await w.settle();
        expect((w.saved, w.plan.data, w.plan.text), (theirs, theirs, null));
        expect(w.c.hasConflicts, isFalse);
      });

      testWidgets('a refused text is in a new box when the box is deleted elsewhere', (t) async {
        final w = await _typed(t, field, text: field.wrong);
        w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
        await w.settle();
        expect(w.record, isNull);
        expect(_kept(w).join(), field.wrong);
        expect(t.takeException(), isNull);
      });
    });
  }

  testWidgets('an open field with nothing typed shows the other version', (t) async {
    final field = _fields.firstWhere((field) => field.name == 'a room\'s name over the drawing');
    final w = PlanWorld(t, _plan);
    await w.pump();
    await w.enter();
    w.plan.select(['r']);
    _editOver(w.plan);
    await w.settle();
    w.outside(_after(_plan, field.clash));
    await w.settle();
    expect(_shown(w, field), 'Studio');
    w.outside(_after(_plan, field.gone));
    await w.settle();
    expect((w.plan.text, w.c.hasConflicts), (null, false));
  });

  testWidgets('a number of a plan whose units changed elsewhere is in the units it was typed in', (t) async {
    final field = _fields.firstWhere((field) => field.name == 'a wall\'s length');
    final w = await _typed(t, field);
    final theirs = _after(_plan, (c) => c.setUnits(PlanUnits.imperial));
    w.outside(theirs);
    await w.settle();
    _expectBoth(w, field, theirs);
  });

  testWidgets('a wall that moved elsewhere is turned where it is now', (t) async {
    final w = PlanWorld(t, planOf(walls: [wall('v', 1, 1, 3, 1)]), details: true);
    await w.pump(window: const Size(1200, 1600));
    await w.enter();
    w.plan.select(['v']);
    await w.settle();
    await t.enterText(find.byKey(planFieldKey('angle')), '90');
    w.outside(planOf(walls: [wall('v', 2, 2, 4, 2)]));
    await w.settle();
    await _enter(w);
    final v = _wall(w.saved, 'v');
    expectPoint(v.a, 2, 2);
    expectPoint(v.b, 2, 4);
    expect(w.c.hasConflicts, isFalse);
  });

  testWidgets('the label of a symbol that moved elsewhere goes on it there', (t) async {
    final field = _fields.firstWhere((field) => field.name == 'a symbol\'s label');
    final w = await _typed(t, field);
    w.outside(_after(_plan, (c) => c.move(['chair'], 0.5, 0)));
    await w.settle();
    await _enter(w);
    expect(_symbol(w.saved, 'chair').label, 'Armchair');
    expect(_symbol(w.saved, 'chair').at.x, closeTo(2.5, 1e-9));
    expect(w.c.hasConflicts, isFalse);
  });

  group('a page that is picked for a pin after the plan changed elsewhere', () {
    const page = garden;
    final link = notedPageLink(page.id);

    Future<PlanWorld> asking(WidgetTester t) async {
      final w = PlanWorld(t, _plan);
      await w.pump();
      await w.enter();
      w.plan.select(['p']);
      w.plan.changePage();
      await w.settle();
      expect(w.plan.input.isAskingPage, isTrue);
      return w;
    }

    testWidgets('is linked when that was something else', (t) async {
      final w = await asking(t);
      w.outside(_after(_plan, (c) => c.move(['p'], 1, 0)));
      await w.settle();
      await w.pages.pick(page);
      await w.settle();
      final pin = w.saved['p']! as PlanPin;
      expect((pin.href, pin.at.x, w.c.hasConflicts), (link, 3, false));
    });

    for (final (what, change) in <(String, PlanOutcome Function(PlanCommands))>[
      ('its page', (c) => c.changePin('p', href: notedPageLink('1' * 16))),
      ('it was deleted', (c) => c.delete(['p'])),
    ]) {
      testWidgets('is kept beside the other version when that was $what', (t) async {
        final w = await asking(t);
        final theirs = _after(_plan, change);
        w.outside(theirs);
        await w.settle();
        await w.pages.pick(page);
        await w.settle();
        expect((w.saved['p']! as PlanPin).href, link);
        expect(_other(w), theirs);
      });
    }

    testWidgets('goes on a new pin where it was put', (t) async {
      final w = PlanWorld(t, _plan);
      await w.pump();
      await w.enter();
      w.plan.setTool(PlanTool.pin);
      await w.click(w.place(const PlanPoint(4, 2)));
      expect(w.plan.input.isAskingPage, isTrue);
      w.outside(_after(_plan, (c) => c.delete(['lamp'])));
      await w.settle();
      await w.pages.pick(page);
      await w.settle();
      expect((w.saved.pins.length, w.saved['lamp'], w.c.hasConflicts), (2, null, false));
    });
  });
}
