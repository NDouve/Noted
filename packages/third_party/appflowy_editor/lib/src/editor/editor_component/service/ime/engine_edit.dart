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

/// How far [to] is from [from], two for each character typed or deleted. Used
/// to tell which of the values it was given the engine edited: it sends the
/// result only. What it seldom does by itself costs one more: a deletion (the
/// editor handles the Backspace key), an edit away from the caret, and the same
/// value again.
int engineEditCost(TextEditingValue from, TextEditingValue to) {
  if (from == to) {
    return 3;
  }
  if (from.text == to.text) {
    return 2;
  }
  final edit = engineEditBetween(from, to);
  final removed = edit.end - edit.start;
  if (_covers(from.composing, edit) || _covers(from.selection, edit)) {
    // A composition or a selection is replaced whole.
    return 2 * math.max(1, edit.inserted.length);
  }
  final caret = from.selection.extentOffset;
  final atCaret = edit.start == caret || edit.end == caret;

  return 2 * (removed + edit.inserted.length) +
      (atCaret ? 0 : 1) +
      (edit.inserted.isEmpty ? 1 : 0);
}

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
  if (diff.deleted.isEmpty) {
    // In a run of equal characters only the caret tells where it was typed.
    final at = caret - diff.inserted.length;
    if (at >= 0 && at <= from.text.length) {
      final inserted = to.text.substring(at, caret);
      if (from.text.replaceRange(at, at, inserted) == to.text) {
        return (start: at, end: at, inserted: inserted);
      }
    }
  }

  return (start: start, end: end, inserted: diff.inserted);
}

bool _covers(TextRange range, EngineEdit edit) =>
    _isRange(range) && range.start <= edit.start && edit.end <= range.end;

bool _isRange(TextRange range) => range.isValid && !range.isCollapsed;

/// The edit that made [value] of [base], done to [onto] at its own caret: what
/// the same keys would have given had the engine already had [onto].
///
/// Typed text goes in at the caret (over the selection, if there is one). A
/// Backspace deletes the character before the caret, or the leading space at
/// the start of the line, as it does there. Longer deletions are only
/// done where [onto] holds the same text. A moved caret is not taken over.
///
/// With [compositionLasts] a composition survives new text from the editor, as
/// on the desktop; the keyboards of phones start a new one.
TextEditingValue rebaseEngineEdit({
  required TextEditingValue base,
  required TextEditingValue value,
  required TextEditingValue onto,
  required bool compositionLasts,
}) {
  final composes = _isRange(value.composing);
  if (base.text == value.text) {
    return composes ? onto : onto.copyWith(composing: TextRange.empty);
  }

  var edit = engineEditBetween(base, value);
  int start;
  int end;
  if (compositionLasts &&
      _isRange(onto.composing) &&
      !_isRange(base.composing) &&
      edit.inserted.isNotEmpty) {
    // The composition began before the engine had the editor's text and went
    // on, or was committed, after it: this is its text now.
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
    if (removed.isEmpty) {
      start = end = math.max(start, math.min(1, length));
    } else if (onto.text.substring(start, end) != removed) {
      end = caret;
      final backspace = edit.inserted.isEmpty &&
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
      (value.selection.extentOffset - edit.start)
          .clamp(0, edit.inserted.length);
  var composing = TextRange.empty;
  if (composes) {
    final from = start + value.composing.start - edit.start;
    final to = start + value.composing.end - edit.start;
    final clamped = TextRange(
      start: from.clamp(math.min(1, text.length), text.length),
      end: to.clamp(0, text.length),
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
