// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show IncomingFile;
import 'package:noted_core/noted_core.dart';

import 'note_clipboard.dart';
import 'note_codec.dart';
import 'note_commands.dart';
import 'note_link.dart';

/// Ctrl+V. In this order: an image becomes an image box beside the note, the
/// blocks of a copy made in Noted, the clipboard's HTML, a grid of
/// tab-separated cells, plain text.
final CommandShortcutEvent notePasteCommand = pasteCommand.copyWith(
  handler: (editor) {
    if (editor.selection == null) return KeyEventResult.ignored;
    final target = NoteCommandFocus.active.value;
    unawaited(_paste(WeakReference(editor), target == null ? null : WeakReference(target)));
    return KeyEventResult.handled;
  },
);

/// Ctrl+Shift+V: the clipboard's text and nothing else.
final CommandShortcutEvent notePastePlainCommand = pasteTextWithoutFormattingCommand.copyWith(
  handler: (editor) {
    if (editor.selection == null) return KeyEventResult.ignored;
    unawaited(_pastePlain(WeakReference(editor)));
    return KeyEventResult.handled;
  },
);

// The editor and the note stay weakly held across the clipboard waits, so a box
// that locks meanwhile is not kept alive by them (invariant 3).
Future<void> _paste(WeakReference<EditorState> weak, WeakReference<NoteCommandTarget>? weakTarget) async {
  final images = await clipboardImages();
  AppFlowyClipboardData? data;
  String? html;
  if (images.isNotEmpty && weakTarget != null) {
    // Office programs put a picture of the copied text beside it.
    html = await _html();
    data = html == null ? null : await AppFlowyClipboard.getData();
    if (html == null || (data?.text ?? '').trim().isEmpty) {
      _insertImages(images, weak.target, weakTarget.target);
      return;
    }
  }
  data ??= await AppFlowyClipboard.getData();
  final text = data.text;
  final copied = NoteClipboard.blocksFor(text);
  if (copied == null) html ??= data.html ?? await _html();

  final editor = weak.target;
  if (editor == null || editor.isDisposed || editor.selection == null) return;
  final blocks = copied ?? _blocksOf(html, text);
  await _asOneStep(editor, () async {
    if (blocks != null && blocks.isNotEmpty) {
      await insertBlocks(editor, blocks);
    } else if (text != null && text.isNotEmpty) {
      await editor.pastePlainText(text);
    }
  });
}

Future<void> _pastePlain(WeakReference<EditorState> weak) async {
  final text = (await AppFlowyClipboard.getData()).text;
  final editor = weak.target;
  if (editor == null || editor.isDisposed || text == null || text.isEmpty) return;
  await _asOneStep(editor, () => editor.pastePlainText(text));
}

Future<String?> _html() async {
  try {
    final html = await NoteClipboard.readHtml();
    return html == null || html.trim().isEmpty ? null : html;
  } on Object {
    return null;
  }
}

void _insertImages(List<IncomingFile> images, EditorState? editor, NoteCommandTarget? target) {
  if (target == null) return;
  // Only into the note that still has this editor (not locked, gone or
  // read-only meanwhile, even if not yet collected).
  if (editor != null && !editor.isDisposed && identical(target.commandEditor, editor)) {
    target.insertFilesBeside(images);
  } else {
    linkLog('paste image skipped: the note was locked, gone or not focused');
  }
}

/// One Undo takes back what [change] does, and nothing typed just before it.
Future<void> _asOneStep(EditorState editor, Future<void> Function() change) async {
  void seal() {
    final steps = editor.undoManager.undoStack;
    if (steps.isNonEmpty) steps.last.seal();
  }

  seal();
  await change();
  if (!editor.isDisposed) seal();
}

/// The blocks for a clipboard with [html] and [text], or null to paste [text]
/// as it is.
List<Object?>? _blocksOf(String? html, String? text) {
  final hasText = text != null && text.trim().isNotEmpty;
  if (html != null) {
    final blocks = htmlToNoteBlocks(html);
    if (blocks != null && blocks.isNotEmpty) {
      if (!hasText) return blocks;
      // Without any formatting the text itself is the better copy: it has the
      // empty lines too.
      if (blocks.any(_formatted) && noteBlocksTextLength(blocks) >= plainCopyTextLength(text)) return blocks;
    }
  }
  if (!hasText) return null;
  final grid = tabSeparatedGrid(text);
  // A table's cell is cut at a length; such a text is pasted as it is.
  if (grid == null || grid.any((row) => row.any((cell) => cell.length * 3 > noteCellMaxBytes))) return null;
  return [noteTable(grid)];
}

bool _formatted(Map<String, Object?> block) {
  if (block['type'] != ParagraphBlockKeys.type) return true;
  final delta = (block['data']! as Map)['delta'] as List;
  return delta.any((op) => (op as Map)['attributes'] != null);
}

/// Puts [blocks] (as the note stores them) at [editor]'s caret, in place of
/// the selection, and the caret after them.
///
/// A single line of text goes into the line the caret is in. Otherwise that
/// line is split: a paragraph at either end of [blocks] joins its half, any
/// other block stays one. In a table cell text becomes lines of the cell, a
/// table fills the cells from this one on if it fits, and else goes below the
/// table.
Future<void> insertBlocks(EditorState editor, List<Object?> blocks) async {
  final nodes = [
    for (final b in jsonDecode(jsonEncode(blocks)) as List) Node.fromJson(Map<String, Object>.from(b as Map)),
  ];
  if (nodes.isEmpty) return;
  if (nodes.length == 1 && nodes.first.type == TableBlockKeys.type && await _fillCells(editor, nodes.first)) return;

  final selection = await editor.deleteSelectionIfNeeded();
  if (selection == null) return;
  final line = editor.getNodeAtPath(selection.end.path);
  final delta = line?.delta;
  if (line == null || delta == null) return;
  final offset = selection.end.offset.clamp(0, delta.length);
  final tx = editor.transaction;

  final table = line.parent?.type == NoteFormat.tableCellType
      ? line.findParent((n) => n.type == TableBlockKeys.type)
      : null;
  if (table != null) {
    final text = _lines(nodes);
    if (text != null) {
      _insertText(tx, line, offset, text);
    } else {
      final at = table.path.next;
      tx
        ..insertNodes(at, nodes)
        ..afterSelection = _endOf(nodes, at) ?? Selection.collapsed(selection.end);
    }
    await editor.apply(tx);
    return;
  }

  final isEmpty = delta.isEmpty && line.children.isEmpty;
  if (nodes.length == 1 && _isText(nodes.first) && !(isEmpty && line.type == ParagraphBlockKeys.type)) {
    _insertText(tx, line, offset, nodes.first.delta!);
    await editor.apply(tx);
    return;
  }

  // A list item can't hold a table or an equation: they go after the whole list.
  final outside = line.path.length > 1 && nodes.any((n) => !_isTextTree(n));
  final before = delta.slice(0, offset);
  final after = delta.slice(offset);

  if (outside && (before.isEmpty || after.isNotEmpty)) {
    // The line stays as it is: a half of it would leave the list.
    final at = [line.path.first + 1];
    var caret = _endOf(nodes, at);
    if (caret == null) {
      nodes.add(paragraphNode());
      caret = _at([at.first + nodes.length - 1], 0);
    }
    tx
      ..insertNodes(at, nodes)
      ..afterSelection = caret;
    await editor.apply(tx);
    return;
  }

  if (before.isEmpty && !isEmpty) {
    // The caret is at the start of the line: the blocks go above it.
    var caret = 0;
    if (_isParagraph(nodes.last)) {
      final last = nodes.removeLast().delta!;
      caret = last.length;
      tx.updateNode(line, {
        blockComponentDelta:
            (Delta()
                  ..addAll(last)
                  ..addAll(after))
                .toJson(),
      });
    }
    if (nodes.isNotEmpty) tx.insertNodes(line.path, nodes);
    tx.afterSelection = _at([...line.path]..last += nodes.length, caret);
    await editor.apply(tx);
    return;
  }

  final replaced = isEmpty && !(line.type != ParagraphBlockKeys.type && _isParagraph(nodes.first));
  if (!replaced) {
    final head = Delta()..addAll(before);
    if (_isParagraph(nodes.first)) head.addAll(nodes.removeAt(0).delta!);
    tx.updateNode(line, {blockComponentDelta: head.toJson()});
  }
  final at = replaced ? line.path : (outside ? [line.path.first] : line.path).next;

  // What is nested under the line follows its second half.
  final nested = after.isEmpty ? const <Node>[] : line.children.toList();
  Selection? caret;
  if (after.isNotEmpty) {
    if (_isParagraph(nodes.last)) {
      final last = nodes.last.delta!;
      caret = _at([...at]..last += nodes.length - 1, last.length);
      nodes.last.updateAttributes({
        blockComponentDelta:
            (Delta()
                  ..addAll(last)
                  ..addAll(after))
                .toJson(),
      });
    } else {
      nodes.add(Node(type: line.type, attributes: {...line.attributes, blockComponentDelta: after.toJson()}));
      caret = _at([...at]..last += nodes.length - 1, 0);
    }
  } else {
    caret = _endOf(nodes, at);
    if (caret == null) {
      // After a table or a divider: the next line, or a new one.
      final next = outside ? editor.document.root.children.elementAtOrNull(at.first) : line.next;
      if (next?.delta == null) nodes.add(paragraphNode());
      caret = _at([...at]..last += next?.delta == null ? nodes.length - 1 : nodes.length, 0);
    }
  }
  for (final child in nested) {
    nodes.last.insert(child.deepCopy());
  }
  tx.insertNodes(at, nodes);
  if (nested.isNotEmpty) tx.deleteNodes(nested);
  if (replaced) tx.deleteNode(line);
  tx.afterSelection = caret;
  await editor.apply(tx);
}

Selection _at(Path path, int offset) => Selection.collapsed(Position(path: path, offset: offset));

/// The end of the text of the last of [nodes], put at [path] on; null if that
/// is no text.
Selection? _endOf(List<Node> nodes, Path path) {
  var at = [...path]..last += nodes.length - 1;
  var last = nodes.last;
  while (last.children.isNotEmpty && last.type != TableBlockKeys.type) {
    at = [...at, last.children.length - 1];
    last = last.children.last;
  }
  final delta = last.delta;
  return delta == null ? null : _at(at, delta.length);
}

void _insertText(Transaction tx, Node line, int offset, Delta text) => tx
  ..insertTextDelta(line, offset, text)
  ..afterSelection = _at(line.path, offset + text.length);

bool _isText(Node node) => node.delta != null && node.children.isEmpty;
bool _isParagraph(Node node) => node.type == ParagraphBlockKeys.type && _isText(node);
bool _isTextTree(Node node) => node.delta != null && node.children.every(_isTextTree);

/// The text of [nodes] with a line break between two, or null if one is no text.
Delta? _lines(List<Node> nodes) {
  if (!nodes.every(_isTextTree)) return null;
  final out = Delta();
  void add(Node node) {
    if (out.isNotEmpty) out.insert('\n');
    out.addAll(node.delta!);
    node.children.forEach(add);
  }

  nodes.forEach(add);
  return out;
}

/// Pastes the cells of [source] over those of the table the caret is in, from
/// its cell on. False (and nothing is done) if it is in none, or [source]
/// reaches past its edge.
Future<bool> _fillCells(EditorState editor, Node source) async {
  final caret = editor.selection?.normalized;
  final line = caret == null ? null : editor.getNodeAtPath(caret.start.path);
  final cell = line?.parent;
  final table = cell?.parent;
  if (cell?.type != NoteFormat.tableCellType || table?.type != TableBlockKeys.type) return false;

  Map<(int, int), Node> cellsOf(Node table) => {
    for (final c in table.children)
      if ((c.attributes[NoteFormat.rowPosition], c.attributes[NoteFormat.colPosition]) case (final int r, final int c_))
        (r, c_): c,
  };

  final from = cell!.attributes;
  final row = from[NoteFormat.rowPosition], col = from[NoteFormat.colPosition];
  if (row is! int || col is! int) return false;
  final targets = cellsOf(table!);
  final sources = cellsOf(source);
  if (sources.keys.any((at) => !targets.containsKey((at.$1 + row, at.$2 + col)))) return false;

  final tx = editor.transaction;
  var end = 0;
  sources.forEach((at, from) {
    final to = targets[(at.$1 + row, at.$2 + col)]!;
    final nodes = from.children.isEmpty ? [paragraphNode()] : [for (final n in from.children) n.deepCopy()];
    if (identical(to, cell)) end = nodes.last.delta?.length ?? 0;
    tx.insertNodes([...to.path, to.children.length], nodes);
    tx.deleteNodes(to.children.toList());
  });
  final path = [...cell.path, (sources[(0, 0)]?.children.length ?? 1).clamp(1, 1 << 20) - 1];
  tx.afterSelection = _at(path, end);
  await editor.apply(tx);
  return true;
}
