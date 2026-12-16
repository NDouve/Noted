// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:re_editor/re_editor.dart';

/// Whether [text] indents with tabs: its first indented line starts with a
/// tab. Text with no indented line, or one that indents with spaces, doesn't.
bool textIndentsWithTabs(String text) {
  for (final line in text.split('\n')) {
    if (line.isEmpty) continue;
    final c = line.codeUnitAt(0);
    if (c == 0x09) return true;
    if (c == 0x20) return false;
  }
  return false;
}

/// Indents the selected lines of [c] (or inserts the indent at the caret):
/// two spaces, or a tab when the text already indents with tabs.
void indentSelection(CodeLineEditingController c) {
  if (textIndentsWithTabs(c.text)) {
    _tabShift(c, outdent: false);
  } else {
    c.applyIndent();
  }
}

/// Removes one level of indent from the selected lines of [c].
void outdentSelection(CodeLineEditingController c) {
  if (textIndentsWithTabs(c.text)) {
    _tabShift(c, outdent: true);
  } else {
    c.applyOutdent();
  }
}

void _tabShift(CodeLineEditingController c, {required bool outdent}) {
  final sel = c.selection;
  if (!outdent && (sel.isCollapsed || (sel.isSameLine && !(sel.startOffset == 0 && sel.endOffset == c.endLine.length)))) {
    c.replaceSelection('\t');
    return;
  }
  final lines = c.codeLines;
  final first = sel.startIndex;
  // A selection that ends at the start of a line leaves that line alone.
  final last = sel.endIndex > first && sel.endOffset == 0 ? sel.endIndex - 1 : sel.endIndex;
  final next = CodeLines.from(lines);
  final delta = <int, int>{};
  var changed = false;
  for (var i = first; i <= last; i++) {
    final old = lines[i].text;
    final String text;
    if (!outdent) {
      text = '\t$old';
    } else if (old.startsWith('\t')) {
      text = old.substring(1);
    } else {
      var n = 0;
      while (n < 2 && n < old.length && old.codeUnitAt(n) == 0x20) {
        n++;
      }
      text = old.substring(n);
    }
    if (text == old) continue;
    changed = true;
    delta[i] = text.length - old.length;
    next[i] = lines[i].copyWith(text: text);
  }
  if (!changed) return;
  int shift(int index, int offset) {
    final d = delta[index];
    if (d == null || offset == 0) return offset;
    return (offset + d).clamp(0, next[index].length);
  }

  c.runRevocableOp(() {
    c.value = c.value.copyWith(
      codeLines: next,
      selection: sel.copyWith(
        baseOffset: shift(sel.baseIndex, sel.baseOffset),
        extentOffset: shift(sel.extentIndex, sel.extentOffset),
      ),
    );
  });
}
