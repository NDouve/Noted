// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: Flutter's TextInput keeps its last connection, and so the
// connection's client, after the connection closes. The editor's input service
// holds the editor state (text, undo history), so it must not be that client:
// the vendored service attaches a forwarder that it empties on close
// (PATCHES.md, 5). While attached the service works as before.

import 'dart:convert';

import 'package:appflowy_editor/src/editor/editor_component/service/ime/non_delta_input_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart' show forceGC;

// What a service was told, in order.
final List<String> _told = [];

// A service in the shape the editor builds, and nothing else that points to it.
NonDeltaTextInputService _service() => NonDeltaTextInputService(
  onInsert: (d) async {
    _told.add('insert ${d.textInserted}');
    return true;
  },
  onDelete: (d) async {
    _told.add('delete ${d.textDeleted}');
    return true;
  },
  onReplace: (d) async {
    _told.add('replace ${d.replacementText}');
    return true;
  },
  onNonTextUpdate: (d) async => true,
  onPerformAction: (a) async => _told.add('action $a'),
  onFloatingCursor: (p) async => _told.add('floating ${p.state}'),
);

const _config = TextInputConfiguration(
  inputType: TextInputType.multiline,
  inputAction: TextInputAction.newline,
  enableIMEPersonalizedLearning: false,
  enableSuggestions: false,
  autocorrect: false,
);

// The text the editor hands over: one leading space, as the service adds.
const _start = TextEditingValue(text: 'abc', selection: TextSelection.collapsed(offset: 3));

WeakReference<NonDeltaTextInputService> _attachedThenClosed({required bool close}) {
  final s = _service();
  s.attach(_start, _config);
  if (close) s.close();
  return WeakReference(s);
}

void main() {
  setUp(_told.clear);

  Future<void> floating(WidgetTester t, String state) async {
    final id = t.testTextInput.log.lastWhere((c) => c.method == 'TextInput.setClient').arguments[0] as int;
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateFloatingCursor', [
          id,
          state,
          {'X': 1.0, 'Y': 1.0},
        ]),
      ),
      (_) {},
    );
  }

  testWidgets('while attached: typing, an action and the floating cursor reach the service', (t) async {
    final s = _service();
    s.attach(_start, _config);
    expect(s.attached, isTrue);
    expect(t.testTextInput.hasAnyClients, isTrue);
    // Autofill and learning stay as the configuration set them.
    final set = t.testTextInput.log.firstWhere((c) => c.method == 'TextInput.setClient');
    final args = jsonDecode(jsonEncode(set.arguments)) as List<Object?>;
    final config = args[1] as Map<String, Object?>;
    expect(config['enableIMEPersonalizedLearning'], false);
    expect(config['enableSuggestions'], false);
    expect(config['autocorrect'], false);

    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: ' abcd', selection: TextSelection.collapsed(offset: 5)),
    );
    await t.pump(const Duration(milliseconds: 20));
    expect(_told, ['insert d']);
    // A composition: the composing range goes through the same path.
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: ' abcdx',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 5, end: 6),
      ),
    );
    await t.pump(const Duration(milliseconds: 20));
    expect(_told.last, 'insert x');
    expect(s.composingTextRange, const TextRange(start: 4, end: 5));

    await t.testTextInput.receiveAction(TextInputAction.newline);
    expect(_told.last, 'action TextInputAction.newline');
    await floating(t, 'FloatingCursorDragState.start');
    expect(_told.last, 'floating FloatingCursorDragState.Start');
    s.close();
  });

  testWidgets('closed and attached again (a reattach) it works as before', (t) async {
    final s = _service();
    s.attach(_start, _config);
    s.close();
    expect(s.attached, isFalse);
    expect(t.testTextInput.hasAnyClients, isFalse);
    // Closed, nothing reaches it.
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: ' abcz', selection: TextSelection.collapsed(offset: 5)),
    );
    await t.pump(const Duration(milliseconds: 20));
    expect(_told, isEmpty);

    s.attach(_start, _config);
    expect(s.attached, isTrue);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: ' abcd', selection: TextSelection.collapsed(offset: 5)),
    );
    await t.pump(const Duration(milliseconds: 20));
    expect(_told, ['insert d']);
    await t.testTextInput.receiveAction(TextInputAction.newline);
    expect(_told.last, 'action TextInputAction.newline');
    await floating(t, 'FloatingCursorDragState.end');
    expect(_told.last, 'floating FloatingCursorDragState.End');
    s.close();
  });

  testWidgets('a service closed is no longer reachable (Flutter keeps its last connection)', (t) async {
    final weak = _attachedThenClosed(close: true);
    await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
    expect(weak.target, isNull);
  });

  testWidgets('control: a service still attached stays reachable, so the check can fail', (t) async {
    final weak = _attachedThenClosed(close: false);
    await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
    expect(weak.target, isNotNull);
    weak.target!.close();
  });
}
