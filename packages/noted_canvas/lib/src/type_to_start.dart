// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

/// Holds what is typed on a page that has no note yet (0318).
///
/// A text input connection rather than the key events' characters: a dead key
/// and an input method only work with one open. And it is the canvas's own, not
/// the new note's, because the note is made at the first finished character and
/// its editor takes the keyboard a frame later: until then what is typed still
/// comes here, the box holds it, and the editor takes all of it. The note is not
/// made while text is being composed: moving the connection then would break it.
class TypeToStart with TextInputClient {
  TypeToStart({required this.onText, required this.onClosed});

  /// The text changed.
  final VoidCallback onText;

  /// The system closed the connection.
  final VoidCallback onClosed;

  TextInputConnection? _connection;
  TextEditingValue _value = TextEditingValue.empty;

  /// What has been typed; the Enters before it make no note.
  String get text => _value.text.replaceAll('\r\n', '\n').replaceFirst(RegExp(r'^[\r\n]+'), '');

  /// Whether an input method is composing part of [text].
  bool get composing => _value.composing.isValid && !_value.composing.isCollapsed;

  void attach(BuildContext context) {
    _connection = TextInput.attach(
      this,
      TextInputConfiguration(
        viewId: View.of(context).viewId,
        inputType: TextInputType.multiline,
        inputAction: TextInputAction.newline,
        textCapitalization: TextCapitalization.sentences,
        keyboardAppearance: Theme.of(context).brightness,
      ),
    )
      ..setEditingState(_value)
      ..show();
  }

  /// Where the input method shows its candidates: [caret] in [area].
  void place(RenderBox area, Rect caret) {
    final c = _connection;
    if (c == null || !c.attached || !area.hasSize) return;
    c
      ..setEditableSizeAndTransform(area.size, area.getTransformTo(null))
      ..setCaretRect(caret)
      ..setComposingRect(caret);
  }

  /// Backspace, for the time the keys don't reach the text input.
  void deleteBack() {
    if (_value.text.isEmpty) return;
    final text = _value.text.characters.skipLast(1).toString();
    _value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    _connection?.setEditingState(_value);
    onText();
  }

  /// Does nothing to a connection another client has taken over.
  void close() {
    _connection?.close();
    _connection = null;
  }

  @override
  TextEditingValue get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    if (_connection == null) return;
    _value = value;
    onText();
  }

  // Enter arrives in the text too.
  @override
  void performAction(TextInputAction action) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {
    _connection = null;
    onClosed();
  }
}
