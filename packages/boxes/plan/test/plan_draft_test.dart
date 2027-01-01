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

// What is typed in a field of the plan and not submitted yet, when another
// version comes or the editing ends. A name or a label is a change of the plan it
// was typed in: both land, or the box holds the other one (0020, 0051). A number
// is written only when the user submits it.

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
  await _type(w, field, text: text);
  return w;
}

Future<void> _type(PlanWorld w, _Field field, {String? text}) async {
  final t = w.t;
  for (final data in [_plan, _after(_plan, field.clash), _after(_plan, field.gone)]) {
    expect(field.has(data), isFalse, reason: 'only typing gives the plan this');
  }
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

/// The number wasn't used, which is said, and the box has [theirs] alone.
void _expectUnused(PlanWorld w, String typed, PlanData theirs) {
  expect(w.saved, theirs, reason: 'nothing is written over it');
  expect((w.plan.text, w.c.hasConflicts), (null, false));
  expect(w.plan.notice!.text, 'The plan changed, so what you typed wasn\'t used: $typed');
}

/// What is typed in the boxes that came to the page since.
List<String> _kept(PlanWorld w) => [
  for (final node in w.c.page.nodes)
    if (node is BoxRecord && node.id != w.id)
      for (final symbol in const PlanCodec().decode(node.data!.decode(), 1).symbols) symbol.label,
];

void _otherChangeCase(_Field field) =>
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

void _numberCases(_Field field) {
  _otherChangeCase(field);

  for (final (what, change) in [('is changed', field.clash), ('is deleted', field.gone)]) {
    for (final (how, text) in [('', field.typed), (' with a refused text in it', field.wrong)]) {
      testWidgets('what it is for $what elsewhere$how: it ends, and that is said', (t) async {
        final w = await _typed(t, field, text: text);
        final theirs = _after(_plan, change);
        w.outside(theirs);
        await w.settle();
        _expectUnused(w, text, theirs);
        if (field.finder.evaluate().isNotEmpty) expect(_shown(w, field), isNot(text));
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('what it is for $what elsewhere, and it is submitted before the next frame', (t) async {
      final w = await _typed(t, field);
      final theirs = _after(_plan, change);
      w.outside(theirs);
      expect(w.plan.commitText(), isFalse);
      _expectUnused(w, field.typed, theirs);
      await w.settle();
      _expectUnused(w, field.typed, theirs);
    });
  }

  testWidgets('the box is deleted elsewhere: it goes', (t) async {
    final w = await _typed(t, field);
    w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
    await w.settle();
    expect(w.c.page.nodes, isEmpty);
    expect(t.takeException(), isNull);
  });

  for (final (what, stop) in <(String, void Function(CanvasController))>[
    ('the page is left', (c) => c.commitOpenEditors()),
    ('the page turns read-only', (c) => c.readOnly = true),
    ('the type is disallowed', (c) => c.disallowedTypes = const {PlanCodec.id}),
    ('Focus view is left', (c) => c.leaveFocusView()),
  ]) {
    testWidgets('$what: it isn\'t written', (t) async {
      final w = await _typed(t, field);
      stop(w.c);
      await w.settle();
      expect((w.saved, w.c.canUndo, w.c.page.nodes.length), (_plan, false, 1));
      expect(t.takeException(), isNull);
    });
  }

  for (final what in _unwritables) {
    testWidgets('$what the box: it isn\'t written anywhere', (t) async {
      final w = await _typed(t, field);
      final old = w.record!, next = _unwritable(old, what);
      w.c.applyExternal(w.c.page.replaceNode(next), save: false);
      await w.settle();
      expect(w.record!.toRaw(), next.toRaw());
      expect(_kept(w), isEmpty);
      // It is said when the plan can be changed again.
      w.c
        ..applyExternal(w.c.page.replaceNode(old), save: false)
        ..leaveFocusView();
      await w.settle();
      await w.enter();
      expect(w.plan.notice!.text, 'This wasn\'t saved: ${field.typed}');
      expect(w.saved, _plan);
      expect(t.takeException(), isNull);
    });
  }
}

/// Tells [onDecode] each time a plan is read.
final class _WatchedCodec extends BoxCodec<PlanData> {
  _WatchedCodec(this.onDecode);

  final void Function() onDecode;
  static const PlanCodec _plans = PlanCodec();

  @override
  String get typeId => _plans.typeId;
  @override
  int get dataVersion => _plans.dataVersion;
  @override
  BoxApiVersion get apiVersion => _plans.apiVersion;
  @override
  BoxSizing get sizing => _plans.sizing;
  @override
  PlanData create() => _plans.create();
  @override
  PlanData decode(Object? json, int storedVersion) {
    onDecode();
    return _plans.decode(json, storedVersion);
  }

  @override
  Object? encode(PlanData data) => _plans.encode(data);
  @override
  String snapshotText(PlanData data) => _plans.snapshotText(data);
  @override
  AiExposure aiExposure(PlanData data) => _plans.aiExposure(data);
}

const _unwritables = ['a newer version of Noted saved', 'the steward sealed', 'a mark (encrypted) is on', 'a mark (cipher) is on'];

BoxRecord _unwritable(BoxRecord old, String what) => switch (what) {
  'a newer version of Noted saved' => BoxRecord.create(
    id: old.id,
    typeId: old.typeId,
    dataVersion: 2,
    bounds: old.bounds,
    data: RawJson.encode({'v': 2, 'more': 'x'}),
    snapshotText: '',
    rev: 'newer',
  ),
  'the steward sealed' => old.withSeal(BoxSeal(rev: old.rev, at: 5, by: 'steward')),
  _ =>
    readNode(
          RawJson.trusted(
            old.toRaw().text.replaceFirst('"noted":{', '"noted":{"${what.contains('cipher') ? 'cipher' : 'encrypted'}":true,'),
          ),
          fallbackId: old.id,
        )
        as BoxRecord,
};

void main() {
  for (final field in _fields) {
    group('${field.name}, typed and not submitted:', () {

      if (field.isNumber) return _numberCases(field);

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

      _otherChangeCase(field);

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

      for (final what in _unwritables) {
        testWidgets('$what the box: what was typed and that version are both kept', (t) async {
          final w = await _typed(t, field);
          final next = _unwritable(w.record!, what);
          w.c.applyExternal(w.c.page.replaceNode(next), save: false);
          await w.settle();
          if (what.startsWith('a mark')) {
            // Nothing in the clear goes in it: a new box has it.
            expect(w.record!.toRaw(), next.toRaw());
            expect(_kept(w), [field.typed]);
            expect(t.takeException(), isNull);
            return;
          }
          // A sealed box stays as it is, with what was typed as the other version.
          final box = w.record!, other = box.conflicts.single.node!;
          final mine = next.isSealed ? readNode(other, fallbackId: w.id) as BoxRecord : box;
          expect(field.has(const PlanCodec().decode(mine.data!.decode(), 1)), isTrue);
          expect(next.isSealed ? box.withConflicts(const []).toRaw() : other, next.toRaw());
          expect(_kept(w), isEmpty);
          expect(t.takeException(), isNull);
        });

        testWidgets('$what the box, with a refused text in it: that isn\'t touched, and it isn\'t lost', (t) async {
          final w = await _typed(t, field, text: field.wrong);
          final next = _unwritable(w.record!, what);
          w.c.applyExternal(w.c.page.replaceNode(next), save: false);
          await w.settle();
          expect(w.record!.toRaw(), next.toRaw());
          // Beside a sealed box there is none in the clear: a notice has it.
          final isSealed = next.isSealed;
          expect(_kept(w).join(), isSealed ? '' : field.wrong);
          expect(find.byKey(const ValueKey('typed-text-notice')), isSealed ? findsOneWidget : findsNothing);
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

      for (final (how, text) in [('', field.typed), (' with a refused text in it', field.wrong)]) {
        for (final (what, delete) in <(String, void Function(CanvasController, String))>[
          ('deletes the box', (c, id) => c.delete(id)),
          ('undoes the box', (c, _) => c.undo()),
          ('deletes the box again with Redo', (c, _) => c.redo()),
        ]) {
          // Undo writes what it can first, and takes that back.
          if (text == field.typed && what == 'undoes the box') continue;
          testWidgets('the user $what$how: it goes, and no box comes', (t) async {
            final w = PlanWorld(t, _plan, details: field.key != null);
            final box = w.record!;
            w.c
              ..applyExternal(w.c.page.removeNode(w.id), save: false)
              ..insertBox(box);
            if (what.endsWith('Redo')) {
              w.c
                ..delete(w.id)
                ..undo();
            }
            await _type(w, field, text: text);
            delete(w.c, w.id);
            await w.settle();
            expect(w.c.page.nodes, isEmpty);
            expect(t.takeException(), isNull);
            if (what == 'deletes the box') {
              w.c.undo();
              await w.settle();
              // The delete wrote what could be written first, as a step of its
              // own.
              if (text == field.typed) {
                expect(w.saved, isNot(_plan));
                w.c.undo();
                await w.settle();
              }
              expect((w.c.page.nodes.length, w.saved), (1, _plan));
            }
          });
        }
      }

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

  for (final first in _fields.where((field) => !field.isNumber)) {
    testWidgets('after a deletion elsewhere that ${first.name} outlived, the user\'s own delete adds no box', (t) async {
      final w = await _typed(t, first);
      w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
      await w.settle();
      expect((first.has(w.saved), w.record!.conflicts.single.deleted), (true, true));
      if (!w.plan.isInFocus) {
        w.c.enterFocusView(w.id);
        await w.settle();
      }
      w.plan.select(['lamp']);
      expect(w.plan.editSelection(), isTrue);
      await w.settle();
      await t.enterText(find.byKey(planTextKey), 'Mine');
      w.c.delete(w.id);
      await w.settle();
      expect(w.c.page.nodes, isEmpty);
      expect(t.takeException(), isNull);
    });
  }

  group('a new room\'s name goes on the room it was begun in, never on another:', () {
    const inside = PlanPoint(7, 2);
    final divided = planOf(walls: [...rectangle(6, 1, 2, 2), wall('m', 7.5, 1, 7.5, 3)]);
    final beside = planOf(walls: [...rectangle(6, 1, 2, 2), ...rectangle(10, 1, 2, 2, prefix: 'c')]);
    PlanData moved(PlanData data, String prefix, double by) =>
        _after(data, (c) => c.move([for (final side in 'senw'.split('')) '$prefix$side'], by, 0));

    for (final (what, before, change, isThere) in <(String, PlanData, PlanData Function(PlanData), bool)>[
      (
        'it is split',
        _plan,
        (data) => _after(data, (c) => c.addWall(const PlanPoint(7.5, 1), const PlanPoint(7.5, 3))),
        false,
      ),
      ('it is one with the next', divided, (data) => _after(data, (c) => c.delete(['m'])), false),
      ('a wall of it is taken away', _plan, (data) => _after(data, (c) => c.delete(['be'])), false),
      ('it is named', _plan, (data) => _after(data, (c) => c.nameRoom(inside, 'Store')), false),
      (
        'a wall of it is moved past the point',
        _plan,
        (data) => _after(
          _after(data, (c) => c.moveWallEnd('bw', WallEnd.a, const PlanPoint(7.6, 3))),
          (c) => c.moveWallEnd('bw', WallEnd.b, const PlanPoint(7.6, 1)),
        ),
        true,
      ),
      ('it is moved', beside, (data) => moved(data, '', 8), true),
      ('another is where it was', beside, (data) => moved(moved(data, '', 20), 'c', -4), true),
    ]) {
      for (final isEarly in [false, true]) {
        testWidgets('$what${isEarly ? ', and it is submitted before the next frame' : ''}', (t) async {
          final theirs = change(before);
          final face = before.analysis.walls.faceAt(inside)!;
          final w = PlanWorld(t, before);
          await w.pump(window: const Size(1200, 1600));
          await w.enter();
          w.plan.nameRoomAt(inside);
          await w.settle();
          await t.enterText(find.byKey(planTextKey), 'Pantry');
          w.outside(theirs);
          if (!isEarly) await w.settle();
          if (isThere) {
            if (!isEarly) {
              expect(w.plan.text!.controller.text, 'Pantry');
              final open = (w.plan.text!.target as NewRoomName).inside;
              expect(w.plan.scene.faceAt(open)!.key, face.key, reason: 'the field is over it');
            }
            expect(w.plan.commitText(), isTrue);
          } else if (isEarly) {
            w.plan.commitText();
          }
          await w.settle();
          final room = w.saved.rooms.singleWhere((room) => room.name == 'Pantry');
          expect(room.face, face.key);
          expect(w.saved.analysis.faceOfRoom[room.id]?.key, face.key);
          expect(w.c.hasConflicts, !isThere);
          if (!isThere) expect(_other(w), theirs);
          expect(w.plan.text, isNull);
          expect(t.takeException(), isNull);
        });
      }
    }
  });

  group('a number of the image stays open while it can be changed:', () {
    const typed = {'x': ('1', 1.0), 'y': ('1', 1.0), 'angle': ('30', 30.0), 'opacity': ('40', 0.4)};
    double? valueOf(PlanData data, String name) => switch (name) {
      'x' => data.image?.at.x,
      'y' => data.image?.at.y,
      'angle' => data.image?.angle,
      _ => data.image?.opacity,
    };

    // Whether the image is hidden and locked when the field is open, and what
    // becomes of it elsewhere.
    for (final (what, isHidden, isLocked, change) in <(String, bool, bool, PlanOutcome Function(PlanCommands))>[
      ('it is hidden', true, false, (c) => c.changeSymbol('lamp', label: 'Lit')),
      ('it is locked', false, true, (c) => c.changeSymbol('lamp', label: 'Lit')),
      ('it is hidden and locked', true, true, (c) => c.changeSymbol('lamp', label: 'Lit')),
      ('it is hidden elsewhere', false, false, (c) => c.showImage(visible: false)),
      ('it is locked elsewhere', false, false, (c) => c.showImage(locked: true)),
    ]) {
      for (final name in typed.keys) {
        // A locked one has no field for its place and its angle.
        if (isLocked && name != 'opacity') continue;
        final (text, value) = typed[name]!;
        final ends = what == 'it is locked elsewhere' && name != 'opacity';
        testWidgets('$name, $what${ends ? ': it ends' : ''}', (t) async {
          final before = isHidden || isLocked
              ? _after(_plan, (c) => c.showImage(visible: !isHidden, locked: isLocked))
              : _plan;
          final theirs = _after(before, change);
          final w = PlanWorld(t, before, details: true);
          await w.pump(window: const Size(1200, 1600));
          await w.enter();
          _toPlanTab(w.plan);
          await w.settle();
          final field = find.byKey(planFieldKey('image-$name'));
          await t.ensureVisible(field);
          await t.enterText(field, text);
          w.outside(theirs);
          await w.settle();
          if (ends) return _expectUnused(w, text, theirs);
          expect((w.saved, w.plan.text?.controller.text, w.plan.notice), (theirs, text, null));
          await _enter(w);
          expect(valueOf(w.saved, name), closeTo(value, 1e-6));
          final now = w.saved.image!, image = theirs.image!;
          expect((now.isVisible, now.isLocked), (image.isVisible, image.isLocked));
          expect(_symbol(w.saved, 'lamp').label, _symbol(theirs, 'lamp').label);
          expect((w.plan.text, w.c.hasConflicts), (null, false));
        });
      }
    }
  });

  group('a type that isn\'t available is never decoded:', () {
    for (final field in _fields) {
      for (final (how, text) in [('', field.typed), (' with a refused text in it', field.wrong)]) {
        for (final (what, stop) in <(String, void Function(CanvasController))>[
          ('disallowed on the page', (c) => c.disallowedTypes = const {PlanCodec.id}),
          (
            'switched off',
            (c) {
              c.modules.codecs.setEnabled(PlanCodec.id, false);
              c.leaveFocusView();
            },
          ),
        ]) {
          testWidgets('$what, with ${field.name} open$how', (t) async {
            late final CanvasController c;
            var decoded = 0;
            bool isOff() =>
                !c.modules.codecs.isEnabled(PlanCodec.id) || c.disallowedTypes.contains(PlanCodec.id);
            final w = PlanWorld(
              t,
              _plan,
              details: field.key != null,
              codec: _WatchedCodec(() {
                if (isOff()) decoded++;
              }),
            );
            c = w.c;
            await _type(w, field, text: text);
            stop(w.c);
            await w.settle();
            expect((isOff(), decoded), (true, 0));
            expect(t.takeException(), isNull);
          });
        }
      }
    }
  });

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

  // What it says is something else there.
  testWidgets('a number of a plan whose units changed elsewhere isn\'t used', (t) async {
    final field = _fields.firstWhere((field) => field.name == 'a wall\'s length');
    final w = await _typed(t, field);
    final theirs = _after(_plan, (c) => c.setUnits(PlanUnits.imperial));
    w.outside(theirs);
    await w.settle();
    _expectUnused(w, field.typed, theirs);
  });

  for (final (name, change, has) in <(String, PlanOutcome Function(PlanCommands), bool Function(PlanData))>[
    ('a wall\'s length', (c) => c.move(['s', 'e', 'n', 'w'], 0.1, 0.3), (data) => _isNear(_wall(data, 's').a.y, 1.3)),
    ('a symbol\'s place', (c) => c.changeSymbol('chair', label: 'Stool'), (data) => _symbol(data, 'chair').label == 'Stool'),
    ('a symbol\'s width', (c) => c.move(['chair'], 0.5, 0), (data) => _isNear(_symbol(data, 'chair').at.x, 2.5)),
    (
      'how far the selection moves',
      (c) => c.changeSymbol('lamp', label: 'Reading lamp'),
      (data) => _symbol(data, 'lamp').label == 'Reading lamp',
    ),
    ('the image\'s place', (c) => c.showImage(opacity: 0.2), (data) => _isNear(data.image!.opacity, 0.2)),
    ('the image\'s opacity', (c) => c.changeImage(at: const PlanPoint(2, 3)), (data) => _isNear(data.image!.at.x, 2)),
    ('the scale', (c) => c.changeSymbol('chair', label: 'Stool'), (data) => _symbol(data, 'chair').label == 'Stool'),
    (
      'the image\'s scale',
      (c) => c.changeSymbol('chair', label: 'Stool'),
      (data) => _symbol(data, 'chair').label == 'Stool',
    ),
  ]) {
    testWidgets('$name stays open when something else of the same item is changed elsewhere', (t) async {
      final field = _fields.firstWhere((field) => field.name == name);
      final w = await _typed(t, field);
      w.outside(_after(_plan, change));
      await w.settle();
      expect(_shown(w, field), field.typed);
      expect(w.plan.text, isNotNull);
      await _enter(w);
      expect((field.has(w.saved), has(w.saved), w.c.hasConflicts), (true, true, false));
    });
  }

  testWidgets('what is started before the next frame waits for a number that wasn\'t used', (t) async {
    final field = _fields.firstWhere((field) => field.name == 'a wall\'s length');
    final w = await _typed(t, field);
    final theirs = _after(_plan, field.clash);
    w.outside(theirs);
    expect(w.plan.setUnits(PlanUnits.imperial), isFalse);
    _expectUnused(w, field.typed, theirs);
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
