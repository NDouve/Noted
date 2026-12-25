// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

import 'note_codec.dart';
import 'note_editor_state.dart';

/// Copying from a note, and what the clipboard holds besides its plain text.
abstract final class NoteClipboard {
  /// The clipboard's HTML, or null. The app sets it, as it does
  /// `FileClipboard.read`; without it only plain text is pasted.
  static Future<String?> Function() readHtml = () async => null;

  /// The blocks of the last copy from a note that is not encrypted, as JSON,
  /// and the plain text that went to the clipboard with them.
  static ({String text, String blocks})? _copied;

  /// What is kept (tests).
  @visibleForTesting
  static ({String text, String blocks})? get debugCopied => _copied;

  /// The blocks of the last copy if [clipboardText] is still its text; if it is
  /// not, they are let go.
  static List<Object?>? blocksFor(String? clipboardText) {
    final copied = _copied;
    if (copied == null) return null;
    if (copied.text != clipboardText) {
      _copied = null;
      return null;
    }
    return jsonDecode(copied.blocks) as List<Object?>;
  }

  /// Copies [editor]'s selection. False if there is nothing to copy.
  static bool copySelection(EditorState editor) {
    final selection = editor.selection?.normalized;
    if (selection == null || selection.isCollapsed) return false;
    // An encrypted box copies through its own handler and never gets here; if
    // it did, nothing of it may be kept (invariant 3).
    final options = editor is NoteEditorState ? editor.options : null;
    if (options != null && (options.copyHandler != null || options.privateInput)) return false;
    final blocks = selectedBlocks(editor, selection);
    final text = blocksText(blocks);
    if (text.isEmpty) return false;
    _copied = (text: text, blocks: jsonEncode(blocks));
    AppFlowyClipboard.setData(text: text);
    return true;
  }
}

/// Ctrl+C: the text, and the blocks for a paste into a note.
final CommandShortcutEvent noteCopyCommand = copyCommand.copyWith(
  handler: (editor) {
    final selection = editor.selection;
    if (selection == null || selection.isCollapsed) return KeyEventResult.ignored;
    NoteClipboard.copySelection(editor);
    return KeyEventResult.handled;
  },
);

/// Ctrl+X: like [noteCopyCommand], then the selection is deleted. Without a
/// selection it cuts the line, as the editor does.
final CommandShortcutEvent noteCutCommand = cutCommand.copyWith(
  handler: (editor) {
    final selection = editor.selection;
    if (selection == null || selection.isCollapsed) return cutCommand.handler(editor);
    NoteClipboard.copySelection(editor);
    deleteSelectedContent(editor);
    return KeyEventResult.handled;
  },
);

/// The data of a block that a copy takes along. Anything else (a mark another
/// box type puts on its blocks) stays behind.
const Set<String> _blockData = {
  'delta', 'level', 'checked', 'align', 'url', 'width', 'height', //
  NoteFormat.formulaKey,
  'colsLen', 'rowsLen', 'colDefaultWidth', 'rowDefaultHeight', 'colMinimumWidth', 'borderWidth',
};

/// The blocks of [editor] in [selection], as the note stores them. Of a block
/// at an end only the selected text. A table that is selected whole stays one;
/// of any other the selected cells become lines.
List<Map<String, Object?>> selectedBlocks(EditorState editor, Selection selection) {
  final start = selection.start;
  final end = selection.end;

  bool from(Path path) => path >= start.path || path.equals(start.path);
  bool upTo(Path path) => path <= end.path || path.equals(end.path);
  bool within(Path path, Path parent) => path.length > parent.length && path.sublist(0, parent.length).equals(parent);

  Map<String, Object?> json(Node node) {
    final data = {
      for (final MapEntry(:key, :value) in node.attributes.entries)
        if (_blockData.contains(key)) key: value,
    };
    final delta = node.delta;
    if (delta != null) {
      data['delta'] = delta
          .slice(
            node.path.equals(start.path) ? start.offset.clamp(0, delta.length) : 0,
            node.path.equals(end.path) ? end.offset.clamp(0, delta.length) : delta.length,
          )
          .toJson();
    }
    return {'type': node.type, 'data': data};
  }

  bool whole(Node table) {
    if (table.children.isEmpty) return true;
    final first = table.children.first.children.firstOrNull;
    final last = table.children.last.children.lastOrNull;
    final fromStart =
        !within(start.path, table.path) || (first != null && start.path.equals(first.path) && start.offset == 0);
    final toEnd =
        !within(end.path, table.path) ||
        (last != null && end.path.equals(last.path) && end.offset >= (last.delta?.length ?? 0));
    // One cell with all of its text is that text.
    return fromStart && toEnd && !(table.children.length == 1 && within(start.path, table.path));
  }

  final out = <Map<String, Object?>>[];
  void take(Node node, List<Object?> into) {
    final inside = from(node.path) && upTo(node.path);
    final reached = inside || within(start.path, node.path) || within(end.path, node.path);
    if (!reached) return;
    if (node.type == TableBlockKeys.type) {
      if (whole(node)) {
        into.add({
          ...json(node),
          'children': [
            for (final cell in node.children)
              {
                'type': cell.type,
                'data': {...cell.attributes},
                'children': [
                  for (final block in cell.children)
                    {
                      'type': block.type,
                      'data': {...block.attributes}..remove(NoteFormat.formulaValueKey),
                    },
                ],
              },
          ],
        });
        return;
      }
      for (final cell in node.children) {
        for (final block in cell.children) {
          take(block, into);
        }
      }
      return;
    }
    if (!inside) {
      for (final child in node.children) {
        take(child, into);
      }
      return;
    }
    final block = json(node);
    final children = <Object?>[];
    for (final child in node.children) {
      take(child, children);
    }
    into.add({...block, if (children.isNotEmpty) 'children': children});
  }

  for (final node in editor.document.root.children) {
    take(node, out);
  }
  return out;
}

/// [blocks] as the plain text of a copy: a line per block, an equation as its
/// LaTeX, a table as rows with tabs, as spreadsheets read them.
String blocksText(List<Map<String, Object?>> blocks) {
  final lines = <String>[];

  String delta(Map<Object?, Object?> data) => [
    for (final op in (data['delta'] as List?) ?? const [])
      if (op case {'attributes': {NoteFormat.formulaKey: final String formula}})
        '\$$formula\$'
      else if (op case {'insert': final String text})
        text,
  ].join();

  String cell(Map<Object?, Object?> node) {
    final text = [for (final b in (node['children'] as List?) ?? const []) ?_line(b as Map, delta)].join('\n');
    if (!text.contains(RegExp('[\t\r\n]')) && !text.startsWith('"')) return text;
    return '"${text.replaceAll('"', '""')}"';
  }

  void add(Map<Object?, Object?> block) {
    if (block['type'] == TableBlockKeys.type) {
      final rows = <int, Map<int, String>>{};
      for (final c in (block['children'] as List).cast<Map<Object?, Object?>>()) {
        final data = c['data']! as Map;
        final row = data[NoteFormat.rowPosition], col = data[NoteFormat.colPosition];
        if (row is int && col is int) (rows[row] ??= {})[col] = cell(c);
      }
      for (final r in rows.keys.toList()..sort()) {
        final row = rows[r]!;
        lines.add([for (final c in row.keys.toList()..sort()) row[c]!].join('\t'));
      }
      return;
    }
    final line = _line(block, delta);
    if (line != null) lines.add(line);
    for (final child in (block['children'] as List?) ?? const []) {
      add(child as Map);
    }
  }

  blocks.forEach(add);
  if (lines.isEmpty && blocks.any((b) => b['type'] == DividerBlockKeys.type)) return '---';
  return lines.join('\n');
}

String? _line(Map<Object?, Object?> block, String Function(Map<Object?, Object?>) delta) {
  final data = (block['data'] ?? const {}) as Map<Object?, Object?>;
  if (block['type'] == NoteFormat.mathBlockType) return '\$\$${data[NoteFormat.formulaKey] ?? ''}\$\$';
  return data['delta'] == null ? null : delta(data);
}
