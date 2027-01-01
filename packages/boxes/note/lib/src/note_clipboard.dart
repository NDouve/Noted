// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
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

  /// Reads the number of the clipboard's last change; its null says that the
  /// clipboard isn't Noted's. Another program can copy the same text with
  /// another link: only an unchanged number says that the clipboard still holds
  /// the copy of a note. The app sets it. It is null itself where the platform
  /// has no such number (a browser, Linux): there the same text without HTML is
  /// taken for the copy, as Noted never writes HTML.
  static Future<int?> Function()? changeCount;

  /// The blocks of the last copy from a note that is not encrypted, as JSON,
  /// the plain text that went to the clipboard with them, and what
  /// [changeCount] read after that.
  static ({String text, String blocks, int? change})? _copied;

  // The last copy and its text, until it is known whether its blocks are kept.
  static ({String text, Future<Object?> done})? _copying;

  /// What is kept (tests).
  @visibleForTesting
  static ({String text, String blocks, int? change})? get debugCopied => _copied;

  /// The blocks of the last copy if the clipboard, whose text is
  /// [clipboardText], still holds that copy; if not, they are let go.
  static Future<List<Object?>?> blocksFor(String? clipboardText) async {
    // Another text is not that copy's, which may never be answered.
    if (_copying case (:final text, :final done) when text == clipboardText) await done;
    final copied = _copied;
    if (copied == null) return null;
    if (copied.text != clipboardText || !await _isUnchanged(copied.change)) {
      if (identical(_copied, copied)) _copied = null;
      return null;
    }
    return jsonDecode(copied.blocks) as List<Object?>;
  }

  static Future<bool> _isUnchanged(int? change) async =>
      changeCount == null ? await html() == null : change != null && await _changeCount() == change;

  static Future<int?> _changeCount() async {
    try {
      return await changeCount?.call();
    } on Object {
      return null;
    }
  }

  /// The clipboard's HTML, or null if there is none or it can't be read.
  static Future<String?> html() async {
    try {
      final html = await readHtml();
      return html == null || html.trim().isEmpty ? null : html;
    } on Object {
      return null;
    }
  }

  /// Copies [editor]'s selection. False if there is nothing to copy, or the
  /// clipboard didn't take it.
  static Future<bool> copySelection(EditorState editor) {
    final selection = editor.selection?.normalized;
    if (selection == null || selection.isCollapsed) return Future.value(false);
    final copy = _read(editor, selection);
    return copy == null || copy.text.isEmpty ? Future.value(false) : _put(copy).then((on) => on.text);
  }

  /// Copies [editor]'s selection, or with only a caret the block it is in and
  /// the blocks inside that, and then deletes it. What the clipboard can't have
  /// (an image alone) or didn't take stays, and so does what changed meanwhile.
  /// With more than text in it, it goes only if its blocks were kept: the
  /// clipboard has the text alone.
  static void cutSelection(EditorState editor) {
    final selection = editor.selection;
    final range = selection == null || !selection.isCollapsed
        ? selection?.normalized
        : _blockAt(editor, selection.end.path);
    final copy = range == null ? null : _read(editor, range);
    if (copy == null) return;
    if (copy.text.isNotEmpty) {
      unawaited(_deleteOnceCopied(WeakReference(editor), selection!, range!, copy.blocks, _put(copy)));
    } else if (selection!.isCollapsed) {
      final node = editor.getNodeAtPath(selection.end.path)!;
      // An empty line has nothing to copy.
      if (node.children.isEmpty && (node.delta?.isEmpty ?? false)) unawaited(deleteSelectedContent(editor));
    }
  }

  static Future<void> _deleteOnceCopied(
    WeakReference<EditorState> weak,
    Selection selection,
    Selection range,
    String blocks,
    Future<({bool text, bool blocks})> copied,
  ) async {
    final has = await copied;
    if (!has.text || !has.blocks && _hasMoreThanText(jsonDecode(blocks) as List<Object?>)) return;
    final editor = weak.target;
    if (editor == null || editor.isDisposed || editor.selection != selection) return;
    if (_read(editor, range)?.blocks != blocks) return;
    await deleteSelectedContent(editor);
  }

  static ({String text, String blocks})? _read(EditorState editor, Selection range) {
    // An encrypted box copies through its own handler and never gets here; if
    // it did, nothing of it may be kept (invariant 3).
    if (isPrivate(editor)) return null;
    final blocks = selectedBlocks(editor, range);
    return (text: blocksText(blocks), blocks: jsonEncode(blocks));
  }

  /// Whether [editor] is an encrypted box's: its copies are never kept here.
  static bool isPrivate(EditorState editor) {
    final options = editor is NoteEditorState ? editor.options : null;
    return options != null && (options.copyHandler != null || options.privateInput);
  }

  // Whether the plain text of [blocks] lacks some of their content: a block
  // without text (an image, an equation, a table, a divider), or a run in it.
  static bool _hasMoreThanText(List<Object?> blocks) => blocks.any((block) {
    block as Map;
    final delta = (block['data'] as Map)['delta'] as List?;
    return delta == null ||
        delta.any((run) => ((run as Map)['attributes'] as Map?)?.keys.any(notPlainText.contains) ?? false) ||
        _hasMoreThanText(block['children'] as List? ?? const []);
  });

  // Whether the clipboard has [text] as Noted wrote it, without HTML, and [change]
  // is still its number: that can be the number of a copy another program made
  // since the write. Only one of the same text without HTML isn't told apart.
  static Future<bool> _has(String text, int? change) async {
    if (changeCount != null && change == null) return false;
    try {
      if ((await AppFlowyClipboard.getData()).text != text) return false;
      if ((await readHtml() ?? '').trim().isNotEmpty) return false;
    } on Object {
      return false;
    }
    return changeCount == null || await _changeCount() == change;
  }

  // Puts [copy] on the clipboard, and keeps its blocks for a paste. Says whether
  // the clipboard took the text, and whether the blocks were kept.
  static Future<({bool text, bool blocks})> _put(({String text, String blocks}) copy) {
    late final Future<({bool text, bool blocks})> copying;
    Future<({bool text, bool blocks})> put() async {
      final isTaken = await AppFlowyClipboard.put(copy.text);
      final change = isTaken ? await _changeCount() : null;
      final isOurs = isTaken && await _has(copy.text, change);
      // A later copy says itself what is kept.
      if (!identical(_copying?.done, copying)) return (text: isTaken, blocks: false);
      _copying = null;
      if (isTaken) {
        _copied = isOurs ? (text: copy.text, blocks: copy.blocks, change: change) : null;
      }
      return (text: isTaken, blocks: isOurs);
    }

    copying = put();
    _copying = (text: copy.text, done: copying);
    return copying;
  }

  /// All of the block at [path], with the blocks inside it.
  static Selection? _blockAt(EditorState editor, Path path) {
    var last = editor.getNodeAtPath(path);
    if (last == null) return null;
    while (last!.children.isNotEmpty) {
      last = last.children.last;
    }
    return Selection(
      start: Position(path: path),
      end: Position(path: last.path, offset: last.delta?.length ?? 1),
    );
  }
}

/// Ctrl+C: the text, and the blocks for a paste into a note.
final CommandShortcutEvent noteCopyCommand = copyCommand.copyWith(
  handler: (editor) {
    final selection = editor.selection;
    if (selection == null || selection.isCollapsed) return KeyEventResult.ignored;
    unawaited(NoteClipboard.copySelection(editor));
    return KeyEventResult.handled;
  },
);

/// Ctrl+X: like [noteCopyCommand], then what was copied is deleted. Without a
/// selection it cuts the line, as the editor does.
final CommandShortcutEvent noteCutCommand = cutCommand.copyWith(
  handler: (editor) {
    if (editor.selection == null) return KeyEventResult.ignored;
    NoteClipboard.cutSelection(editor);
    return KeyEventResult.handled;
  },
);

/// The attributes of a text run that a cut can't carry through a text copy.
const Set<String> notPlainText = {NoteFormat.formulaKey, 'mention', 'href'};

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
