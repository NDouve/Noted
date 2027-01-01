// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

// Shortcuts pressed right after a field was asked for, before it has the
// keyboard, or while a paste into it waits: each does what it does in the field.

typedef _Chord = ({LogicalKeyboardKey key, bool shift, bool command, bool word});

_Chord _press(LogicalKeyboardKey key, {bool shift = false, bool command = false, bool word = false}) =>
    (key: key, shift: shift, command: command, word: word);

final _copy = _press(LogicalKeyboardKey.keyC, command: true);
final _cut = _press(LogicalKeyboardKey.keyX, command: true);
final _paste = _press(LogicalKeyboardKey.keyV, command: true);
final _all = _press(LogicalKeyboardKey.keyA, command: true);
final _undo = _press(LogicalKeyboardKey.keyZ, command: true);
final _redo = _press(LogicalKeyboardKey.keyZ, command: true, shift: true);
final _redoByY = _press(LogicalKeyboardKey.keyY, command: true);
final _home = _press(LogicalKeyboardKey.home);
final _four = _press(LogicalKeyboardKey.digit4);

bool get _isMac => defaultTargetPlatform == TargetPlatform.macOS;

Future<void> _send(WidgetTester t, List<_Chord> chords) async {
  for (final (:key, :shift, :command, :word) in chords) {
    final held = [
      if (shift) LogicalKeyboardKey.shiftLeft,
      if (command) _isMac ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft,
      if (word) _isMac ? LogicalKeyboardKey.altLeft : LogicalKeyboardKey.controlLeft,
    ];
    for (final modifier in held) {
      await t.sendKeyDownEvent(modifier);
    }
    await t.sendKeyEvent(key);
    for (final modifier in held.reversed) {
      await t.sendKeyUpEvent(modifier);
    }
  }
}

/// The system's clipboard.
final class _Clipboard {
  _Clipboard(WidgetTester t) {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.getData':
          await gate?.future;
          if (fails) throw PlatformException(code: 'busy', message: 'a secret');
          return {'text': text};
        case 'Clipboard.setData':
          await gate?.future;
          if (fails) throw PlatformException(code: 'busy', message: 'a secret');
          text = (call.arguments as Map)['text'] as String;
          copied.add(text);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  String text = 'north wall';
  final List<String> copied = [];
  Completer<void>? gate;
  bool fails = false;
}

enum _Place {
  overPhoto('the field over the photo'),
  inDetails('the field in the details');

  const _Place(this.label);

  final String label;

  /// A world whose field is asked for, and isn't there yet.
  Future<PhotosWorld> open(WidgetTester t, {bool isUndone = false}) async {
    final w = PhotosWorld(
      t,
      boxOf(
        photos: [
          photo(
            'one',
            marks: [
              mark('pin', 'pin', [
                [100, 100],
              ]),
              mark('spare', 'pin', [
                [500, 300],
              ]),
              mark('line', 'line', [
                [200, 200],
                [300, 200],
              ]),
            ],
          ),
        ],
      ),
      details: this == inDetails,
    );
    await w.pump();
    await w.enter();
    if (isUndone) {
      w.active.select(['spare']);
      await w.settle();
      await w.key(LogicalKeyboardKey.delete);
      w.c.undo();
      await w.settle();
    }
    w.active.select([if (this == inDetails) 'line' else 'pin']);
    await w.settle();
    this == inDetails ? w.active.askFollow() : await t.sendKeyEvent(LogicalKeyboardKey.enter);
    return w;
  }
}

/// What is in the field that has the keyboard.
TextEditingValue _field() {
  final context = FocusManager.instance.primaryFocus!.context!;
  return context.findAncestorWidgetOfExactType<EditableText>()!.controller.value;
}

void _expectDone(_Clipboard clipboard, String text, List<String> copied) {
  expect(_field().text, text);
  expect(clipboard.copied, copied);
}

void main() {
  for (final place in _Place.values) {
    final platforms = TargetPlatformVariant({
      TargetPlatform.linux,
      if (place == _Place.overPhoto) TargetPlatform.macOS,
    });
    group('Before ${place.label} has the keyboard', () {
      // With "north wall" in it, and the caret at its end.
      for (final (name, chords, text, copied) in [
        ('Copy', [_all, _copy, _four], '4', ['north wall']),
        ('Copy with nothing selected', [_copy, _four], 'north wall4', <String>[]),
        ('Cut', [_all, _cut], '', ['north wall']),
        ('Cut with nothing selected', [_cut, _four], 'north wall4', <String>[]),
        ('Cut, then Paste', [_all, _cut, _four, _paste], '4north wall', ['north wall']),
        ('Select all', [_all, _four], '4', <String>[]),
        ('Paste', [_paste], 'north wallnorth wall', <String>[]),
        ('Undo', [_undo, _four], '4', <String>[]),
        ('Undo of what was cut', [_all, _cut, _undo], 'north wall', ['north wall']),
        ('Undo twice', [_four, _undo, _undo], '', <String>[]),
        ('Undo with nothing left', [_undo, _undo, _undo, _four], '4', <String>[]),
        ('Redo by Z', [_undo, _redo, _four], 'north wall4', <String>[]),
        ('Y, which no field uses', [_undo, _redoByY, _four], '4', <String>[]),
        ('Redo with nothing undone', [_redo, _redoByY, _four], 'north wall4', <String>[]),
        ('Redo after something else', [_undo, _four, _redo], '4', <String>[]),
        ('Up', [_press(LogicalKeyboardKey.arrowUp), _four], '4north wall', <String>[]),
        ('Down', [_home, _press(LogicalKeyboardKey.arrowDown), _four], 'north wall4', <String>[]),
        ('Home', [_home, _four], '4north wall', <String>[]),
        ('End', [_home, _press(LogicalKeyboardKey.end), _four], 'north wall4', <String>[]),
        ('Page Up', [_press(LogicalKeyboardKey.pageUp), _four], '4north wall', <String>[]),
        ('Page Down', [_home, _press(LogicalKeyboardKey.pageDown), _four], 'north wall4', <String>[]),
      ]) {
        testWidgets(name, (t) async {
          final clipboard = _Clipboard(t);
          await place.open(t);
          await _send(t, [_paste, ...chords]);
          await t.pumpAndSettle();
          _expectDone(clipboard, text, copied);
        }, variant: platforms);

        testWidgets('$name, while a paste waits', (t) async {
          final clipboard = _Clipboard(t)..gate = Completer();
          await place.open(t);
          await _send(t, [_paste]);
          await t.pumpAndSettle();
          await _send(t, chords);
          await t.pumpAndSettle();
          _expectDone(clipboard, '', []);
          clipboard.gate!.complete();
          await t.pumpAndSettle();
          _expectDone(clipboard, text, copied);
        }, variant: platforms);
      }

      // The field itself is asked too.
      for (final (name, chords) in [
        ('Left', [_press(LogicalKeyboardKey.arrowLeft)]),
        ('Left by word', [_press(LogicalKeyboardKey.arrowLeft, word: true)]),
        ('Left by word, selecting', [_press(LogicalKeyboardKey.arrowLeft, word: true, shift: true)]),
        ('Right', [_press(LogicalKeyboardKey.arrowUp), _press(LogicalKeyboardKey.arrowRight)]),
        ('Right by word', [_press(LogicalKeyboardKey.arrowUp), _press(LogicalKeyboardKey.arrowRight, word: true)]),
        (
          'Right by word, selecting',
          [_press(LogicalKeyboardKey.arrowUp), _press(LogicalKeyboardKey.arrowRight, word: true, shift: true)],
        ),
        ('Up, selecting', [_press(LogicalKeyboardKey.arrowUp, shift: true)]),
        ('Backspace', [_press(LogicalKeyboardKey.backspace)]),
        ('Backspace by word', [_press(LogicalKeyboardKey.backspace, word: true)]),
        ('Delete', [_press(LogicalKeyboardKey.arrowUp), _press(LogicalKeyboardKey.delete)]),
        ('Delete by word', [_press(LogicalKeyboardKey.arrowUp), _press(LogicalKeyboardKey.delete, word: true)]),
        ('Shift and Delete', [_all, _press(LogicalKeyboardKey.delete, shift: true)]),
        ('Select all, then Copy', [_all, _copy]),
        ('Select all, then Cut', [_all, _cut]),
      ]) {
        testWidgets('$name does what it does in the field', (t) async {
          final clipboard = _Clipboard(t);
          Future<(TextEditingValue, List<String>)> run({required bool isFast}) async {
            clipboard.copied.clear();
            await place.open(t);
            if (isFast) {
              await _send(t, [_paste]);
            } else {
              await t.pumpAndSettle();
              t.testTextInput.enterText('north wall');
              await t.pumpAndSettle();
            }
            await _send(t, chords);
            await t.pumpAndSettle();
            clipboard.text = 'north wall';
            return (_field(), [...clipboard.copied]);
          }

          final (slow, slowCopied) = await run(isFast: false);
          final (fast, fastCopied) = await run(isFast: true);
          expect((fast.text, fast.selection), (slow.text, slow.selection));
          expect(fastCopied, slowCopied);
        }, variant: platforms);
      }

      testWidgets('neither Y nor Undo and Redo reach what is undone on the page', (t) async {
        _Clipboard(t);
        final w = await place.open(t, isUndone: true);
        expect(w.c.canRedo, isTrue);
        await _send(t, [_redoByY, _redo, _undo, _undo]);
        await t.pumpAndSettle();
        expect((w.c.canRedo, w.saved.mark('spare') != null), (true, true));
      }, variant: platforms);

      testWidgets('another shortcut with their letters isn\'t the field\'s', (t) async {
        final clipboard = _Clipboard(t);
        await place.open(t);
        await _send(t, [
          _paste,
          _all,
          for (final key in [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC, LogicalKeyboardKey.keyX])
            _press(key, command: true, shift: true),
        ]);
        await t.pumpAndSettle();
        _expectDone(clipboard, 'north wall', []);
      }, variant: platforms);

      for (final (done, chord) in [
        ('pasted', _paste),
        ('copied', _copy),
        ('cut', _cut),
      ]) {
        testWidgets('what can\'t be $done is said, and the keys after it are done', (t) async {
          final clipboard = _Clipboard(t);
          final w = await place.open(t);
          await _send(t, [_four, _all]);
          clipboard.fails = true;
          await _send(t, [chord, _home, _four]);
          await t.pumpAndSettle();
          expect(_field().text, '44');
          expect(clipboard.copied, isEmpty);
          expect(w.active.notice?.text, 'The text couldn\'t be $done.');
          expect(find.textContaining('secret'), findsNothing);
        }, variant: platforms);
      }
    });
  }
}
