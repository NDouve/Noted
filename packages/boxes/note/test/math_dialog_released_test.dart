// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The equation dialog's field holds nothing once the dialog is gone, by any
// way it closes, and sends the platform no autofill entry (invariant 3,
// decision 0247; see the encrypted package's dialog_fields_released_test).

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show showMathDialog;

const _formula = r'x = SECRETFORMULA';

void main() {
  final ways = <String, Future<void> Function(WidgetTester t)>{
    'Escape': (t) async => t.sendKeyEvent(LogicalKeyboardKey.escape),
    'Cancel': (t) async => t.tap(find.text('Cancel')),
    'Done': (t) async => t.tap(find.text('Done')),
    'a tap outside': (t) async => t.tapAt(const Offset(5, 5)),
  };
  ways.forEach((how, close) {
    testWidgets('the equation dialog\'s field holds nothing after $how', (t) async {
      t.view.physicalSize = const Size(1000, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      late BuildContext context;
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: noteLocalizationsDelegates,
          home: Builder(
            builder: (c) {
              context = c;
              return const Scaffold();
            },
          ),
        ),
      );
      final answer = showMathDialog(context, initial: _formula, block: true);
      await t.pumpAndSettle();
      final args = t.testTextInput.setClientArgs;
      expect(args, isNotNull);
      expect(args!['autofill'], isNull, reason: jsonEncode(args));
      final editable = find.descendant(of: find.byType(AlertDialog), matching: find.byType(EditableText));
      final state = t.state<EditableTextState>(editable);
      final paint = state.renderEditable;
      final controller = state.widget.controller;
      expect(controller.text, _formula);
      await close(t);
      await t.pump();
      await t.pump(const Duration(milliseconds: 40));
      void expectEmpty(String when) {
        expect(state.textEditingValue.text, isEmpty, reason: '$when: the retained field state');
        expect(controller.text, isEmpty, reason: '$when: its controller');
        expect(paint.text?.toPlainText() ?? '', isEmpty, reason: '$when: the text it last painted');
      }

      expectEmpty('while closing');
      await t.pumpAndSettle();
      expectEmpty('after closing');
      expect(find.byType(AlertDialog), findsNothing);
      await answer;
    });
  });
}
