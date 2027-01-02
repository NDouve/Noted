// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

import 'math_blocks.dart';
import 'note_codec.dart';

/// How a user creates equations (blocks and inline), and where tables are
/// offered.
///
/// - Block equation: `/equation` in the slash menu, or `$$` then a space at
///   the start of an empty line.
/// - Inline equation: type `$`, the LaTeX, then `$` again (`$x^2$`). The
///   closing `$` turns the text into an equation. A formula may not start or
///   end with a space, so prices such as "$5 and $10" are left alone.
/// - Table: `/table` in the slash menu (appflowy's own item).

/// `$` closes an inline equation.
final CharacterShortcutEvent inlineMathShortcut = CharacterShortcutEvent(
  key: r'turn $latex$ into an inline equation',
  character: r'$',
  handler: _closeInlineMath,
);

/// A space after `$$` on an empty line turns it into a block equation.
final CharacterShortcutEvent blockMathShortcut = CharacterShortcutEvent(
  key: r'turn $$ into a block equation',
  character: ' ',
  handler: _openBlockMath,
);

/// The slash menu: appflowy's items (text, headings, lists, table, ...) plus
/// the equation block.
final CharacterShortcutEvent noteSlashCommand = noteSlashCommandWith(
  SelectionMenuStyle.light,
);

/// The slash menu drawn with [style] (the app passes the theme's). Without
/// [images] it has no Image item: appflowy's image menu has an address field
/// that is neither private input nor behind the secure copy, so an encrypted
/// box doesn't offer it (invariant 3, 0247).
CharacterShortcutEvent noteSlashCommandWith(
  SelectionMenuStyle style, {
  bool images = true,
}) => customSlashCommand([
  for (final item in standardSelectionMenuItems)
    if (images || !item.keywords.contains('image')) item,
  mathMenuItem,
], style: style);

/// The slash-menu entry for a block equation.
final SelectionMenuItem mathMenuItem = SelectionMenuItem(
  getName: () => 'Equation',
  icon: (editorState, isSelected, style) => SelectionMenuIconWidget(
    icon: Icons.functions_rounded,
    isSelected: isSelected,
    style: style,
  ),
  keywords: ['equation', 'math', 'latex', 'formula'],
  handler: (editorState, _, context) async {
    final selection = editorState.selection;
    if (selection == null || !selection.isCollapsed) return;
    final node = editorState.getNodeAtPath(selection.end.path);
    final delta = node?.delta;
    if (node == null || delta == null || !_canHoldMathBlock(node)) return;
    final dialogContext = Navigator.of(context, rootNavigator: true).context;
    // A table cell holds one block, so a cell that has text gets an inline
    // equation at the caret instead.
    if (_inCell(node) && delta.isNotEmpty) {
      await insertMathInline(
        editorState,
        node,
        selection.end.offset,
        dialogContext,
      );
      return;
    }
    await _insertMathBlock(editorState, node, dialogContext);
  },
);

bool _inCell(Node node) => node.parent?.type == NoteFormat.tableCellType;

/// A block equation goes in the top-level line it replaces or follows, or
/// stands in for the text of a table cell.
bool _canHoldMathBlock(Node node) => node.path.length == 1 || _inCell(node);

/// Asks for a formula, then puts it in [node] at [offset] as an inline
/// equation.
@visibleForTesting
Future<void> insertMathInline(
  EditorState editor,
  Node node,
  int offset,
  BuildContext dialogContext,
) => givingCaretBack(editor, node, () async {
  if (!dialogContext.mounted) return;
  // Where the formula was put, and which, once it was.
  int? placed;
  String? stored;
  bool there() {
    final delta = node.delta;
    if (editor.isDisposed || node.parent == null || delta == null) return false;
    final at = placed;
    return at == null || at < delta.length && delta.slice(at, at + 1).firstOrNull?.attributes?[NoteFormat.formulaKey] == stored;
  }
  Future<void> put(String formula) async {
    if (!there() || formula == stored) return;
    final delta = node.delta!;
    stored = formula;
    final tx = editor.transaction;
    if (placed case final at? when formula.isEmpty) {
      placed = null;
      tx.deleteText(node, at, 1);
    } else if (placed case final at?) {
      tx.formatText(node, at, 1, {NoteFormat.formulaKey: formula});
    } else {
      final at = placed = math.min(offset, delta.length);
      tx.insertText(
        node,
        at,
        NoteFormat.inlineMathChar,
        attributes: {NoteFormat.formulaKey: formula},
      );
    }
    // The selection moves once the dialog is closed: it takes the keyboard.
    await editor.apply(tx, withUpdateSelection: false);
  }

  final formula = await showMathDialog(
    dialogContext,
    initial: '',
    block: false,
    editor: editor,
    store: (formula) {
      if (!there()) return false;
      unawaited(put(formula)); // applied at once
      return true;
    },
  );
  if (formula != null && (formula.isNotEmpty || placed != null)) await put(formula);
  if (stored == null || !there()) return;
  final caret = switch (placed) {
    final at? => at + 1,
    null => math.min(offset, node.delta!.length),
  };
  await editor.updateSelectionWithReason(Selection.collapsed(Position(path: node.path, offset: caret)));
});

/// Replaces [node] (when empty) or follows it with an equation block and a
/// fresh line, then asks for the formula. [dialogContext] has to outlive
/// [node]: the line it came from may be replaced.
Future<void> _insertMathBlock(
  EditorState editor,
  Node node,
  BuildContext dialogContext, {
  bool replaceLine = false,
}) async {
  final path = node.path;
  // A table cell has room for one block: the equation replaces its line and
  // no fresh line follows.
  final inCell = _inCell(node);
  final replace = inCell || replaceLine || (node.delta?.isEmpty ?? false);
  final at = replace ? path : path.next;
  final tx = editor.transaction;
  // The line is deleted last: a transaction moves the paths of its later steps
  // up for an earlier deletion, which put the equation above the line before.
  tx.insertNodes(at, [mathBlockNode(), if (!inCell) paragraphNode()]);
  if (replace) tx.deleteNode(node);
  tx.afterSelection = Selection.collapsed(Position(path: inCell ? at : at.next));
  await editor.apply(tx);
  final inserted = editor.getNodeAtPath(at);
  if (inserted != null && dialogContext.mounted) {
    unawaited(editMathBlock(dialogContext, editor, inserted, isNew: true));
  }
}

Future<bool> _openBlockMath(EditorState editor) async {
  final selection = editor.selection;
  if (selection == null || !selection.isCollapsed) return false;
  final node = editor.getNodeAtPath(selection.end.path);
  final delta = node?.delta;
  if (node == null ||
      delta == null ||
      node.type != ParagraphBlockKeys.type ||
      !_canHoldMathBlock(node) ||
      selection.end.offset != 2 ||
      delta.toPlainText() != r'$$') {
    return false;
  }
  final context = node.context;
  if (context == null) return false;
  // The root navigator outlives the line that is about to be replaced.
  final dialogContext = Navigator.of(context, rootNavigator: true).context;
  await _insertMathBlock(editor, node, dialogContext, replaceLine: true);
  return true;
}

Future<bool> _closeInlineMath(EditorState editor) async {
  final selection = editor.selection;
  if (selection == null || !selection.isCollapsed) return false;
  final node = editor.getNodeAtPath(selection.end.path);
  final delta = node?.delta;
  if (node == null || delta == null) return false;
  final end = selection.end.offset;
  final before = delta.toPlainText().substring(0, end);
  final open = before.lastIndexOf(r'$');
  if (open < 0) return false;
  final formula = before.substring(open + 1);
  // Empty (`$$`), padded with spaces, or containing an equation already: not
  // an equation, so the `$` is typed as is.
  if (formula.isEmpty ||
      formula.trim() != formula ||
      formula.contains(NoteFormat.inlineMathChar)) {
    return false;
  }
  await editor.apply(
    editor.transaction
      ..replaceText(
        node,
        open,
        end - open,
        NoteFormat.inlineMathChar,
        attributes: {NoteFormat.formulaKey: formula},
      )
      ..afterSelection = Selection.collapsed(
        Position(path: node.path, offset: open + 1),
      ),
  );
  return true;
}
