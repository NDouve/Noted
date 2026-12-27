// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What becomes of a move of the tracing image, of a length that is asked for to
// scale it, and of one that is typed, when something else happens: each row of
// the event table for each of the three.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_preview.dart';

import 'fake_store.dart';
import 'plan_image_support.dart';
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

/// What is under way.
enum _Open { move, line, number }

typedef _Event = Future<void> Function(PlanWorld w, TestGesture press);

void main() {
  late Directory cache;
  late PageFolderFakeStore store;
  setUp(() {
    cache = Directory.systemTemp.createTempSync('noted_plan_cache');
    store = PageFolderFakeStore(cache: cache);
  });
  tearDown(() => cache.deleteSync(recursive: true));

  final bytes = pngOf(40, 30);
  PlanData plan({double left = 0}) => planOf(
    walls: rectangle(left, 0, 4, 3),
    more: {'image': tracingOf(bytes)},
  );

  // The event, and whether the start of a line, and what is typed, stay.
  final events = <(String, _Event, bool)>[
    ('Escape', (w, press) => w.key(LogicalKeyboardKey.escape), false),
    ('leaving Focus view', (w, press) async => w.c.leaveFocusView(), false),
    ('another page', (w, press) => w.t.pumpWidget(const SizedBox()), false),
    ('undo', (w, press) async => w.plan.undo(), false),
    ('an outside change', (w, press) async => w.outside(plan(left: 1)), false),
    (
      'the box deleted by sync',
      (w, press) async => w.c.applyExternal(w.c.page.removeNode(w.id), save: false),
      false,
    ),
    ('the module off', (w, press) async => w.c.disallowedTypes = {PlanCodec.id}, false),
    ('a page that turns read-only', (w, press) async => w.c.readOnly = true, false),
    (
      'a second finger',
      (w, press) async {
        final second = await w.t.startGesture(w.middle + const Offset(-90, 60), pointer: 91);
        await second.moveBy(const Offset(-30, 20));
        await second.up();
      },
      true,
    ),
    ('a cancelled pointer', (w, press) => press.cancel(), true),
    (
      'the app losing the focus',
      (w, press) async {
        w.t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        addTearDown(() => w.t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      },
      true,
    ),
  ];

  for (final (name, event, isKept) in events) {
    for (final open in _Open.values) {
      final what = switch (open) {
        _Open.move => 'a move of the image',
        _Open.line => 'the line to scale it by',
        _Open.number => 'its typed length',
      };
      final stays = isKept && open != _Open.move;
      // What is typed is written before another device's change or the end of
      // editing takes it away (0020).
      final writes =
          open == _Open.number &&
          const {
            'an outside change',
            'the box deleted by sync',
            'the module off',
            'a page that turns read-only',
          }.contains(name);
      testWidgets('$name ${stays
          ? 'keeps'
          : writes
          ? 'writes'
          : 'drops'} $what', (t) async {
        store.folder[fileNameOf(bytes)] = bytes;
        final w = PlanWorld(t, plan(), store: store);
        await w.pump(field: false);
        await w.enter();
        await loadFiles(t);
        // The step that undo goes back by.
        w.plan.setImage(locked: true);
        w.plan.setImage(locked: false);
        final before = w.c.page;

        final TestGesture press;
        switch (open) {
          case _Open.move:
            w.plan.setTool(PlanTool.moveImage);
            press = await t.startGesture(w.place(const PlanPoint(2, 2)), pointer: 90);
            await press.moveBy(const Offset(60, 20));
            await press.moveBy(const Offset(20, 20));
            await w.settle();
            expect(w.plan.input.preview, isA<ImagePreview>());
          case _Open.line:
            w.plan.askScale(ofImage: true);
            await w.settle();
            await w.click(w.place(const PlanPoint(1, 1)));
            press = await t.startGesture(w.place(const PlanPoint(2, 2)), pointer: 90);
            await press.moveBy(const Offset(40, 0));
            await w.settle();
            expect((w.plan.input.awaitsScale, w.plan.scalesImage), (true, true));
            expect(w.plan.input.preview, isA<LinePreview>());
          case _Open.number:
            w.plan
              ..select(['s'])
              ..askScale(ofImage: true);
            await w.settle();
            await t.enterText(find.byKey(planFieldKey('scale')), '8');
            await w.settle();
            expect(w.plan.text!.target, isA<ScaleLength>());
            press = await t.startGesture(w.place(const PlanPoint(2, 2)), pointer: 90);
            await w.settle();
        }

        final edited = w.plan, input = edited.input;
        await event(w, press);
        await w.settle();
        expect((input.awaitsScale, input.isAnchored), (stays && open == _Open.line, stays && open == _Open.line));
        expect(edited.text?.controller.text, stays && open == _Open.number ? '8' : null);
        if (open == _Open.move) expect(input.preview, isNull);
        if (writes) {
          await press.up();
          await w.settle();
          expect(w.saved.image!.metersPerPixel, isNot(plan().image!.metersPerPixel));
          expect(w.record!.conflicts, hasLength(name == 'an outside change' || name == 'the box deleted by sync' ? 1 : 0));
          expect(t.takeException(), isNull);
          return;
        }
        switch (name) {
          case 'undo':
            expect(w.saved.image!.isLocked, isTrue, reason: 'the last step is undone');
          case 'an outside change':
            expect(w.saved, plan(left: 1));
            expect(edited.notice!.text, 'The plan changed, so what you were drawing was dropped.');
          case 'the box deleted by sync':
            expect(w.record, isNull);
          default:
            expect(w.c.page, same(before), reason: 'nothing is written');
        }

        // The end of the press writes nothing either.
        if (name != 'a cancelled pointer') await press.up();
        await w.settle();
        if (w.record != null) expect(w.saved.image!.at, plan().image!.at);
        expect(t.takeException(), isNull);
        if (!stays) return;

        // It goes on from there.
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await w.settle();
        if (open == _Open.line) {
          await w.click(w.place(const PlanPoint(3, 1)));
          expect(t.widget<TextField>(find.byKey(planFieldKey('scale'))).focusNode!.hasFocus, isTrue);
          await t.enterText(find.byKey(planFieldKey('scale')), '4 m');
        }
        await t.testTextInput.receiveAction(TextInputAction.done);
        await w.settle();
        expect(w.saved.image!.metersPerPixel, closeTo(plan().image!.metersPerPixel * 2, 1e-3));
        expect(w.saved.json['walls'], plan().json['walls']);
      });
    }
  }
}
