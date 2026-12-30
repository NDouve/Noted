// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_core/noted_core.dart' show BoxRecord, BoxSeal;

import 'plan_rig.dart' show furnished;
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

const _enter = LogicalKeyboardKey.enter, _escape = LogicalKeyboardKey.escape, _tab = LogicalKeyboardKey.tab;
const _backspace = LogicalKeyboardKey.backspace;
const _v = LogicalKeyboardKey.keyV, _w = LogicalKeyboardKey.keyW, _d = LogicalKeyboardKey.keyD;
const _four = LogicalKeyboardKey.digit4, _eight = LogicalKeyboardKey.digit8;

/// Two closed rooms beside each other, the first with a name.
final PlanData _twoRooms = planOf(
  walls: [...rectangle(0, 0, 3, 3), wall('s2', 3, 0, 6, 0), wall('e2', 6, 0, 6, 3), wall('n2', 6, 3, 3, 3)],
  rooms: [
    room('r', 'Office', ['s', 'e', 'n', 'w'], 1.5, 1.5),
  ],
);

Future<PlanWorld> _open(WidgetTester t, {PlanData? data, List<String> selected = const [], bool details = false}) async {
  final w = PlanWorld(t, data ?? furnished, details: details);
  await w.pump();
  await w.enter();
  w.plan.select(selected);
  await w.settle();
  return w;
}

/// Presses [keys] with no frame in between.
Future<void> _fast(WidgetTester t, List<LogicalKeyboardKey> keys) async {
  for (final key in keys) {
    await t.sendKeyEvent(key);
  }
}

EditableText _field(WidgetTester t, Key key) =>
    t.widget(find.descendant(of: find.byKey(key), matching: find.byType(EditableText)));

/// Expects the field with [key] to have the keyboard, and the caret after [text].
void _expectField(WidgetTester t, Key key, String text) {
  final field = _field(t, key);
  expect(field.focusNode.hasPrimaryFocus, isTrue);
  expect(field.controller.text, text);
  expect(field.controller.selection, TextSelection.collapsed(offset: text.length));
}

/// A plan with a line that was measured for the scale, up to the Enter that
/// asks for its length.
Future<PlanWorld> _measuring(WidgetTester t) async {
  final w = await _open(t);
  w.plan.askScale();
  await w.settle();
  await w.click(w.place(const PlanPoint(2, 2)));
  await w.key(LogicalKeyboardKey.arrowRight);
  await w.key(LogicalKeyboardKey.arrowRight);
  expect(w.plan.input.isAnchored, isTrue);
  return w;
}

/// The clipboard, while the test runs.
final class _Clipboard {
  _Clipboard(WidgetTester t, this.text) {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          await writeWait?.future;
          if (writeFails) throw PlatformException(code: 'Clipboard error');
          if (!ignores) text = (call.arguments as Map)['text'] as String?;
        case 'Clipboard.getData':
          reads++;
          await wait?.future;
          if (fails) throw PlatformException(code: 'Clipboard error');
          return {'text': text};
        case 'Clipboard.hasStrings':
          return {'value': text != null};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  String? text;
  bool fails = false, writeFails = false;

  /// Whether a write says that it is done and isn't, as Flutter's on macOS.
  bool ignores = false;
  int reads = 0;

  /// It answers a read when this is done.
  Completer<void>? wait;

  /// It answers a write when this is done.
  Completer<void>? writeWait;
}

void main() {
  final scaleKey = planFieldKey('scale');

  group('Before its field has the keyboard', () {
    testWidgets('a label takes what is typed, in order', (t) async {
      final w = await _open(t, selected: ['chair']);
      await _fast(t, [_enter, _v, _w, _backspace, _d]);
      expect((w.plan.tool, w.saved['chair']), (PlanTool.select, furnished['chair']));
      await w.settle();
      _expectField(t, planTextKey, 'vd');
      w.plan.commitText();
      expect((w.saved['chair']! as PlanSymbol).label, 'vd');
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Backspace and Delete leave the symbol', (t) async {
      final w = await _open(t, selected: ['chair']);
      await _fast(t, [_enter, _backspace, LogicalKeyboardKey.delete]);
      await w.settle();
      expect(w.saved['chair'], isNotNull);
      _expectField(t, planTextKey, '');
    });

    testWidgets('Enter and Tab write a label, and Escape drops it', (t) async {
      for (final (end, label) in [(_enter, 'v'), (_tab, 'v'), (_escape, '')]) {
        final w = await _open(t, selected: ['chair']);
        await _fast(t, [_enter, _v, end]);
        await w.settle();
        final reason = end.keyLabel;
        expect((w.saved['chair']! as PlanSymbol).label, label, reason: reason);
        expect((w.plan.text, w.plan.selection.selected.single, w.hasFocus), (null, 'chair', true), reason: reason);
      }
    });

    testWidgets('a key after the one that ends it is the drawing\'s', (t) async {
      final w = await _open(t, selected: ['chair']);
      await _fast(t, [_enter, _v, _enter, _w]);
      await w.settle();
      expect(((w.saved['chair']! as PlanSymbol).label, w.plan.tool), ('v', PlanTool.wall));
    });

    testWidgets('an Enter that is held opens it and doesn\'t end it', (t) async {
      final w = await _open(t, selected: ['chair']);
      await t.sendKeyDownEvent(_enter);
      await t.sendKeyRepeatEvent(_enter);
      await _fast(t, [_v]);
      await t.sendKeyUpEvent(_enter);
      await w.settle();
      _expectField(t, planTextKey, 'v');
    });

    testWidgets('no command and no arrow reaches the drawing', (t) async {
      final w = await _open(t, selected: ['chair']);
      final before = w.record;
      await _fast(t, [_enter, _v]);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await _fast(t, [LogicalKeyboardKey.keyZ, LogicalKeyboardKey.keyY, _d, LogicalKeyboardKey.keyA]);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _fast(t, [_w, LogicalKeyboardKey.arrowLeft, _d, LogicalKeyboardKey.space, LogicalKeyboardKey.end, _v]);
      await w.settle();
      expect((w.record, w.plan.selection.selected.single), (before, 'chair'));
      _expectField(t, planTextKey, 'd wv');
    });

    testWidgets('the name of a room takes what is typed, new or not', (t) async {
      final w = await _open(t, data: _twoRooms);
      await w.key(LogicalKeyboardKey.keyR);
      await w.key(_tab);
      await _fast(t, [_enter, _v, _d, _enter]);
      await w.settle();
      expect((w.saved.rooms.single.name, w.plan.tool), ('vd', PlanTool.room));
      w.plan.input.nextFace(isBack: false);
      w.plan.input.nextFace(isBack: false);
      await _fast(t, [_enter, _w, _w, _backspace]);
      await w.settle();
      _expectField(t, planTextKey, 'w');
      w.plan.commitText();
      expect(w.saved.rooms.map((room) => room.name), ['vd', 'w']);
    });

    testWidgets('a name that opens from another one takes what is typed', (t) async {
      final w = await _open(t, data: _twoRooms);
      await w.key(LogicalKeyboardKey.keyR);
      await w.click(w.place(const PlanPoint(1.5, 2)));
      expect(_field(t, planTextKey).controller.text, 'Office');
      await t.tapAt(w.place(const PlanPoint(4.5, 2)), kind: PointerDeviceKind.mouse);
      await _fast(t, [_v, _d]);
      await w.settle();
      _expectField(t, planTextKey, 'vd');
      w.plan.commitText();
      expect(w.saved.rooms.map((room) => room.name), ['Office', 'vd']);
    });

    testWidgets('a wall\'s length takes what is typed', (t) async {
      final w = await _open(t, selected: ['s']);
      await _fast(t, [_enter, _eight, _backspace, _four, LogicalKeyboardKey.period, _eight, _enter]);
      await w.settle();
      expect((w.saved['s']! as PlanWall).length, closeTo(4.8, 1e-9));
      expect((w.plan.text, w.hasFocus), (null, true));
    });

    testWidgets('a wall\'s length that is refused stays open', (t) async {
      final w = await _open(t, selected: ['s']);
      await _fast(t, [_enter, _v, _enter]);
      await w.settle();
      expect((w.saved['s'], w.plan.notice?.isProblem), (furnished['s'], true));
      _expectField(t, planTextKey, 'v');
    });

    testWidgets('a field that opens beside a button of the panel takes what is typed', (t) async {
      final w = await _open(t, selected: ['chair'], details: true);
      Focus.of(t.element(find.text('Items'))).requestFocus();
      await w.settle();
      expect(w.hasFocus, isFalse);
      w.plan.editSelection();
      await _fast(t, [_v, _w, _backspace]);
      await w.settle();
      expect(w.saved['chair'], isNotNull);
      _expectField(t, planTextKey, 'v');
    });
  });

  group('A command before the field has the keyboard', () {
    // The key of the platform's commands.
    LogicalKeyboardKey command() => switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => LogicalKeyboardKey.metaLeft,
      _ => LogicalKeyboardKey.controlLeft,
    };
    final furnishedLabel = planOf(
      symbols: [
        {...symbol('chair', 'chair', 'furniture', 1, 1), 'label': 'Old'},
      ],
    );

    Future<void> withCommand(WidgetTester t, List<LogicalKeyboardKey> keys, {bool shift = false}) async {
      await t.sendKeyDownEvent(command());
      if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _fast(t, keys);
      if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyUpEvent(command());
    }

    String label(PlanWorld w) => (w.saved['chair']! as PlanSymbol).label;

    testWidgets('pastes', (t) async {
      final clipboard = _Clipboard(t, 'Two\nlines');
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [_v]);
      await _fast(t, [_d, _enter]);
      await w.settle();
      expect((label(w), w.plan.text, w.hasFocus), ('Two linesd', null, true));
      expect(clipboard.text, 'Two\nlines');
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('copies and cuts what is selected', (t) async {
      final clipboard = _Clipboard(t, 'x');
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyC]);
      expect((clipboard.text, w.plan.text!.controller.text), ('Old', 'Old'));
      await _fast(t, [_w, _w]);
      await withCommand(t, [LogicalKeyboardKey.keyC, LogicalKeyboardKey.keyX]);
      expect((clipboard.text, w.plan.text!.controller.text), ('Old', 'ww'));
      await withCommand(t, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyX, _v, _v]);
      await w.settle();
      expect(clipboard.text, 'ww');
      _expectField(t, planTextKey, 'wwww');
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('that can\'t cut or copy leaves the text, and the Enter after it writes that', (t) async {
      for (final key in [LogicalKeyboardKey.keyX, LogicalKeyboardKey.keyC]) {
        final clipboard = _Clipboard(t, 'x')..writeFails = true;
        final w = await _open(t, data: furnishedLabel, selected: ['chair']);
        await _fast(t, [_enter, _v, _d]);
        await withCommand(t, [LogicalKeyboardKey.keyA, key]);
        await _fast(t, [_enter]);
        await w.settle();
        expect(t.takeException(), isNull, reason: key.keyLabel);
        expect((label(w), w.plan.text, clipboard.text), ('vd', null, 'x'), reason: key.keyLabel);
      }
    });

    testWidgets('cuts once the clipboard has the text, and the keys after it wait', (t) async {
      final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyX]);
      await _fast(t, [_d]);
      // The field has the keyboard by now.
      await w.settle();
      await _fast(t, [_enter, _w]);
      await w.settle();
      expect((w.plan.text?.controller.text, label(w), w.plan.tool), ('Old', 'Old', PlanTool.select));
      clipboard.writeWait!.complete();
      await w.settle();
      expect((clipboard.text, label(w), w.plan.tool, w.plan.text), ('Old', 'd', PlanTool.wall, null));
    });

    testWidgets('cuts nothing from a text that is another one by then', (t) async {
      final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyX]);
      w.plan.text!.controller.text = 'Newer';
      clipboard.writeWait!.complete();
      await w.settle();
      expect((clipboard.text, w.plan.text!.controller.text), ('Old', 'Newer'));
    });

    testWidgets('takes back what was typed, and nothing of the drawing', (t) async {
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      final before = w.record;
      await _fast(t, [_enter, _v, _w]);
      await withCommand(t, [LogicalKeyboardKey.keyZ]);
      expect(w.plan.text!.controller.text, 'Old');
      // There is nothing to bring back in a field that was only now opened.
      await withCommand(t, [LogicalKeyboardKey.keyZ], shift: true);
      await withCommand(t, [LogicalKeyboardKey.keyY]);
      await _fast(t, [_enter]);
      await w.settle();
      expect((w.record, w.plan.text), (before, null));
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('has the keys after it wait for a clipboard that is slow', (t) async {
      final clipboard = _Clipboard(t, 'New')..wait = Completer();
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [_v]);
      await _fast(t, [_d]);
      // The field has the keyboard by now.
      await w.settle();
      await _fast(t, [_enter, _w]);
      await w.settle();
      expect((label(w), w.plan.tool, w.plan.text != null), ('Old', PlanTool.select, true));
      clipboard.wait!.complete();
      await w.settle();
      expect((label(w), w.plan.tool, w.plan.text), ('Newd', PlanTool.wall, null));
    });

    testWidgets('has a command after its Enter wait for its turn on the drawing', (t) async {
      final clipboard = _Clipboard(t, 'New')..wait = Completer();
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [_v]);
      await _fast(t, [_enter]);
      await withCommand(t, [_d]);
      clipboard.wait!.complete();
      await w.settle();
      expect(w.saved.symbols.map((symbol) => symbol.label), ['New', 'New']);
      expect(w.plan.tool, PlanTool.select);
    });

    testWidgets('that pastes nothing holds no key back', (t) async {
      for (final text in [null, '']) {
        final clipboard = _Clipboard(t, text)..fails = text == null;
        final w = await _open(t, data: furnishedLabel, selected: ['chair']);
        await _fast(t, [_enter]);
        await withCommand(t, [_v]);
        await _fast(t, [_w, _enter]);
        await w.settle();
        expect((label(w), clipboard.text), ('w', text));
      }
    });

    testWidgets('leaves the drawing alone when its field is gone', (t) async {
      final clipboard = _Clipboard(t, 'New')..wait = Completer();
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [_v]);
      await w.settle();
      w.plan.dropText();
      await w.settle();
      clipboard.wait!.complete();
      await w.settle();
      expect((label(w), w.plan.text), ('Old', null));
      await w.key(_w);
      expect(w.plan.tool, PlanTool.wall);
    });

    // The chair's label is open and a paste in it waits for the clipboard, with
    // the keys after it. The field ends, and they end with it.
    final two = planOf(
      symbols: [
        {...symbol('chair', 'chair', 'furniture', 1, 1), 'label': 'Old'},
        {...symbol('lamp', 'light', 'electrical', 4, 3), 'label': 'Lit'},
      ],
    );
    final ends = <(String, Future<void> Function(PlanWorld), String?)>[
      ('a click on another symbol', (w) => w.click(w.place(const PlanPoint(4, 3))), null),
      (
        'another field that opens',
        (w) async {
          w.plan.select(['lamp']);
          expect(w.plan.editSelection(), isTrue);
        },
        'Lit',
      ),
      (
        'a change of it elsewhere',
        (w) async {
          w.outside(changed(two, edit(two).changeSymbol('chair', label: 'Stool')).data);
          await w.settle();
        },
        'Stool',
      ),
      ('its end', (w) async => w.plan.dropText(), null),
    ];
    for (final (how, end, shown) in ends) {
      for (final key in [
        _backspace,
        LogicalKeyboardKey.delete,
        _w,
        _enter,
        _escape,
        _tab,
        LogicalKeyboardKey.keyX,
      ]) {
        final isCut = key == LogicalKeyboardKey.keyX;
        // Escape ended the field before, and a name that is typed in stays its
        // own beside another device's.
        final open = how == 'a change of it elsewhere' && (key == _escape || key == _w) ? null : shown;
        testWidgets('does a waiting ${isCut ? 'Ctrl+X' : key.keyLabel} no more without its field: $how', (t) async {
          final clipboard = _Clipboard(t, 'New')..wait = Completer();
          final w = await _open(t, data: two, selected: ['chair']);
          await _fast(t, [_enter]);
          await withCommand(t, [_v]);
          isCut ? await withCommand(t, [key]) : await _fast(t, [key]);
          await end(w);
          final saved = w.saved, selected = w.plan.selection.selected.toList(), text = w.plan.text;
          expect(text?.controller.text, open);
          if (key == _w) expect(label(w), how == 'its end' ? 'Old' : 'Oldw');
          clipboard.wait!.complete();
          await w.settle();
          expect((w.saved, w.plan.tool, w.plan.text), (saved, PlanTool.select, text));
          expect(w.plan.selection.selected, selected);
          expect((text?.controller.text, clipboard.text), (open, 'New'));
        });
      }

      testWidgets('cuts nothing when its field is gone, nor does a waiting Enter: $how', (t) async {
        final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
        final w = await _open(t, data: two, selected: ['chair']);
        await _fast(t, [_enter]);
        final field = w.plan.text!.controller;
        await withCommand(t, [LogicalKeyboardKey.keyX]);
        expect(field.text, 'Old');
        await _fast(t, [_enter]);
        await end(w);
        final saved = w.saved, open = w.plan.text;
        clipboard.writeWait!.complete();
        await w.settle();
        expect((w.saved, w.plan.text, open?.controller.text, clipboard.text), (saved, open, shown, 'Old'));
      });

      testWidgets('holds back no key pressed after its field: $how', (t) async {
        final clipboard = _Clipboard(t, 'New')..wait = Completer();
        final w = await _open(t, data: two, selected: ['chair']);
        await _fast(t, [_enter]);
        await withCommand(t, [_v]);
        await _fast(t, [_backspace]);
        await end(w);
        await _fast(t, [shown == null ? _w : _escape]);
        final tool = shown == null ? PlanTool.wall : PlanTool.select;
        expect((w.plan.tool, w.plan.text), (tool, null));
        clipboard.wait!.complete();
        await w.settle();
        expect((w.plan.tool, w.plan.text, w.saved.symbols.length), (tool, null, 2));
      });
    }

    for (final (how, end, isLeft) in <(String, Future<void> Function(PlanWorld), bool)>[
      ('a click on the drawing', (w) => w.click(w.place(const PlanPoint(3.5, 1))), true),
      ('another field that opens', (w) async => w.plan.editSelection(), true),
      (
        'a change of the plan elsewhere',
        (w) async => w.outside(changed(furnished, edit(furnished).setUnits(PlanUnits.imperial)).data),
        false,
      ),
    ]) {
      final then = isLeft ? 'is submitted after the keys that wait' : 'ends with them';
      testWidgets('has the scale\'s field wait, which $then: $how', (t) async {
        final clipboard = _Clipboard(t, '5')..wait = Completer();
        final w = await _open(t, selected: ['s'], details: true);
        w.plan.askScale();
        await _fast(t, [_four]);
        await withCommand(t, [_v]);
        await _fast(t, [_eight, _enter]);
        await w.settle();
        expect(_field(t, scaleKey).controller.text, '4');
        await end(w);
        await w.settle();
        final saved = w.saved, open = w.plan.text, text = open?.controller.text;
        if (isLeft) expect((w.saved, text), (furnished, '4'));
        clipboard.wait!.complete();
        await w.settle();
        if (isLeft) {
          expect((w.saved.scaled, w.plan.text), (true, null));
          expect((w.saved['s']! as PlanWall).length, closeTo(458, 1e-6));
          return;
        }
        expect((w.saved, w.plan.text, open?.controller.text), (saved, open, text));
        for (final field in find.byKey(scaleKey).evaluate()) {
          expect((field.widget as TextField).controller!.text, '');
        }
      });
    }

    // A cut that waits, with "wd" typed after it. The field ends, and is written
    // with both: the clipboard can still refuse. Its answer changes nothing more.
    for (final (how, end, label) in <(String, Future<void> Function(PlanWorld), String)>[
      ('a click on another symbol', (w) => w.click(w.place(const PlanPoint(4, 3))), 'Oldwd'),
      ('another field that opens', (w) async => (w.plan..select(['lamp'])).editSelection(), 'Oldwd'),
      ('the page is saved', (w) async => w.c.commitOpenEditors(), 'Oldwd'),
      ('Focus view is left', (w) async => w.c.leaveFocusView(), 'Oldwd'),
      ('the page turns read-only', (w) async => w.c.readOnly = true, 'Oldwd'),
      ('the type is disallowed', (w) async => w.c.disallowedTypes = const {PlanCodec.id}, 'Oldwd'),
      ('Escape', (w) => w.key(_escape).then((_) => w.c.commitOpenEditors()), 'Old'),
    ]) {
      testWidgets('that waits to cut a label has what is typed after it written with that: $how', (t) async {
        final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
        final w = await _open(t, data: two, selected: ['chair']);
        await _fast(t, [_enter]);
        await withCommand(t, [LogicalKeyboardKey.keyX]);
        await _fast(t, [_w]);
        // The field has the keyboard by now.
        await w.settle();
        await _fast(t, [_d]);
        await end(w);
        await w.settle();
        PlanSymbol at(String id) => w.saved[id]! as PlanSymbol;
        expect((at('chair').label, at('lamp').label), (label, 'Lit'));
        // None when the type is off the page.
        ActivePlan? plan() => find.byType(PlanBoxView).evaluate().isEmpty ? null : w.state.plan;
        final record = w.record, open = plan()?.text;
        clipboard.writeWait!.complete();
        await w.settle();
        expect((w.record, plan()?.text, open?.controller.text), (record, open, open == null ? null : 'Lit'));
        expect((clipboard.text, plan()?.tool ?? PlanTool.select), ('Old', PlanTool.select));
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('that waits to cut a label has what is typed after it merged with another device\'s', (t) async {
      final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
      final w = await _open(t, data: two, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyX]);
      await _fast(t, [_w, _d]);
      w.outside(changed(two, edit(two).changeSymbol('chair', label: 'Stool')).data);
      await w.settle();
      clipboard.writeWait!.complete();
      await w.settle();
      expect(label(w), 'Oldwd');
      expect(w.record!.conflicts.single.node!.text, contains('Stool'));
    });

    testWidgets('that waits to cut a label has what is typed after it in a new box, when its own is sealed', (t) async {
      _Clipboard(t, 'x').writeWait = Completer();
      final w = await _open(t, data: two, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyX]);
      await _fast(t, [_w, _d]);
      final old = w.record!;
      w.c.applyExternal(
        w.c.page.replaceNode(old.withSeal(BoxSeal(rev: old.rev, at: 5, by: 'steward'))),
        save: false,
      );
      await w.settle();
      final other = w.c.page.nodes.whereType<BoxRecord>().singleWhere((box) => box.id != w.id);
      expect(w.module.codec.decode(other.data!.decode(), 1).symbols.single.label, 'Oldwd');
    });

    testWidgets('that waits to cut a room\'s name has what is typed after it written with that', (t) async {
      final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
      final w = await _open(t, data: _twoRooms, selected: ['r']);
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyX]);
      await _fast(t, [_w, _d]);
      w.c.commitOpenEditors();
      expect(w.saved.rooms.single.name, 'Officewd');
      clipboard.writeWait!.complete();
      await w.settle();
      expect((w.saved.rooms.single.name, w.plan.tool), ('Officewd', PlanTool.select));
    });

    testWidgets('that waits to cut a wall\'s length is submitted once the clipboard answered', (t) async {
      for (final (typed, length) in [
        ([_eight], 8.0),
        (<LogicalKeyboardKey>[], (furnished['s']! as PlanWall).length),
      ]) {
        final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
        final w = await _open(t, selected: ['s']);
        await _fast(t, [_enter, _four]);
        await withCommand(t, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyX]);
        await _fast(t, typed);
        await w.click(w.place(const PlanPoint(3.5, 1)));
        expect((w.saved, w.plan.text!.controller.text), (furnished, '4'));
        clipboard.writeWait!.complete();
        await w.settle();
        expect(((w.saved['s']! as PlanWall).length, w.plan.text?.controller.text), (length, null));
      }
    });

    testWidgets('that waits to cut a length for the scale is submitted once the clipboard answered', (t) async {
      for (final typed in [true, false]) {
        final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
        final w = await _open(t, selected: ['s'], details: true);
        w.plan.askScale();
        await _fast(t, [_eight]);
        await withCommand(t, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyX]);
        if (typed) await _fast(t, [_four]);
        await w.settle();
        await w.click(w.place(const PlanPoint(3.5, 1)));
        expect((w.saved, w.plan.text!.controller.text), (furnished, '8'));
        clipboard.writeWait!.complete();
        await w.settle();
        final length = (furnished['s']! as PlanWall).length;
        expect(((w.saved['s']! as PlanWall).length, w.saved.scaled), (typed ? 4.0 : length, typed));
        expect(w.plan.text, null);
      }
    });

    testWidgets('that waits to cut a length for the scale has the keys and the Enter after it wait', (t) async {
      for (final isInputMethod in [true, false]) {
        final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
        final w = await _open(t, selected: ['s'], details: true);
        w.plan.askScale();
        await _fast(t, [_eight]);
        await withCommand(t, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyX]);
        await _fast(t, [_four]);
        await w.settle();
        // The field has the keyboard now.
        expect(_field(t, scaleKey).focusNode.hasPrimaryFocus, isTrue);
        await _fast(t, [LogicalKeyboardKey.period, _eight]);
        isInputMethod ? await t.testTextInput.receiveAction(TextInputAction.done) : await _fast(t, [_enter]);
        await w.settle();
        expect((_field(t, scaleKey).controller.text, w.saved), ('8', furnished));
        clipboard.writeWait!.complete();
        await w.settle();
        expect((w.saved['s']! as PlanWall).length, closeTo(4.8, 1e-9));
        expect((w.plan.text, clipboard.text), (null, '8'));
      }
    });

    testWidgets('that waits to cut has what an input method types go in after the keys before it', (t) async {
      final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
      final w = await _open(t, selected: ['s'], details: true);
      w.plan.askScale();
      await _fast(t, [_eight]);
      await withCommand(t, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyX]);
      await _fast(t, [_four]);
      await w.settle();
      t.testTextInput.enterText('5');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect((_field(t, scaleKey).controller.text, w.saved), ('8', furnished));
      clipboard.writeWait!.complete();
      await w.settle();
      expect((w.saved['s']! as PlanWall).length, closeTo(45, 1e-9));
      expect(clipboard.text, '8');
    });

    testWidgets('that waits to cut a label has what an input method does wait too', (t) async {
      final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyX]);
      await _fast(t, [_w]);
      await w.settle();
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect((label(w), w.plan.text != null), ('Old', true));
      clipboard.writeWait!.complete();
      await w.settle();
      expect((label(w), w.plan.text), ('w', null));

      clipboard.writeWait = Completer();
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyX]);
      await _fast(t, [_d]);
      await w.settle();
      t.testTextInput.enterText('é');
      await w.settle();
      expect(_field(t, planTextKey).controller.text, 'w');
      clipboard.writeWait!.complete();
      await w.settle();
      _expectField(t, planTextKey, 'dé');
    });

    testWidgets('that cuts on macOS takes the text only when the clipboard has it', (t) async {
      for (final ignores in [true, false]) {
        final clipboard = _Clipboard(t, 'x')..ignores = ignores;
        final w = await _open(t, data: furnishedLabel, selected: ['chair']);
        await _fast(t, [_enter]);
        await withCommand(t, [LogicalKeyboardKey.keyX]);
        await w.settle();
        final field = w.plan.text!.controller;
        expect((field.text, clipboard.text, clipboard.reads), ignores ? ('Old', 'x', 1) : ('', 'Old', 1));
        if (ignores) expect(field.selection, const TextSelection(baseOffset: 0, extentOffset: 3));
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('that cuts elsewhere, or copies, reads nothing back', (t) async {
      final clipboard = _Clipboard(t, 'x');
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [LogicalKeyboardKey.keyC]);
      if (defaultTargetPlatform != TargetPlatform.macOS) await withCommand(t, [LogicalKeyboardKey.keyX]);
      await w.settle();
      expect((clipboard.text, clipboard.reads), ('Old', 0));
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('that can\'t cut a length for the scale leaves it open, whatever came after it', (t) async {
      _Clipboard(t, 'x').writeFails = true;
      final w = await _measuring(t);
      await _fast(t, [_enter, _eight]);
      await withCommand(t, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyX]);
      await _fast(t, [_enter]);
      await w.settle();
      expect(t.takeException(), isNull);
      expect((w.saved.scaled, w.plan.text!.controller.text), (false, '8'));
    });

    testWidgets('cuts a length for the scale, before the keys after it', (t) async {
      final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
      final w = await _measuring(t);
      await _fast(t, [_enter, _eight]);
      await withCommand(t, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyX]);
      await _fast(t, [_four]);
      await w.settle();
      expect(_field(t, scaleKey).controller.text, '8');
      clipboard.writeWait!.complete();
      await w.settle();
      _expectField(t, scaleKey, '4');
      expect((clipboard.text, w.saved.scaled), ('8', false));
    });

    testWidgets('pastes a length for the scale', (t) async {
      _Clipboard(t, '8');
      final w = await _measuring(t);
      await _fast(t, [_enter]);
      await withCommand(t, [_v]);
      await _fast(t, [_enter]);
      final (from, to) = w.plan.input.measured!;
      await w.settle();
      expect((w.saved.scaled, w.plan.text), (true, null));
      final length = (furnished['s']! as PlanWall).length;
      expect((w.saved['s']! as PlanWall).length, closeTo(length * 8 / from.distanceTo(to), 1e-6));
    }, variant: TargetPlatformVariant.desktop());

    // Every field that has such a queue, open: what is typed in it, before a
    // command, behind that and by an input method; and what the plan has of it.
    final all = LogicalKeyboardKey.keyA, x = LogicalKeyboardKey.keyX;
    const click = PlanPoint(3.5, 2.5);
    Object? name(PlanWorld w) => label(w);
    Object? length(PlanWorld w) => double.parse((w.saved['s']! as PlanWall).length.toStringAsFixed(6));
    final fields = <(String, Key, bool, Object?, Object? Function(PlanWorld), Future<PlanWorld> Function(WidgetTester))>[
      (
        'a label',
        planTextKey,
        false,
        'Old',
        name,
        (t) async {
          final w = await _open(t, data: two, selected: ['chair']);
          await _fast(t, [_enter]);
          return w;
        },
      ),
      (
        'a room\'s name',
        planTextKey,
        false,
        'Office',
        (w) => w.saved.rooms.single.name,
        (t) async {
          final w = await _open(t, data: _twoRooms, selected: ['r']);
          await _fast(t, [_enter]);
          return w;
        },
      ),
      (
        'a wall\'s length',
        planTextKey,
        true,
        (furnished['s']! as PlanWall).length,
        length,
        (t) async {
          final w = await _open(t, selected: ['s']);
          await _fast(t, [_enter]);
          return w;
        },
      ),
      (
        'the scale',
        scaleKey,
        true,
        (furnished['s']! as PlanWall).length,
        length,
        (t) async {
          final w = await _open(t, selected: ['s'], details: true);
          w.plan.askScale();
          return w;
        },
      ),
    ];

    for (final (what, key, isNumber, was, now, start) in fields) {
      String shown(WidgetTester t) => _field(t, key).controller.text;
      final (first, second, third) = isNumber ? ('8', '4', '5') : ('w', 'd', 'é');
      final keys = isNumber ? [_eight, _four] : [_w, _d];

      // [first] is cut and the clipboard waits; [second] is typed and cut too,
      // and an input method types [third].
      Future<(PlanWorld, _Clipboard)> cutTwice(WidgetTester t) async {
        final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
        final w = await start(t);
        await _fast(t, [keys.first]);
        await withCommand(t, [all, x]);
        await _fast(t, [keys.last]);
        await withCommand(t, [all, x]);
        await w.settle();
        t.testTextInput.enterText(third);
        await w.settle();
        expect((shown(t), now(w), clipboard.text), (first, was, 'x'));
        return (w, clipboard);
      }

      testWidgets('of $what has what an input method types wait for each cut', (t) async {
        final (w, clipboard) = await cutTwice(t);
        clipboard.writeWait!.complete();
        await w.settle();
        expect((clipboard.text, shown(t), now(w)), (second, third, was));
      });

      testWidgets('of $what loses nothing that the clipboard didn\'t take', (t) async {
        final (w, clipboard) = await cutTwice(t);
        clipboard
          ..writeFails = true
          ..writeWait!.complete();
        await w.settle();
        expect((clipboard.text, shown(t), now(w)), ('x', isNumber ? first : '$first$second$third', was));
      });

      testWidgets('of $what loses nothing when it is left before a second cut', (t) async {
        final (w, clipboard) = await cutTwice(t);
        await w.click(w.place(click));
        await w.settle();
        expect(now(w), isNumber ? was : '$first$second$third');
        clipboard.writeWait!.complete();
        await w.settle();
        expect((now(w), w.plan.text), (isNumber ? 5.0 : '$first$second$third', null));
      });

      for (final isWhole in [false, true]) {
        for (final how in ['a click', if (!isNumber) 'the page is saved', if (key == scaleKey) 'the keyboard goes elsewhere']) {
          testWidgets('of $what that cuts ${isWhole ? 'all' : 'the end'} is waited for: $how', (t) async {
            final typed = '$first$second';
            for (final fails in [true, false]) {
              final clipboard = _Clipboard(t, 'x')
                ..writeWait = Completer()
                ..writeFails = fails;
              final w = await start(t);
              await _fast(t, keys);
              if (isWhole) {
                await withCommand(t, [all]);
              } else {
                await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
                await _fast(t, [LogicalKeyboardKey.arrowLeft]);
                await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
              }
              await withCommand(t, [x]);
              await w.settle();
              switch (how) {
                case 'a click':
                  await w.click(w.place(click));
                case 'the page is saved':
                  w.c.commitOpenEditors();
                default:
                  _field(t, key).focusNode.unfocus();
              }
              await w.settle();
              expect(now(w), isNumber ? was : typed);
              if (isNumber) expect(shown(t), typed);
              clipboard.writeWait!.complete();
              await w.settle();
              expect(clipboard.text, fails ? 'x' : (isWhole ? typed : second));
              expect(now(w), !isNumber ? typed : (fails || isWhole ? was : 8.0));
              if (isNumber && fails) expect(w.plan.text!.controller.text, typed);
            }
          });
        }
      }

      for (final command in [_v, x]) {
        testWidgets('of $what is dropped by Escape at once: ${command == x ? 'a cut' : 'a paste'}', (t) async {
          final wait = Completer<void>();
          _Clipboard(t, '5')
            ..wait = wait
            ..writeWait = wait;
          final w = await start(t);
          await _fast(t, [keys.first]);
          await withCommand(t, [if (command == x) all, command]);
          await _fast(t, [keys.last]);
          await w.settle();
          await _fast(t, [_escape]);
          expect(w.plan.text, null);
          await w.click(w.place(click));
          await w.settle();
          final record = w.record;
          wait.complete();
          await w.settle();
          expect((now(w), w.plan.text, w.record), (was, null, record));
        });
      }
    }

    testWidgets('that Escape dropped does nothing to what is typed next', (t) async {
      for (final fails in [true, false]) {
        final clipboard = _Clipboard(t, '5')
          ..writeWait = Completer()
          ..writeFails = fails;
        final w = await _open(t, selected: ['s'], details: true);
        w.plan.askScale();
        await _fast(t, [_eight]);
        await withCommand(t, [all, x]);
        await w.settle();
        await _fast(t, [_escape]);
        final first = clipboard.writeWait!, second = clipboard.writeWait = Completer();
        w.plan.askScale();
        await _fast(t, [_four]);
        await withCommand(t, [all, x]);
        await _fast(t, [_eight]);
        await w.settle();
        first.complete();
        await w.settle();
        expect((_field(t, scaleKey).controller.text, w.saved), ('4', furnished));
        clipboard.writeFails = false;
        second.complete();
        await w.settle();
        expect((_field(t, scaleKey).controller.text, clipboard.text, w.saved), ('8', '4', furnished));
      }
    });

    testWidgets('has each step of an input method\'s composition replace the one before', (t) async {
      final clipboard = _Clipboard(t, 'x')..writeWait = Completer();
      final w = await _open(t, data: furnishedLabel, selected: ['chair']);
      await _fast(t, [_enter]);
      await withCommand(t, [x]);
      await w.settle();
      for (final text in ['n', 'ni']) {
        t.testTextInput.updateEditingValue(
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
            composing: TextRange(start: 0, end: text.length),
          ),
        );
        await w.settle();
        expect(_field(t, planTextKey).controller.text, 'Old');
      }
      clipboard.writeWait!.complete();
      await w.settle();
      final value = _field(t, planTextKey).controller.value;
      expect((value.text, value.composing, clipboard.text), ('ni', const TextRange(start: 0, end: 2), 'Old'));
    });
  });

  group('Before the scale\'s field has the keyboard', () {
    testWidgets('it takes what is typed, in order', (t) async {
      final w = await _measuring(t);
      await _fast(t, [_enter, _four, _backspace, _eight, LogicalKeyboardKey.period, _four]);
      await w.settle();
      _expectField(t, scaleKey, '8.4');
      expect((w.plan.tool, w.saved.scaled, w.plan.text?.target is ScaleLength), (PlanTool.measure, false, true));
      w.plan.commitText();
      expect(w.saved.scaled, isTrue);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Enter sets the scale', (t) async {
      final w = await _measuring(t);
      await _fast(t, [_enter, _eight, _enter]);
      final (from, to) = w.plan.input.measured!;
      await w.settle();
      expect((w.saved.scaled, w.plan.text, w.hasFocus), (true, null, true));
      final length = (furnished['s']! as PlanWall).length;
      expect((w.saved['s']! as PlanWall).length, closeTo(length * 8 / from.distanceTo(to), 1e-6));
    });

    testWidgets('Escape drops what is typed, and once more goes to the drawing', (t) async {
      final w = await _measuring(t);
      await _fast(t, [_enter, _eight, _escape]);
      await w.settle();
      expect((w.saved.scaled, w.plan.text), (false, null));
      expect(_field(t, scaleKey).focusNode.hasPrimaryFocus, isTrue);
      final again = await _measuring(t);
      await _fast(t, [_enter, _eight, _escape, _escape]);
      await again.settle();
      expect((again.saved.scaled, again.plan.text, again.hasFocus), (false, null, true));
      expect(again.plan.input.measured, isNotNull);
    });

    testWidgets('Tab writes it and goes on', (t) async {
      final w = await _open(t, selected: ['s'], details: true);
      w.plan.askScale();
      await _fast(t, [_eight, _tab]);
      await w.settle();
      expect((w.saved.scaled, (w.saved['s']! as PlanWall).length), (true, 8.0));
      expect(_field(t, scaleKey).focusNode.hasFocus, isFalse);
      expect(w.hasFocus, isFalse);
    });

    testWidgets('they aren\'t used when another field opens instead', (t) async {
      final w = await _open(t, selected: ['s'], details: true);
      w.plan.askScale();
      await _fast(t, [_eight]);
      expect(w.plan.editSelection(), isTrue);
      await _fast(t, [_v]);
      await w.settle();
      _expectField(t, planTextKey, 'v');
      expect(w.saved, furnished);
    });

    testWidgets('a field that doesn\'t come holds no key back, and isn\'t given the keyboard later', (t) async {
      final w = await _open(t, selected: ['s'], details: true);
      w.plan
        ..showScale()
        ..clearSelection();
      await w.settle();
      expect(find.byKey(scaleKey), findsNothing);
      w.plan.select(['s']);
      await w.settle();
      expect((find.byKey(scaleKey).evaluate().length, w.hasFocus), (1, true));
      await w.key(_w);
      expect(w.plan.tool, PlanTool.wall);
    });
  });
}
