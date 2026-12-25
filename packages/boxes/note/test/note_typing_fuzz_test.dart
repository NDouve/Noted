// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Random typing against a model of the platform's text input, which reads what
// the editor sends it at once or several events late, and a plain model of the
// note. For a longer run: --dart-define=SEEDS=500.

import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/non_delta_input_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

const _seeds = int.fromEnvironment('SEEDS', defaultValue: 5);
const _first = int.fromEnvironment('FIRST', defaultValue: 3);
const _steps = 40;

/// The note as it has to be: its lines and the caret.
class _Lines {
  List<({bool list, String text})> lines = [(list: false, text: '')];
  int at = 0;
  int caret = 0;

  ({bool list, String text}) get line => lines[at];

  void _set(String text, int to) {
    lines[at] = (list: line.list, text: text);
    caret = to;
  }

  void type(String s) => _set(line.text.replaceRange(caret, caret, s), caret + s.length);

  void enter() {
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
    if (caret > 0) return _set(line.text.replaceRange(caret - 1, caret, ''), caret - 1);
    if (line.list) {
      lines[at] = (list: false, text: line.text);
    } else if (at > 0) {
      final rest = lines.removeAt(at--).text;
      _set(line.text + rest, line.text.length);
    }
  }

  void delete() {
    if (caret < line.text.length) return _set(line.text.replaceRange(caret, caret + 1, ''), caret);
    if (at + 1 < lines.length) _set(line.text + lines.removeAt(at + 1).text, caret);
  }

  void left() {
    if (caret > 0) {
      caret--;
    } else if (at > 0) {
      caret = lines[--at].text.length;
    }
  }

  void right() {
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

String _letters(String s) => (s.replaceAll(RegExp('[^a-zé]'), '').split('')..sort()).join();

void main() {
  tearDown(() => NonDeltaTextInputService.debugPlatform = null);

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows, TargetPlatform.android]) {
    for (final late in [false, true]) {
      testWidgets('random typing on ${platform.name}, the engine ${late ? 'behind' : 'keeping up'}', (t) async {
        final phone = platform == TargetPlatform.android;
        NonDeltaTextInputService.debugPlatform = platform;
        final p = NotePage(t);
        await p.pumpLines(['']);
        final e = await p.edit();
        final engine = LateEngine(t, phone: phone);

        for (var seed = _first; seed < _first + _seeds; seed++) {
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
          engine.lag = late ? 1 + r.nextInt(6) : 0;
          final log = <String>[];

          // A phone's keys wait 10 ms for each other.
          Future<void> keys() async {
            await t.pump(const Duration(milliseconds: 11));
            engine.read();
          }

          Future<void> press(LogicalKeyboardKey k) async {
            await t.sendKeyEvent(k);
            await t.pump();
            engine.read();
          }

          for (var step = 0; step < _steps; step++) {
            final op = r.nextInt(100);
            if (op < 50) {
              final s = 'aabt'[r.nextInt(4)];
              log.add(s);
              want.type(s);
              await engine.type(s);
            } else if (op < 58) {
              log.add('Enter');
              want.enter();
              await engine.type('\n');
            } else if (op < 66) {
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
              want.at = r.nextInt(want.lines.length);
              want.caret = r.nextInt(want.line.text.length + 1);
              log.add('click ${want.at}:${want.caret}');
              await e.updateSelectionOnTap(Position(path: [want.at], offset: want.caret));
              await t.idle();
              engine.read();
            } else if (op < 94) {
              if (want.caret > 0 || want.line.list) continue;
              log.add('list');
              want.lines[want.at] = (list: true, text: want.line.text);
              await engine.type('- ');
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
      });
    }
  }
}

extension on EditorState {
  Future<void> updateSelectionOnTap(Position to) async {
    updateSelectionWithReason(Selection.collapsed(to), reason: SelectionUpdateReason.uiEvent).ignore();
  }
}
