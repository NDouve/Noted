// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Random typing against a model of the platform's text input, which reads what
// the editor sends it at once or several events late, and a plain model of the
// note. For a longer run: --dart-define=SEEDS=500.

import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/non_delta_input_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

const _seeds = int.fromEnvironment('SEEDS', defaultValue: 5);
const _first = int.fromEnvironment('FIRST', defaultValue: 3);

// Seeds that found a fault once: 127 a phone's second composition, 3459 a caret
// update that never ended, 11206 a composition over the same letter (Windows),
// 10452 the keyboard's caret after everything was selected.
const _found = [127, 3459, 11206, 10452];
const _steps = 40;
const _selecting = bool.fromEnvironment('SELECTING', defaultValue: true);

/// The note as it has to be: its lines and the caret.
class _Lines {
  List<({bool list, String text})> lines = [(list: false, text: '')];
  int at = 0;
  int caret = 0;

  /// Where the selection began, if there is one; it goes to the caret.
  (int, int)? anchor;

  bool get selected => anchor != null && anchor != (at, caret);

  // The two ends of the selection, in order.
  ((int, int), (int, int)) get _ends {
    final (a, b) = (anchor!, (at, caret));
    return a.$1 < b.$1 || a.$1 == b.$1 && a.$2 < b.$2 ? (a, b) : (b, a);
  }

  /// Deletes the selected text. False if there is none.
  bool cut() {
    final was = selected;
    if (was) {
      final ((from, start), (to, end)) = _ends;
      final text = lines[from].text.substring(0, start) + lines[to].text.substring(end);
      lines[from] = (list: lines[from].list, text: text);
      lines.removeRange(from + 1, to + 1);
      at = from;
      caret = start;
    }
    anchor = null;
    return was;
  }

  void extend(void Function() move) {
    final from = anchor ?? (at, caret);
    anchor = null;
    move();
    anchor = from;
  }

  /// The caret at [offset] in the text of the selected lines, or of this one.
  void caretInSelection(int offset) {
    if (selected) at = _ends.$1.$1;
    anchor = null;
    while (offset > line.text.length) {
      offset -= line.text.length + 1;
      at++;
    }
    caret = offset;
  }

  ({bool list, String text}) get line => lines[at];

  void _set(String text, int to) {
    lines[at] = (list: line.list, text: text);
    caret = to;
  }

  void type(String s) {
    cut();
    _set(line.text.replaceRange(caret, caret, s), caret + s.length);
  }

  void enter() {
    anchor = null;
    final (:list, :text) = line;
    if (list && text.isEmpty) {
      lines[at] = (list: false, text: '');
      return;
    }
    lines[at] = (list: list, text: text.substring(0, caret));
    lines.insert(++at, (list: list, text: text.substring(caret)));
    caret = 0;
  }

  void backspace() {
    if (cut()) return;
    if (caret > 0) return _set(line.text.replaceRange(caret - 1, caret, ''), caret - 1);
    if (line.list) {
      lines[at] = (list: false, text: line.text);
    } else if (at > 0) {
      final rest = lines.removeAt(at--).text;
      _set(line.text + rest, line.text.length);
    }
  }

  void delete() {
    if (cut()) return;
    if (caret < line.text.length) return _set(line.text.replaceRange(caret, caret + 1, ''), caret);
    if (at + 1 < lines.length) _set(line.text + lines.removeAt(at + 1).text, caret);
  }

  bool _collapse((int, int) Function(((int, int), (int, int)) ends) to) {
    final was = selected;
    if (was) {
      final end = to(_ends);
      at = end.$1;
      caret = end.$2;
    }
    anchor = null;
    return was;
  }

  void left() {
    if (_collapse((ends) => ends.$1)) return;
    if (caret > 0) {
      caret--;
    } else if (at > 0) {
      caret = lines[--at].text.length;
    }
  }

  void right() {
    if (_collapse((ends) => ends.$2)) return;
    if (caret < line.text.length) {
      caret++;
    } else if (at + 1 < lines.length) {
      at++;
      caret = 0;
    }
  }

  @override
  String toString() => [
    for (final (i, l) in lines.indexed)
      '${l.list ? '* ' : ''}${i == at ? l.text.replaceRange(caret, caret, '|') : l.text}',
  ].join('\n');
}

String _shown(EditorState e) {
  final caret = e.selection!.end;
  return [
    for (final (i, n) in e.document.root.children.indexed)
      () {
        final text = n.delta!.toPlainText();
        return '${n.type == 'bulleted_list' ? '* ' : ''}'
            '${i == caret.path.first && caret.offset >= 0 ? text.replaceRange(caret.offset, caret.offset, '|') : text}';
      }(),
  ].join('\n');
}

/// A phone's drag handles ask for the caret's place before the changed text is
/// laid out. Only debug builds mind; nothing else may go wrong.
bool _onlyTheHandles(FlutterErrorDetails e) =>
    '${e.exception}'.contains("'!debugNeedsLayout': is not true") &&
    '${e.stack}'.contains('_MobileSelectionServiceWidgetState._build');

String _letters(String s) => (s.replaceAll(RegExp('[^a-zé]'), '').split('')..sort()).join();

void main() {
  tearDown(() => NonDeltaTextInputService.debugPlatform = null);

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows, TargetPlatform.android]) {
    for (final late in [false, true]) {
      testWidgets('random typing on ${platform.name}, the engine ${late ? 'behind' : 'keeping up'}', (t) async {
        final phone = platform == TargetPlatform.android;
        NonDeltaTextInputService.debugPlatform = platform;
        final onError = FlutterError.onError!;
        FlutterError.onError = (e) => _onlyTheHandles(e) ? null : onError(e);
        final p = NotePage(t);
        await p.pumpLines(['']);
        final e = await p.edit();
        final engine = LateEngine(t, phone: phone);

        for (final seed in {for (var i = 0; i < _seeds; i++) _first + i, ..._found}) {
          final r = Random(seed);
          final want = _Lines();
          await e.apply(
            e.transaction
              ..deleteNodes(e.document.root.children.toList())
              ..insertNode([0], paragraphNode()),
          );
          e.selection = Selection.collapsed(Position(path: [0]));
          await t.pump(const Duration(milliseconds: 20));
          await engine.settle();
          engine.lag = late ? 1 + r.nextInt(8) : 0;
          final log = <String>[];

          // A phone's keys wait 10 ms for each other.
          Future<void> keys() async {
            await t.pump(const Duration(milliseconds: 11));
            engine.read();
          }

          Future<void> press(LogicalKeyboardKey k, {LogicalKeyboardKey? held}) async {
            if (held != null) await t.sendKeyDownEvent(held);
            await t.sendKeyEvent(k);
            if (held != null) await t.sendKeyUpEvent(held);
            await t.pump();
            engine.pass();
          }

          // Of its own, so the other steps of a seed stay as they were.
          final cursor = Random(seed + 1000003);
          var all = false;
          for (var step = 0; step < _steps; step++) {
            // A phone's keyboard moves the caret itself, also out of a selection.
            if (phone && !late && cursor.nextInt(8) == 0) {
              final to = 1 + cursor.nextInt(engine.value.text.length);
              log.add('keyboard caret $to');
              want.caretInSelection(to - 1);
              await engine.moveCaret(to);
              await keys();
              expect(_shown(e), '$want', reason: 'seed $seed: $log');
            }
            final op = r.nextInt(_selecting ? 112 : 100);
            if (op < 50) {
              final s = 'aabt'[r.nextInt(4)];
              log.add(s);
              want.type(s);
              await engine.type(s);
            } else if (op < 58) {
              if (want.selected) continue; // see note_late_keys_test
              log.add('Enter');
              want.enter();
              await engine.type('\n');
            } else if (op < 66) {
              // With everything selected it also clears the list style.
              if (all && want.selected && want.lines.first.list) continue;
              log.add('Backspace');
              if (!phone) await press(LogicalKeyboardKey.backspace);
              if (!phone || await engine.backspace()) want.backspace();
            } else if (op < 72) {
              log.add('Delete');
              want.delete();
              await press(LogicalKeyboardKey.delete);
            } else if (op < 78) {
              log.add('Left');
              want.left();
              await press(LogicalKeyboardKey.arrowLeft);
            } else if (op < 84) {
              log.add('Right');
              want.right();
              await press(LogicalKeyboardKey.arrowRight);
            } else if (op < 90) {
              want.anchor = null;
              want.at = r.nextInt(want.lines.length);
              want.caret = r.nextInt(want.line.text.length + 1);
              log.add('click ${want.at}:${want.caret}');
              await e.updateSelectionOnTap(Position(path: [want.at], offset: want.caret));
              await t.idle();
              engine.read();
            } else if (op < 94) {
              if (want.caret > 0 || want.line.list || want.selected) continue;
              log.add('list');
              want.anchor = null;
              want.lines[want.at] = (list: true, text: want.line.text);
              await engine.type('- ');
            } else if (op >= 109) {
              if (want.lines.every((l) => l.text.isEmpty)) continue;
              log.add('Ctrl+A');
              all = true;
              want.anchor = (0, 0);
              want.at = want.lines.length - 1;
              want.caret = want.line.text.length;
              await press(LogicalKeyboardKey.keyA, held: LogicalKeyboardKey.controlLeft);
            } else if (op >= 106) {
              // What a double click selects.
              if (want.line.text.isEmpty) continue;
              final start = r.nextInt(want.line.text.length);
              all = false;
              want.anchor = (want.at, start);
              want.caret = start + 1 + r.nextInt(want.line.text.length - start);
              log.add('select ${want.at}:$start-${want.caret}');
              e
                  .updateSelectionWithReason(
                    Selection.single(path: [want.at], startOffset: start, endOffset: want.caret),
                    reason: SelectionUpdateReason.uiEvent,
                  )
                  .ignore();
              await t.idle();
              engine.read();
            } else if (op >= 100) {
              final left = r.nextInt(3) > 0;
              final (anchor, at, caret) = (want.anchor, want.at, want.caret);
              for (var i = 1 + r.nextInt(3); i > 0; i--) {
                log.add('Shift+${left ? 'Left' : 'Right'}');
                want.extend(left ? want.left : want.right);
                await press(
                  left ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight,
                  held: LogicalKeyboardKey.shiftLeft,
                );
              }
              all = all && (want.anchor, want.at, want.caret) == (anchor, at, caret);
            } else {
              final steps = phone || r.nextBool() ? ['h', 'he', 'hel'] : ['´', 'é'];
              log.add('compose ${steps.last}');
              want.type(steps.last);
              for (final s in steps) {
                await engine.compose(s);
                if (!late) await keys();
              }
              await engine.compose(steps.last, commit: true);
            }
            await keys();
            if (!late) {
              expect(_shown(e), '$want', reason: 'seed $seed: $log');
              if (want.selected) continue;
              expect(engine.value.text.substring(1), want.line.text, reason: 'the engine, seed $seed: $log');
              expect(engine.value.selection.extentOffset, want.caret + 1, reason: 'the engine, seed $seed: $log');
            }
          }
          await engine.settle();
          await t.pump(const Duration(milliseconds: 20));
          expect(
            _letters(_shown(e)),
            _letters('$want'),
            reason: 'seed $seed, ${engine.lag} late: $log\nwant\n$want\nis\n${_shown(e)}',
          );
          expect(_shown(e), '$want', reason: 'seed $seed, ${engine.lag} late: $log');
        }
        await p.frames(); // a phone scrolls to the caret 250 ms later
        FlutterError.onError = onError;
      });
    }
  }
}

extension on EditorState {
  Future<void> updateSelectionOnTap(Position to) async {
    updateSelectionWithReason(Selection.collapsed(to), reason: SelectionUpdateReason.uiEvent).ignore();
  }
}
