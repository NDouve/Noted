// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_box_plan/src/ui/plan_overlay.dart';
import 'package:noted_box_plan/src/ui/plan_painter.dart';
import 'package:noted_canvas/noted_canvas.dart' show typedTextNoticeCount;
import 'package:noted_core/noted_core.dart' show BoxRecord, readNode;

import 'plan_rig.dart' show SpotPreview, furnished, hasWall;
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

const _touch = PointerDeviceKind.touch;

Future<PlanWorld> _open(WidgetTester t, [PlanData? data]) async {
  final w = PlanWorld(t, data ?? furnished);
  await w.pump();
  await w.enter();
  return w;
}

const Key _lostKey = ValueKey('typed-text-notice');

/// What is under way when an event comes.
enum _Open { drag, number, name, label }

Future<TestGesture?> _begin(PlanWorld w, _Open what) async {
  switch (what) {
    case _Open.drag:
      final mouse = await w.t.startGesture(w.place(const PlanPoint(2, 2.5)), kind: PointerDeviceKind.mouse);
      await mouse.moveTo(w.place(const PlanPoint(2.5, 3)));
      await mouse.moveTo(w.place(const PlanPoint(3, 3)));
      await w.settle();
      expect(w.plan.input.isBusy, isTrue);
      return mouse;
    case _Open.number:
      await w.key(LogicalKeyboardKey.keyW);
      await w.click(w.place(const PlanPoint(3, 2)));
      await w.key(LogicalKeyboardKey.digit2);
      expect(w.plan.input.isTyping, isTrue);
    case _Open.name:
      w.plan.setTool(PlanTool.room);
      await w.click(w.place(const PlanPoint(3, 3)));
      await w.settle();
      await w.t.enterText(find.byKey(planTextKey), 'Kitchen');
    case _Open.label:
      w.plan
        ..select(['chair'])
        ..editSelection();
      await w.settle();
      await w.t.enterText(find.byKey(planTextKey), 'Armchair');
  }
  return null;
}

String _labelOf(PlanData data) => (data['chair']! as PlanSymbol).label;
PlanPoint _placeOf(PlanData data) => (data['chair']! as PlanSymbol).at;

/// The plan with an edit before the event, which every event keeps.
Future<PlanWorld> _edited(WidgetTester t) async {
  final w = await _open(t);
  w.plan
    ..select(['lamp'])
    ..deleteSelection();
  await w.settle();
  return w;
}

void _keptEdit(PlanWorld w) => expect(w.saved['lamp'], isNull, reason: 'the edit before it is kept');

void main() {
  group('what an event does:', () {
    /// One row of the table: [event] with each thing under way. A name and a
    /// label are written when [writes].
    void row(
      String name,
      Future<void> Function(PlanWorld w) event, {
      required bool writes,
      bool keepsAnchor = false,
      bool keepsText = false,
      void Function(PlanWorld w)? after,
    }) {
      for (final what in _Open.values) {
        testWidgets('$name, with a ${what.name} open', (t) async {
          final w = await _edited(t);
          final mouse = await _begin(w, what);
          final plan = w.plan;
          await event(w);
          await w.settle();
          _keptEdit(w);
          switch (what) {
            case _Open.drag:
              expect(plan.input.preview, isNull);
              expect(_placeOf(w.saved), const PlanPoint(2, 2.5));
              await mouse!.moveBy(const Offset(9, 9));
              await mouse.up();
              await w.settle();
              expect(_placeOf(w.saved), const PlanPoint(2, 2.5), reason: 'its release is nothing');
            case _Open.number:
              expect(plan.input.isTyping, keepsAnchor);
              expect(w.saved.walls, hasLength(4));
            case _Open.name:
              expect(w.saved.rooms.map((room) => room.name), writes ? ['Kitchen'] : isEmpty);
              expect(plan.text != null, keepsText);
            case _Open.label:
              expect(_labelOf(w.saved), writes ? 'Armchair' : '');
              expect(plan.text != null, keepsText);
          }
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
          // Undo commits what is still open.
          expect(steps, (writes || keepsText) && (what == _Open.name || what == _Open.label) ? 2 : 1);
          await w.settle();
        });
      }
    }

    row(
      'Escape',
      (w) => w.key(LogicalKeyboardKey.escape),
      writes: false,
      after: (w) {
        expect(w.c.focusViewId, w.id, reason: 'it ends the innermost thing only');
      },
    );
    row(
      'leaving Focus view',
      (w) async => w.c.leaveFocusView(),
      writes: true,
      after: (w) => expect(find.byKey(planTextKey), findsNothing),
    );
    row('the host\'s commit before a page switch', (w) async {
      w.c.commitOpenEditors();
      w.c.leaveFocusView();
    }, writes: true);
    row('the page turning read-only', (w) async => w.c.readOnly = true, writes: true);
    row('the type disallowed', (w) async => w.c.disallowedTypes = {PlanCodec.id}, writes: true);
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
      keepsAnchor: true,
      keepsText: true,
    );
    row(
      'the app losing focus',
      (w) async {
        w.t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await w.settle();
        w.t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      },
      writes: false,
      keepsAnchor: true,
      keepsText: true,
    );

    for (final what in _Open.values) {
      testWidgets('undo, with a ${what.name} open', (t) async {
        final w = await _edited(t);
        final mouse = await _begin(w, what);
        w.plan.undo();
        await w.settle();
        await mouse?.up();
        await w.settle();
        final wrote = what == _Open.name || what == _Open.label;
        // A text is a step of its own, and that is what is undone.
        expect(w.saved['lamp'] == null, wrote);
        expect(w.saved.rooms, isEmpty);
        expect(_labelOf(w.saved), '');
        expect(_placeOf(w.saved), const PlanPoint(2, 2.5));
        expect(w.plan.text, isNull);
        expect(w.plan.input.isTyping, isFalse);
        expect(w.c.canRedo, isTrue);
        w.plan.redo();
        await w.settle();
        expect(w.saved.rooms, hasLength(what == _Open.name ? 1 : 0));
        expect(_labelOf(w.saved), what == _Open.label ? 'Armchair' : '');
      });

      testWidgets('an outside change, with a ${what.name} open', (t) async {
        final w = await _open(t);
        final mouse = await _begin(w, what);
        // The chair and the room are still there.
        final other = planOf(walls: rectangle(1, 1, 4, 3), symbols: [symbol('chair', 'chair', 'furniture', 4, 2)]);
        w.outside(other);
        await w.settle();
        await mouse?.up();
        await w.settle();
        expect(w.saved, other, reason: 'nothing of the old plan is written');
        expect(w.plan.data, other);
        final keeps = what == _Open.name || what == _Open.label;
        expect(w.plan.text != null, keeps);
        expect(w.plan.input.isTyping, isFalse);
        expect(find.byKey(planNoticeKey), keeps ? findsNothing : findsOneWidget);
        if (!keeps) return;
        await t.testTextInput.receiveAction(TextInputAction.done);
        await w.settle();
        expect(what == _Open.name ? w.saved.rooms.single.name : _labelOf(w.saved), isNotEmpty);
        expect(_placeOf(w.saved), const PlanPoint(4, 2));
      });

      if (what == _Open.label) {
        testWidgets('the same label changed elsewhere in the frame of Enter: both versions are kept', (t) async {
          final w = await _open(t);
          await _begin(w, what);
          final other = (PlanCommands(w.saved).changeSymbol('chair', label: 'Theirs') as PlanChanged).data;
          w.outside(other);
          await t.testTextInput.receiveAction(TextInputAction.done);
          await w.settle();
          expect(_labelOf(w.saved), 'Armchair');
          expect(w.record!.conflicts.single.node!.text, contains('Theirs'));
          w.plan.select(['chair']);
          expect(w.plan.textOf(const SymbolLabel('chair')), 'Armchair');
        });
      }

      testWidgets('an outside change that takes the item away, with a ${what.name} open', (t) async {
        final w = await _open(t);
        final mouse = await _begin(w, what);
        final other = planOf(walls: [wall('s', 1, 1, 5, 1)]);
        w.outside(other);
        await w.settle();
        await mouse?.up();
        await w.settle();
        // What is typed isn't lost (0020), and a drag is.
        final wrote = what == _Open.name || what == _Open.label;
        if (wrote) expect(what == _Open.name ? w.saved.rooms.single.name : _labelOf(w.saved), isNotEmpty);
        if (!wrote) expect(w.saved, other);
        expect(w.record!.conflicts, hasLength(wrote ? 1 : 0), reason: 'the other version is there');
        expect(w.plan.text, isNull);
        expect(find.byKey(planNoticeKey), findsOneWidget);
        if (!wrote) expect(w.plan.selection.isEmpty, isTrue);
      });

      if (what == _Open.name || what == _Open.label) {
        final typed = what == _Open.name ? 'Kitchen' : 'Armchair';
        for (final how in ['Enter', 'the host\'s commit', 'the box taken off the screen', 'a frame and the box taken off the screen']) {
          testWidgets('the item deleted elsewhere, then $how: the ${what.name} is kept, and so is the other version', (t) async {
            final w = await _open(t);
            await _begin(w, what);
            final other = planOf(walls: [wall('s', 1, 1, 5, 1)]);
            w.outside(other);
            switch (how) {
              case 'Enter':
                await t.testTextInput.receiveAction(TextInputAction.done);
              case 'the host\'s commit':
                w.c.commitOpenEditors();
              default:
                if (how.startsWith('a frame')) await w.settle();
                w.c.commitOpenEditors();
                w.c.leaveFocusView();
            }
            await w.settle();
            await t.pump(const Duration(minutes: 5));
            expect(what == _Open.name ? w.saved.rooms.single.name : _labelOf(w.saved), typed);
            expect(const PlanCodec().decode((readNode(w.record!.conflicts.single.node!, fallbackId: w.id) as BoxRecord).data!.decode(), 1), other);
            expect(find.byKey(_lostKey), findsNothing);
            expect(t.takeException(), isNull);
          });
        }

        testWidgets('its layer locked elsewhere, then the host\'s commit: the ${what.name} is kept, and so is the other version', (t) async {
          final w = await _open(t);
          await _begin(w, what);
          final layer = what == _Open.name ? PlanLayer.structure : PlanLayer.furniture;
          w.outside((PlanCommands(w.saved).setLayer(layer, locked: true) as PlanChanged).data);
          w.c.commitOpenEditors();
          await w.settle();
          await t.pump(const Duration(minutes: 5));
          expect(what == _Open.name ? w.saved.rooms.single.name : _labelOf(w.saved), typed);
          expect(w.record!.conflicts, hasLength(1));
        });

        testWidgets('refused when the host commits it: the ${what.name} is in a notice that stays, once', (t) async {
          final w = await _open(t);
          await _begin(w, what);
          String? copied;
          t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
            return null;
          });
          final long = '$typed ' * 60;
          // Typing stops at the limit.
          w.plan.text!.controller.text = long;
          final said = typedTextNoticeCount;
          w.c
            ..commitOpenEditors()
            ..commitOpenEditors();
          w.c.leaveFocusView();
          await w.settle();
          await t.pump(const Duration(minutes: 5));
          expect((find.byKey(_lostKey).evaluate().length, typedTextNoticeCount - said), (1, 1));
          await t.tap(find.text('Copy'));
          await t.pump();
          expect(copied, long);
        });
      }

      testWidgets('the box deleted by sync, with a ${what.name} open', (t) async {
        final w = await _open(t);
        final mouse = await _begin(w, what);
        w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
        await w.settle();
        await mouse?.up();
        await w.settle();
        // An edit beats a delete (0020), and a drag is none.
        final wrote = what == _Open.name || what == _Open.label;
        expect(w.record != null, wrote);
        if (wrote) expect(what == _Open.name ? w.saved.rooms.single.name : _labelOf(w.saved), isNotEmpty);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('Escape drops a number and keeps the line, then a drag and keeps the selection', (t) async {
      final w = await _open(t);
      await _begin(w, _Open.number);
      await w.key(LogicalKeyboardKey.escape);
      expect((w.plan.tool, w.plan.input.isAnchored), (PlanTool.wall, true));
      w.plan.setTool(PlanTool.select);
      final mouse = await _begin(w, _Open.drag);
      await w.key(LogicalKeyboardKey.escape);
      expect(w.plan.selection.selected, {'chair'});
      await mouse!.up();
    });

    testWidgets('leaving Focus view writes a name before anything else happens', (t) async {
      final w = await _open(t);
      await _begin(w, _Open.label);
      w.c.leaveFocusView();
      expect(_labelOf(w.saved), 'Armchair');
    });

    testWidgets('undo with nothing to undo drops a number too', (t) async {
      final w = await _open(t);
      await _begin(w, _Open.number);
      w.plan.undo();
      expect((w.plan.input.isAnchored, w.plan.input.isTyping), (false, false));
    });

    for (final what in [_Open.name, _Open.label]) {
      testWidgets('a pointer that is cancelled, with a ${what.name} open', (t) async {
        final w = await _open(t);
        await _begin(w, what);
        final text = w.plan.text;
        for (final kind in [PointerDeviceKind.mouse, _touch]) {
          final press = await t.startGesture(w.place(const PlanPoint(4.4, 1.5)), kind: kind);
          await press.moveBy(const Offset(40, 0));
          await press.moveBy(const Offset(40, 0));
          await press.cancel();
          await w.settle();
          expect(w.plan.text, same(text));
        }
        expect(w.saved, furnished);
        // One that isn't cancelled ends it.
        await t.dragFrom(w.place(const PlanPoint(4.4, 1.5)), const Offset(80, 0), kind: PointerDeviceKind.mouse);
        await w.settle();
        expect(w.plan.text, isNull);
        expect(what == _Open.name ? w.saved.rooms.single.name : _labelOf(w.saved), isNotEmpty);
        expect(w.plan.selection.selected, hasLength(what == _Open.name ? 0 : 1), reason: 'and is no marquee');
      });

      testWidgets('a pinch whose first finger moves, with a ${what.name} open', (t) async {
        final w = await _open(t);
        await _begin(w, what);
        final text = w.plan.text;
        final at = w.place(const PlanPoint(4.4, 1.5));
        final one = await t.startGesture(at, kind: _touch, pointer: 71);
        await one.moveBy(const Offset(30, 0));
        final two = await t.startGesture(at + const Offset(90, 0), kind: _touch, pointer: 72);
        await two.moveBy(const Offset(20, 0));
        await one.up();
        await two.up();
        await w.settle();
        expect(text, isNotNull);
        expect(w.plan.text, same(text));
        expect(w.saved, furnished);
      });
    }

    testWidgets('a pointer that is cancelled drops a drag', (t) async {
      final w = await _open(t);
      final mouse = await _begin(w, _Open.drag);
      await mouse!.cancel();
      await w.settle();
      expect(w.plan.input.preview, isNull);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('the view taken away with a name open writes it', (t) async {
      final w = await _open(t);
      await _begin(w, _Open.label);
      await t.pumpWidget(const SizedBox());
      await w.settle();
      expect(_labelOf(w.saved), 'Armchair');
      expect(t.takeException(), isNull);
    });

    testWidgets('a wall\'s length is dropped where a name is written', (t) async {
      final w = await _open(t);
      w.plan
        ..select(['w'])
        ..editSelection();
      await w.settle();
      await t.enterText(find.byKey(planTextKey), '9');
      w.c.leaveFocusView();
      await w.settle();
      expect(w.saved, furnished);
      expect(w.c.canUndo, isFalse);
    });
  });

  group('keys and focus', () {
    testWidgets('drawing with the mouse and real keys', (t) async {
      final w = await _open(t, PlanData.empty());
      await w.key(LogicalKeyboardKey.keyW);
      await w.click(w.place(const PlanPoint(0, 0)));
      await w.click(w.place(const PlanPoint(2, 0)));
      expect(hasWall(w.saved, 0, 0, 2, 0), isTrue);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await w.key(LogicalKeyboardKey.keyZ);
      expect(w.saved.walls, isEmpty);
      await w.key(LogicalKeyboardKey.keyY);
      expect(w.saved.walls, hasLength(1));
      await w.key(LogicalKeyboardKey.keyA);
      expect(w.plan.selection.selected, hasLength(1));
      await w.key(LogicalKeyboardKey.keyD);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(w.saved.walls, hasLength(2));
      await w.key(LogicalKeyboardKey.delete);
      expect(w.saved.walls, hasLength(1));
      expect(w.record, isNotNull);
    });

    testWidgets('Shift adds a click, and takes one away', (t) async {
      final w = await _open(t);
      await w.click(w.place(const PlanPoint(2, 2.5)));
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await w.click(w.place(const PlanPoint(4, 2.5)));
      expect(w.plan.selection.selected, {'chair', 'lamp'});
      await w.click(w.place(const PlanPoint(4, 2.5)));
      expect(w.plan.selection.selected, {'chair'});
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });

    testWidgets('Alt turns snapping off while it is held', (t) async {
      final w = await _open(t);
      await w.key(LogicalKeyboardKey.keyW);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(w.place(const PlanPoint(1.02, 1.01)));
      await w.settle();
      PlanSnapKind kind() => (w.plan.input.preview! as SpotPreview).at.kind;
      expect(kind(), PlanSnapKind.endpoint);
      await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      expect(kind(), PlanSnapKind.none);
      await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(kind(), PlanSnapKind.endpoint);
    });

    testWidgets('on macOS Cmd is the key, and Ctrl isn\'t', (t) async {
      final w = await _open(t);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await w.key(LogicalKeyboardKey.keyA);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(w.plan.selection.isEmpty, isTrue);
      await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await w.key(LogicalKeyboardKey.keyA);
      await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(w.plan.selection.selected, hasLength(7));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a field has the keyboard while it is open, and gives it back', (t) async {
      final w = await _open(t);
      await w.click(w.place(const PlanPoint(2, 2.5)));
      await w.key(LogicalKeyboardKey.enter);
      expect(w.hasFocus, isFalse);
      await w.key(LogicalKeyboardKey.keyW);
      await w.key(LogicalKeyboardKey.delete);
      expect(w.plan.tool, PlanTool.select);
      expect(w.saved['chair'], isNotNull);
      await t.enterText(find.byKey(planTextKey), 'Armchair');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(_labelOf(w.saved), 'Armchair');
      expect(find.byKey(planTextKey), findsNothing);
      expect(w.hasFocus, isTrue);
    });

    testWidgets('a field that was opened from elsewhere gives the keyboard to the plan', (t) async {
      final w = await _open(t);
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      w.plan
        ..select(['chair'])
        ..editSelection();
      await w.settle();
      await t.enterText(find.byKey(planTextKey), 'Armchair');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(w.hasFocus, isTrue);
    });

    testWidgets('keys in the text field of the app are its own', (t) async {
      final w = await _open(t);
      w.plan.select(['chair']);
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      await w.key(LogicalKeyboardKey.delete);
      await w.key(LogicalKeyboardKey.keyW);
      expect(w.saved['chair'], isNotNull);
      expect(w.plan.tool, PlanTool.select);
    });

    testWidgets('Escape and Tab are the input method\'s while it composes', (t) async {
      final w = await _open(t);
      for (final edit in [
        () => w.plan.select(['chair']),
        () => w.plan.select(['w']),
      ]) {
        edit();
        w.plan.editSelection();
        await w.settle();
        t.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'kana',
            selection: TextSelection.collapsed(offset: 4),
            composing: TextRange(start: 0, end: 4),
          ),
        );
        await w.settle();
        final text = w.plan.text!;
        for (final key in [LogicalKeyboardKey.escape, LogicalKeyboardKey.tab]) {
          expect(await t.sendKeyEvent(key), isFalse, reason: 'the platform gets it');
          await w.settle();
          expect(w.plan.text, same(text));
          expect(text.controller.text, 'kana');
          expect(w.c.focusViewId, w.id);
        }
        expect(w.saved, furnished);
        // Nothing is composed in an empty range.
        text.controller.value = const TextEditingValue(
          text: 'kana',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange.collapsed(4),
        );
        await w.key(LogicalKeyboardKey.escape);
        expect(w.plan.text, isNull);
      }
    });

    testWidgets('a pasted text is one line of what the plan can hold', (t) async {
      final w = await _open(t);
      w.plan
        ..select(['chair'])
        ..editSelection();
      await w.settle();
      // The 100th unit would be half of an emoji.
      await t.enterText(find.byKey(planTextKey), 'a\tb${'x' * 96}\u{1f600}tail');
      final text = w.plan.text!.controller.text;
      expect(text, 'a b${'x' * 96}');
      expect(w.plan.commitText(), isTrue);
      expect(_labelOf(w.saved), text);
    });

    testWidgets('a held arrow whose key-up goes elsewhere writes nothing', (t) async {
      final w = await _open(t);
      w.plan.select(['chair']);
      await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await w.settle();
      expect(w.c.canUndo, isFalse);
      expect(w.plan.input.preview, isNull);
    });
  });

  group('no key deletes the box', () {
    Future<void> press(PlanWorld w) async {
      for (final key in [LogicalKeyboardKey.delete, LogicalKeyboardKey.backspace]) {
        await w.key(key);
        expect(w.record, isNotNull);
      }
    }

    bool onCanvas() => FocusManager.instance.primaryFocus!.debugLabel == 'PageCanvas';

    for (final tool in [PlanTool.select, PlanTool.wall, PlanTool.room]) {
      for (final isBack in [false, true]) {
        testWidgets('out of the plan with ${isBack ? 'Shift+' : ''}Tab, ${tool.name}', (t) async {
          final w = await _open(t);
          w.plan.setTool(tool);
          final field = t.widget<EditableText>(
            find.descendant(of: find.byKey(outsideKey), matching: find.byType(EditableText)),
          );
          final fit = Focus.of(
            t.element(find.descendant(of: find.byKey(planFitButtonKey), matching: find.byType(Icon))),
          );
          var fields = 0, fits = 0, plans = 0;
          for (var i = 0; i < 26; i++) {
            if (isBack) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await w.key(LogicalKeyboardKey.tab);
            if (isBack) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
            expect(onCanvas(), isFalse);
            if (field.focusNode.hasPrimaryFocus) fields++;
            if (fit.hasPrimaryFocus) fits++;
            if (w.hasFocus) {
              plans++;
            } else {
              await press(w);
            }
          }
          expect((fields > 0, fits > 0, plans > 0), (true, true, true), reason: 'all are reached, round and round');
          w.plan.clearSelection();
          await press(w);
          expect(w.saved, furnished);
        });
      }
    }

    testWidgets('a focus that lands on the canvas, or on nothing, goes to the plan', (t) async {
      final w = await _open(t);
      w.canvas.currentState!.focusCanvas();
      await t.pump();
      expect(w.hasFocus, isTrue);
      await press(w);
      FocusManager.instance.primaryFocus!.unfocus();
      await w.settle();
      expect(w.hasFocus, isTrue);
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      FocusManager.instance.primaryFocus!.unfocus();
      await w.settle();
      expect(w.hasFocus, isTrue);
      // An open field keeps the keyboard.
      w.plan
        ..select(['chair'])
        ..editSelection();
      await w.settle();
      w.canvas.currentState!.focusCanvas();
      await w.settle();
      await t.sendKeyEvent(LogicalKeyboardKey.keyW);
      expect(w.hasFocus, isFalse);
      expect(onCanvas(), isFalse);
      expect(w.plan.text, isNotNull);
      expect(w.plan.tool, PlanTool.select);
    });

    testWidgets('a control that goes while it has the focus gives it to the plan', (t) async {
      final w = PlanWorld(t, furnished), shows = ValueNotifier(true);
      addTearDown(shows.dispose);
      final node = FocusNode();
      addTearDown(node.dispose);
      await w.pump(
        notices: [
          ValueListenableBuilder(
            valueListenable: shows,
            builder: (_, show, _) =>
                show ? TextButton(focusNode: node, onPressed: () {}, child: const Text('Beside')) : const SizedBox(),
          ),
        ],
      );
      await w.enter();
      // The app's notices are in the canvas's focus, so its Delete would hear
      // them.
      node.requestFocus();
      await w.settle();
      expect(node.hasPrimaryFocus, isTrue);
      await press(w);
      shows.value = false;
      await w.settle();
      expect(w.hasFocus, isTrue);
      await press(w);
    });

    testWidgets('after Focus view the canvas has its keys again', (t) async {
      final w = await _open(t);
      w.c.leaveFocusView();
      await w.settle();
      expect(onCanvas(), isTrue);
      expect(FocusManager.instance.primaryFocus!.skipTraversal, isFalse);
      await w.key(LogicalKeyboardKey.delete);
      expect(w.record, isNull);
    });

    testWidgets('nothing of it is left when the page is taken away', (t) async {
      final w = await _open(t);
      final canvas = FocusManager.instance.primaryFocus!.ancestors.firstWhere((node) => node.debugLabel == 'PageCanvas');
      expect(canvas.skipTraversal, isTrue);
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: TextField())));
      expect(canvas.skipTraversal, isFalse);
      await t.tap(find.byType(TextField));
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      expect(t.takeException(), isNull);
      expect(w.record, isNotNull);
    });
  });

  testWidgets('Shift and a click zoom out in the Zoom tool', (t) async {
    final w = await _open(t);
    w.plan.setTool(PlanTool.zoom);
    final at = w.place(const PlanPoint(2, 2)), before = w.viewport;
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await w.click(at);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(w.viewport.scale, closeTo(before.scale / 1.25, 1e-9));
    expect(w.place(const PlanPoint(2, 2)).dx, closeTo(at.dx, 1e-6));
    await w.click(at);
    expect(w.viewport.scale, closeTo(before.scale, 1e-9));
  });

  testWidgets('Ctrl and a click select for the menu on macOS, and draw nothing', (t) async {
    final w = await _open(t);
    Future<void> open(PlanPoint at) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await w.click(w.place(at));
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      // The canvas's own menu, which has the keyboard until it closes.
      expect(find.byKey(const ValueKey('context-menu')), findsOneWidget);
      await w.key(LogicalKeyboardKey.escape);
      expect(find.byKey(const ValueKey('context-menu')), findsNothing);
      expect(w.hasFocus, isTrue);
    }

    await open(const PlanPoint(2, 2.5));
    expect(w.plan.selection.selected, {'chair'});
    await open(const PlanPoint(4.4, 1.5));
    expect(w.plan.selection.selected, {'chair'}, reason: 'a plain click clears it');
    w.plan.setTool(PlanTool.wall);
    await open(const PlanPoint(4.4, 1.5));
    expect(w.plan.input.isAnchored, isFalse);
    await w.click(w.place(const PlanPoint(4.4, 1.5)));
    expect(w.plan.input.isAnchored, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  group('what the user is told', () {
    testWidgets('a notice shows, is announced once, and goes with its button', (t) async {
      final said = <String>[];
      final semantics = t.ensureSemantics();
      t.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, (
        dynamic message,
      ) async {
        final event = message as Map<Object?, Object?>;
        if (event['type'] == 'announce') said.add((event['data']! as Map<Object?, Object?>)['message']! as String);
      });
      addTearDown(
        () =>
            t.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, null),
      );
      final w = await _open(t);
      w.plan.setTool(PlanTool.door);
      await w.click(w.place(const PlanPoint(3, 2.5)));
      expect(find.text('A door goes on a wall.'), findsOneWidget);
      expect(said.where((words) => words == 'A door goes on a wall.'), hasLength(1));
      await t.tap(find.byKey(planNoticeCloseKey));
      await w.settle();
      expect(find.byKey(planNoticeKey), findsNothing);
      semantics.dispose();
    });

    testWidgets('the surface stays one node with a field and a notice beside it', (t) async {
      final semantics = t.ensureSemantics();
      final w = await _open(t);
      w.plan
        ..select(['chair'])
        ..editSelection()
        ..refuse('No.');
      await w.settle();
      final node = t.getSemantics(find.byKey(planSurfaceKey));
      expect(node.childrenCount, 0);
      expect(node.label, w.plan.scene.summary);
      semantics.dispose();
    });
  });

  group('the active plan', () {
    testWidgets('is there while the plan is edited, and tells what changes', (t) async {
      final w = PlanWorld(t, furnished);
      final active = w.module.active;
      var told = 0;
      active.addListener(() => told++);
      await w.pump();
      expect(active.plan, isNull);
      await w.enter();
      expect(active.plan, same(w.plan));
      told = 0;
      w.plan.setTool(PlanTool.wall);
      expect(told, greaterThan(0));
      w.c.leaveFocusView();
      await w.settle();
      expect(active.plan, isNull);
      w.c.enterFocusView(w.id);
      await w.settle();
      expect(active.plan!.tool, PlanTool.select);
      expect(t.takeException(), isNull);
    });

    testWidgets('a page that is read-only has none', (t) async {
      final w = PlanWorld(t, furnished);
      w.c.readOnly = true;
      await w.pump();
      await w.enter();
      expect(w.module.active.plan, isNull);
      await w.key(LogicalKeyboardKey.delete);
      expect(w.saved, furnished);
    });
  });

  testWidgets('a move of the pointer paints the overlay and not the plan', (t) async {
    final w = await _open(t);
    await w.key(LogicalKeyboardKey.keyW);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: w.place(const PlanPoint(3, 2)));
    await mouse.moveTo(w.place(const PlanPoint(3, 2.1)));
    await w.settle();
    final frame = w.state.frame;
    PlanPainter.pieces = -1;
    PlanOverlayPainter.paints = 0;
    for (var i = 0; i < 5; i++) {
      await mouse.moveBy(const Offset(7, 0));
      await t.pump();
    }
    expect(PlanPainter.pieces, -1);
    expect(PlanOverlayPainter.paints, 5);
    expect(w.state.frame, same(frame));
  });
}
