// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Noted patch (PATCHES.md, 10): what the platform's text input did to a line,
// worked out from the values it sends, and the same edit done to another
// version of the line. Values are as the engine holds them: the line's text
// after one leading space.

import 'dart:math' as math;

import 'package:appflowy_editor/src/editor/editor_component/service/ime/text_diff.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

/// The text between [start] and [end] of a value became [inserted].
typedef EngineEdit = ({int start, int end, String inserted});

/// The edit that made [to] of [from].
EngineEdit engineEditBetween(TextEditingValue from, TextEditingValue to) {
  final caret = math.max(0, to.selection.extentOffset);
  final diff = getDiff(from.text, to.text, caret);
  final start = diff.start;
  final end = start + diff.deleted.length;
  final selection = from.selection;
  if (_covers(selection, (start: start, end: end, inserted: ''))) {
    // The diff leaves out what the typed text shares with the selected text.
    final tail = from.text.length - selection.end;
    if (to.text.length - tail >= selection.start) {
      return (
        start: selection.start,
        end: selection.end,
        inserted: to.text.substring(selection.start, to.text.length - tail),
      );
    }
  }
  return (start: start, end: end, inserted: diff.inserted);
}

bool _covers(TextRange range, EngineEdit edit) =>
    _isRange(range) && range.start <= edit.start && edit.end <= range.end;

bool _isRange(TextRange range) => range.isValid && !range.isCollapsed;

/// The step from [base] to [value] in the composition [onto] still has, as an
/// edit that replaces all of it. Null if it is not one.
EngineEdit? _compositionStep(
  TextEditingValue base,
  TextEditingValue value,
  TextEditingValue onto,
  bool compositionLasts,
) {
  if (!_isRange(onto.composing)) {
    return null;
  }
  if (!_isRange(base.composing)) {
    // It began before the engine had the editor's text and went on, or was
    // committed, after it.
    final edit = engineEditBetween(base, value);

    return compositionLasts && edit.inserted.isNotEmpty ? edit : null;
  }
  final whole = _composedOver(base, value);
  if (whole == null) {
    return null;
  }
  final goesOn = _isRange(value.composing)
      ? value.composing.start == whole.start
      : compositionLasts;

  return goesOn ? whole : null;
}

/// The edit that made [value] of [base] as one of all of [base]'s composition.
EngineEdit? _composedOver(TextEditingValue base, TextEditingValue value) {
  final TextRange(:start, :end) = base.composing;
  final to = value.text.length - (base.text.length - end);
  if (to < start ||
      !value.text.startsWith(base.text.substring(0, start)) ||
      !value.text.endsWith(base.text.substring(end))) {
    return null;
  }

  return (start: start, end: end, inserted: value.text.substring(start, to));
}

/// The edit that made [value] of [base], done to [onto] at its own caret: what
/// the same keys would have given had the engine already had [onto].
///
/// Typed text goes in at the caret (over the selection, if there is one). A
/// Backspace deletes the character before the caret, or the leading space at
/// the start of the line, as it does there; so does one of a selection that
/// [onto] no longer has, as it was replaced before. Longer deletions are only
/// done where [onto] holds the same text. A moved caret is not taken over.
///
/// With [compositionLasts] a composition survives new text from the editor, as
/// on the desktop: what the engine composes next replaces it. The keyboards of
/// phones start a new one.
TextEditingValue rebaseEngineEdit({
  required TextEditingValue base,
  required TextEditingValue value,
  required TextEditingValue onto,
  required bool compositionLasts,
}) {
  final composes = _isRange(value.composing);
  // The selected text typed again looks like a caret moved to its end.
  final typedAgain = _isRange(base.selection) &&
      value.selection.isCollapsed &&
      value.selection.extentOffset == base.selection.end;
  if (base.text == value.text && !typedAgain) {
    return composes ? onto : onto.copyWith(composing: TextRange.empty);
  }

  var edit = engineEditBetween(base, value);
  // Where the text put in begins in [value].
  var from = edit.start;
  if (_isRange(base.composing) && !_isRange(onto.composing)) {
    // The engine went back to a step of a composition that is over: what it
    // replaced that with is new text, and so is what it added to it.
    final whole = _composedOver(base, value);
    if (whole != null && !(edit.start == edit.end && edit.start == whole.end)) {
      edit = (start: whole.end, end: whole.end, inserted: whole.inserted);
      from = whole.start;
    }
  }
  int start;
  int end;
  final composed = _compositionStep(base, value, onto, compositionLasts);
  if (composed != null) {
    edit = composed;
    from = edit.start;
    start = onto.composing.start;
    end = onto.composing.end;
  } else if (_isRange(onto.selection)) {
    start = onto.selection.start;
    end = onto.selection.end;
  } else {
    final caret = onto.selection.extentOffset;
    final shift = caret - base.selection.extentOffset;
    final length = onto.text.length;
    start = (edit.start + shift).clamp(0, length);
    end = (edit.end + shift).clamp(0, length);
    final removed = base.text.substring(edit.start, edit.end);
    // The engine still has a selection that the editor no longer has: it was
    // replaced, or left. Only what was typed counts, or one Backspace.
    final selected = _isRange(base.selection) &&
        edit.start == base.selection.start &&
        edit.end == base.selection.end;
    if (selected && edit.inserted.isNotEmpty) {
      start = end = caret;
    } else if (removed.isEmpty) {
      start = end = math.max(start, math.min(1, length));
    } else if (selected || onto.text.substring(start, end) != removed) {
      end = caret;
      final backspace = selected ||
          edit.inserted.isEmpty &&
              removed.characters.length == 1 &&
              edit.end == base.selection.extentOffset;
      start = backspace
          ? CharacterBoundary(onto.text).getLeadingTextBoundaryAt(caret - 1) ??
              caret
          : caret;
    }
  }

  final text = onto.text.replaceRange(start, end, edit.inserted);
  final caret = start +
      (value.selection.extentOffset - from).clamp(0, edit.inserted.length);
  var composing = TextRange.empty;
  if (composes) {
    final clamped = TextRange(
      start: (start + value.composing.start - from)
          .clamp(math.min(1, text.length), text.length),
      end: (start + value.composing.end - from).clamp(0, text.length),
    );
    if (clamped.start < clamped.end) {
      composing = clamped;
    }
  }

  return TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: caret),
    composing: composing,
  );
}
