// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_box_photos/src/ui/photos_detail_controls.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

// What is typed right after a field was asked for, before it has the keyboard.

const _enter = LogicalKeyboardKey.enter, _escape = LogicalKeyboardKey.escape, _tab = LogicalKeyboardKey.tab;
const _backspace = LogicalKeyboardKey.backspace, _delete = LogicalKeyboardKey.delete;
const _v = LogicalKeyboardKey.keyV, _l = LogicalKeyboardKey.keyL, _p = LogicalKeyboardKey.keyP;
const _two = LogicalKeyboardKey.digit2, _four = LogicalKeyboardKey.digit4;

PhotosData _data() => boxOf(
  photos: [
    photo(
      'one',
      date: '2026-05-01',
      marks: [
        mark('pin', 'pin', [
          [100, 100],
        ]),
        mark('line', 'line', [
          [200, 200],
          [300, 200],
        ]),
      ],
    ),
  ],
);

Future<PhotosWorld> _open(WidgetTester t, {List<String> selected = const [], bool details = false}) async {
  final w = PhotosWorld(t, _data(), details: details);
  await w.pump();
  await w.enter();
  w.active.select(selected);
  await w.settle();
  return w;
}

/// Presses [keys] with no frame in between.
Future<void> _fast(WidgetTester t, List<LogicalKeyboardKey> keys) async {
  for (final key in keys) {
    await t.sendKeyEvent(key);
  }
}

Future<void> _paste(WidgetTester t) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await t.sendKeyEvent(_v);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

/// The clipboard holds [text], which is given once [gate] completes.
void _clipboard(WidgetTester t, String text, {Future<void>? gate}) {
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'Clipboard.getData') return null;
    await gate;
    return {'text': text};
  });
  addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
}

EditableText _field(WidgetTester t, Key key) =>
    t.widget(find.descendant(of: find.byKey(key), matching: find.byType(EditableText)));

void _expectField(WidgetTester t, Key key, String text) {
  final field = _field(t, key);
  expect(field.focusNode.hasPrimaryFocus, isTrue);
  expect(field.controller.text, text);
  expect(field.controller.selection, TextSelection.collapsed(offset: text.length));
}

PhotoMark? _pin(PhotosWorld w) => w.saved.mark('pin');

List<PhotoMark> _added(PhotosWorld w) => w.saved.shown.marksOf(w.saved.photo('one')!).where((m) => m.id != 'pin' && m.id != 'line').toList();

/// Up to the key that asks for the length of the line for the scale.
Future<PhotosWorld> _measuring(WidgetTester t) async {
  final w = await _open(t);
  await w.tool(PhotosTool.setScale);
  await w.key(_enter);
  await w.key(_enter);
  await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await w.key(LogicalKeyboardKey.arrowRight);
  await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  return w;
}

void main() {
  final scale = photosFieldKey('scale');

  group('Before the label has the keyboard', () {
    testWidgets('it takes what is typed, in order', (t) async {
      final w = await _open(t, selected: ['pin']);
      await _fast(t, [_enter, _v, _l, _backspace, _four]);
      expect((w.active.tool, _pin(w)?.label), (PhotosTool.select, ''));
      await w.settle();
      _expectField(t, photosTextKey, 'v4');
      w.active.commitText();
      expect(_pin(w)!.label, 'v4');
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Backspace and Delete leave the mark', (t) async {
      final w = await _open(t, selected: ['pin']);
      await _fast(t, [_enter, _backspace, _delete]);
      await w.settle();
      expect(_pin(w), isNotNull);
      _expectField(t, photosTextKey, '');
    });

    testWidgets('Enter and Tab write it, Escape drops it, and a key after that is the photo\'s', (t) async {
      for (final (end, label) in [(_enter, 'v'), (_tab, 'v'), (_escape, '')]) {
        final w = await _open(t, selected: ['pin']);
        await _fast(t, [_enter, _v, end, _p]);
        await w.settle();
        expect((_pin(w)?.label, w.active.text, w.active.tool), (label, null, PhotosTool.pin), reason: end.keyLabel);
        expect(w.hasFocus, isTrue, reason: end.keyLabel);
      }
    });

    testWidgets('an Enter that is held opens it and doesn\'t end it', (t) async {
      final w = await _open(t, selected: ['pin']);
      await t.sendKeyDownEvent(_enter);
      await t.sendKeyRepeatEvent(_enter);
      await _fast(t, [_v]);
      await t.sendKeyUpEvent(_enter);
      await w.settle();
      _expectField(t, photosTextKey, 'v');
    });

    testWidgets('Ctrl+V puts the clipboard\'s text in it, and the keys after it wait', (t) async {
      final gate = Completer<void>();
      final w = await _open(t, selected: ['pin']);
      _clipboard(t, 'north\nwall', gate: gate.future);
      await _fast(t, [_enter, _v]);
      await _paste(t);
      await _fast(t, [_l, _backspace, _four]);
      await w.settle();
      await _fast(t, [_two, _enter]);
      expect(_pin(w)!.label, '');
      gate.complete();
      await w.settle();
      expect((_pin(w)!.label, w.active.text, w.hasFocus), ('vnorth wall42', null, true));
    });

    testWidgets('a text mark takes what is typed after the click that places it', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.text);
      await t.tapAt(w.place(60, 240), kind: PointerDeviceKind.mouse);
      await _fast(t, [_v, _backspace, _p, _four, _enter]);
      await w.settle();
      expect((_added(w).single.label, w.active.tool), ('p4', PhotosTool.text));
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('a text mark that is placed while another is typed takes what is typed', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.text);
      await w.click(w.place(60, 240));
      await t.enterText(find.byKey(photosTextKey), 'first');
      await t.tapAt(w.place(300, 240), kind: PointerDeviceKind.mouse);
      await _fast(t, [_v, _four]);
      await w.settle();
      _expectField(t, photosTextKey, 'v4');
      w.active.commitText();
      expect(_added(w).map((m) => m.label), ['first', 'v4']);
    });
  });

  group('Before the field of the details has the keyboard', () {
    testWidgets('the scale\'s length takes what is typed', (t) async {
      final w = await _measuring(t);
      await _fast(t, [_enter, _four, _backspace, _two]);
      expect((w.active.tool, w.c.focusViewId), (PhotosTool.setScale, w.id));
      await w.settle();
      _expectField(t, scale, '2');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(w.saved.photo('one')!.scale?.meters, 0.02);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Enter sets the scale', (t) async {
      final w = await _measuring(t);
      await _fast(t, [_enter, _two, _enter]);
      await w.settle();
      expect((w.saved.photo('one')!.scale?.meters, w.active.text), (0.02, null));
    });

    testWidgets('after the second click too', (t) async {
      final w = await _open(t);
      await w.tool(PhotosTool.setScale);
      await w.click(w.place(50, 50));
      await t.tapAt(w.place(200, 50), kind: PointerDeviceKind.mouse);
      await _fast(t, [_four, _backspace, _two]);
      await w.settle();
      _expectField(t, scale, '2');
    });

    testWidgets('Ctrl+V puts the clipboard\'s text in it, before the Enter after it', (t) async {
      final w = await _measuring(t);
      _clipboard(t, '2 m');
      await t.sendKeyEvent(_enter);
      await _paste(t);
      await _fast(t, [_enter]);
      await w.settle();
      expect(w.saved.photo('one')!.scale?.meters, 2);
    });

    testWidgets('Escape drops what is typed, and once more goes back to the photo', (t) async {
      final w = await _measuring(t);
      await _fast(t, [_enter, _two, _escape]);
      await w.settle();
      expect((w.saved.photo('one')!.scale, w.active.text), (null, null));
      expect(_field(t, scale).focusNode.hasPrimaryFocus, isTrue);
      final again = await _measuring(t);
      await _fast(t, [_enter, _two, _escape, _escape]);
      await again.settle();
      expect((again.saved.photo('one')!.scale, again.hasFocus), (null, true));
      expect(again.input.scaleLine, isNotNull);
    });

    testWidgets('a field that doesn\'t come holds no key back', (t) async {
      final w = await _open(t);
      w.active.askScaleLength();
      await w.settle();
      expect(find.byKey(scale), findsNothing);
      await w.key(_p);
      expect(w.active.tool, PhotosTool.pin);
    });

    testWidgets('the name a mark is to follow takes what is typed', (t) async {
      final w = await _open(t, selected: ['line'], details: true);
      w.active.askFollow();
      await _fast(t, [_v, _four, _enter]);
      await w.settle();
      expect(w.saved.tracks.map((track) => track.name), ['v4']);
      expect(_pin(w), isNotNull);
    });
  });
}
