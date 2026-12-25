// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Typing as the platform does it, for tests of where the keyboard is.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> pumpFrames(WidgetTester t, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 50));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
}

// Types [text] at the caret of whatever has the keyboard, as the platform
// does: as a delta where the client asks for deltas (the note editor).
Future<void> typeText(WidgetTester t, String text) async {
  expect(t.testTextInput.hasAnyClients, isTrue, reason: 'something takes text');
  final client = t.testTextInput.log.lastWhere((m) => m.method == 'TextInput.setClient').arguments as List;
  final old = (t.testTextInput.editingState?['text'] as String?) ?? '';
  final at = (t.testTextInput.editingState?['selectionExtent'] as int?) ?? old.length;
  final caret = at < 0 ? old.length : at;
  final after = caret + text.length;
  if ((client[1] as Map)['enableDeltaModel'] != true) {
    t.testTextInput.updateEditingValue(
      TextEditingValue(text: old.replaceRange(caret, caret, text), selection: TextSelection.collapsed(offset: after)),
    );
  } else {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.textInput.name,
      SystemChannels.textInput.codec.encodeMethodCall(
        MethodCall('TextInputClient.updateEditingStateWithDeltas', [
          client[0],
          {
            'deltas': [
              {
                'oldText': old,
                'deltaText': text,
                'deltaStart': caret,
                'deltaEnd': caret,
                'selectionBase': after,
                'selectionExtent': after,
                'selectionAffinity': 'TextAffinity.downstream',
                'selectionIsDirectional': false,
                'composingBase': -1,
                'composingExtent': -1,
              },
            ],
          },
        ]),
      ),
      (_) {},
    );
  }
  // What the platform now holds; the client doesn't send its own typing back.
  t.testTextInput.editingState = TextEditingValue(
    text: old.replaceRange(caret, caret, text),
    selection: TextSelection.collapsed(offset: after),
  ).toJSON();
  await pumpFrames(t, 3);
}

