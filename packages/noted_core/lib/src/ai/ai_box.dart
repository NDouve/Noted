// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../format/note_markdown_import.dart';

/// The type id of the AI box module (run 2026-11-01-01).
const String aiBoxTypeId = 'noted.ai';

/// The key in a block's `data` that marks it as written by an AI. Its value
/// is the [aiTextFingerprint] of the block's text when the AI wrote it.
const String aiWrittenKey = 'noted_ai';

/// The key in an AI box's stored data that names the owning connection.
const String aiOwnerKey = 'owner';

// The AI box stores what a note box stores, `{"document": {...}}` (the
// appflowy_editor root node), plus an optional `"owner": "<connection id>"`.
// A top-level block an AI wrote carries `"noted_ai": "<fingerprint>"` in its
// `data`. The mark only counts while it matches the block's current text, so
// a block the user edits, or a block Enter copies from an AI block and the
// user types into, stops being AI-written without anyone clearing the mark.

/// The plain text of a block of an appflowy_editor document: its text runs
/// (`delta`), or the formula of an equation, followed by its children, and for
/// a table the text of all its cells. Parts are joined with newlines.
String aiBlockText(Map<Object?, Object?> node) {
  final parts = <String>[];
  final data = node['data'];
  if (data is Map) {
    final delta = data['delta'];
    if (delta is List) {
      final b = StringBuffer();
      for (final op in delta) {
        if (op is Map && op['insert'] is String) b.write(op['insert']);
      }
      if (b.isNotEmpty) parts.add(b.toString());
    }
    if (node['type'] == 'math_equation' && data['formula'] is String) {
      final f = data['formula']! as String;
      if (f.isNotEmpty) parts.add(f);
    }
  }
  final children = node['children'];
  if (children is List) {
    for (final c in children) {
      if (c is! Map) continue;
      final t = aiBlockText(c);
      if (t.isNotEmpty) parts.add(t);
    }
  }
  return parts.join('\n');
}

final BigInt _fnvOffset = BigInt.parse('cbf29ce484222325', radix: 16);
final BigInt _fnvPrime = BigInt.parse('100000001b3', radix: 16);
final BigInt _mask64 = (BigInt.one << 64) - BigInt.one;

/// FNV-1a (64 bit) of the UTF-8 bytes of [text], as 16 lowercase hex
/// characters.
String aiTextFingerprint(String text) {
  var h = _fnvOffset;
  for (final byte in utf8.encode(text)) {
    h = ((h ^ BigInt.from(byte)) * _fnvPrime) & _mask64;
  }
  return h.toRadixString(16).padLeft(16, '0');
}

/// The mark for [node]: the [aiTextFingerprint] of its type, a newline and its
/// [aiBlockText]. Covering the type means turning an AI paragraph into a
/// heading or a list ends the mark. Styles, a to-do tick and other `data`
/// are deliberately not covered: bolding text or ticking a box keeps it. The
/// formula of an inline equation and the target of a link are content, so
/// changing either ends the mark too.
String aiBlockFingerprint(Map<Object?, Object?> node) {
  final inline = <String>[];
  _inlineContent(node, inline);
  final extra = inline.isEmpty ? '' : '\n\u0000${inline.join('\u0000')}';
  return aiTextFingerprint('${node['type']}\n${aiBlockText(node)}$extra');
}

// The inline formulas and link targets in [node] and its children, in order.
void _inlineContent(Map<Object?, Object?> node, List<String> out) {
  final data = node['data'];
  final delta = data is Map ? data['delta'] : null;
  if (delta is List) {
    for (final op in delta) {
      final attrs = op is Map ? op['attributes'] : null;
      if (attrs is! Map) continue;
      for (final key in const ['formula', 'href']) {
        final v = attrs[key];
        if (v is String) out.add('$key:$v');
      }
    }
  }
  final children = node['children'];
  if (children is List) {
    for (final c in children) {
      if (c is Map) _inlineContent(c, out);
    }
  }
}

/// Whether [node] (a block) is AI-written: it has the mark, its text isn't
/// empty, and the mark equals its current [aiBlockFingerprint].
bool isAiWritten(Map<Object?, Object?> node) {
  final data = node['data'];
  if (data is! Map) return false;
  final tag = data[aiWrittenKey];
  if (tag is! String) return false;
  final text = aiBlockText(node);
  return text.isNotEmpty && tag == aiBlockFingerprint(node);
}

/// A copy of [node] marked as AI-written, with the mark taken from its
/// current text. The original is not changed.
Map<String, Object?> markAiWritten(Map<Object?, Object?> node) {
  final copy = <String, Object?>{
    for (final e in node.entries) e.key.toString(): e.value,
  };
  final data = node['data'];
  final newData = <String, Object?>{
    if (data is Map) for (final e in data.entries) e.key.toString(): e.value,
  };
  newData[aiWrittenKey] = aiBlockFingerprint(node);
  copy['data'] = newData;
  return copy;
}

/// The id of the connection that owns an AI box, from its stored [data], or
/// null.
String? aiBoxOwner(Object? data) {
  if (data is! Map) return null;
  final o = data[aiOwnerKey];
  return o is String && o.isNotEmpty ? o : null;
}

/// How an AI's write changes a box's content.
enum AiWriteMode {
  /// Replace the whole content.
  replace,

  /// Add to the end.
  append,

  /// Replace only the box's AI-written blocks and keep every user-written
  /// block in place (Box API 0.10).
  replaceAiText,
}

/// A write an AI asks for, passed to `BoxCodec.aiWrite` after the host has
/// checked ownership and the page's AI setting (run 2026-11-01-01).
final class AiWrite {
  const AiWrite({
    required this.connectionId,
    required this.content,
    required this.mode,
  });

  /// The id of the AI connection that writes (never a token or secret).
  final String connectionId;

  /// What to write, as markdown.
  final String content;
  final AiWriteMode mode;
}

/// Why [applyAiWrite] would lose data: the `document` isn't an object or its
/// `children` isn't a list ([unrecognizedDocumentShape]), and [write] appends
/// or replaces only the AI's text, so the existing content would be dropped.
/// Null when the write is fine (an absent shape, or a replace-all, which
/// replaces by request). Callers
/// refuse the write with this, keeping the stored record as it is.
String? aiWriteRefusal(Map<String, Object?> boxJson, AiWrite write) {
  if (write.mode == AiWriteMode.replace) return null;
  return unrecognizedDocumentShape(boxJson);
}

/// Why an append to the note data [data] (`{"document": {...}}`) would lose
/// content: a `document` that is there (not null) but isn't an object, or a
/// document whose `children` is there but isn't a list. Null when the shape is
/// known: an absent or null `document`, a document without `children`, or a
/// list. Shared by every append that builds on existing blocks.
String? unrecognizedDocumentShape(Map<String, Object?> data) {
  const why = 'The box\'s content has a shape this write does not recognize; it was left unchanged.';
  final doc = data['document'];
  if (doc == null) return null;
  if (doc is! Map) return why;
  if (doc.containsKey('children') && doc['children'] is! List) return why;
  return null;
}

/// An AI box's stored data after [write]: [boxJson] (`{"document": {...}}`
/// plus the owner and any other key) with [write]'s markdown added as note
/// blocks, each marked as AI-written (see [markAiWritten]). Neither [boxJson]
/// nor its blocks are changed. The owner and every other top-level key stay as
/// they were.
///
/// - [AiWriteMode.append]: the blocks go after the existing ones (a trailing
///   empty paragraph, the box's blank starting line, is dropped).
/// - [AiWriteMode.replace]: they replace everything.
/// - [AiWriteMode.replaceAiText]: every run of consecutive AI-written
///   blocks ([isAiWritten]) is removed and the blocks go where the first run
///   was, or at the end if there was none (as for append). User blocks keep
///   their order and their content untouched.
///
/// A box left with no block gets one empty paragraph. Used by the AI box's
/// codec and by the MCP server's closed-app write, so both write the same.
Map<String, Object?> applyAiWrite(Map<String, Object?> boxJson, AiWrite write) {
  final refusal = aiWriteRefusal(boxJson, write);
  if (refusal != null) throw FormatException(refusal);
  final written = [
    for (final b in markdownToNoteBlocks(write.content)) markAiWritten(b),
  ];
  final doc = boxJson['document'];
  final root = doc is Map
      ? <String, Object?>{for (final e in doc.entries) e.key.toString(): e.value}
      : <String, Object?>{'type': 'page'};
  final kids = root['children'];
  final existing = kids is List ? kids.cast<Object?>() : const <Object?>[];
  final children = <Object?>[];
  switch (write.mode) {
    case AiWriteMode.replace:
      children.addAll(written);
    case AiWriteMode.append:
      children.addAll(existing);
      if (children.isNotEmpty && isEmptyParagraph(children.last)) children.removeLast();
      children.addAll(written);
    case AiWriteMode.replaceAiText:
      var inserted = false;
      for (final b in existing) {
        if (b is Map && _hasCurrentAiMark(b)) {
          if (!inserted) {
            children.addAll(written);
            inserted = true;
          }
        } else {
          children.add(b);
        }
      }
      if (!inserted) {
        if (children.isNotEmpty && isEmptyParagraph(children.last)) children.removeLast();
        children.addAll(written);
      }
  }
  if (children.isEmpty) {
    children.add({
      'type': 'paragraph',
      'data': {'delta': <Object?>[]},
    });
  }
  return {
    ...boxJson,
    'document': {...root, 'children': children},
  };
}

/// Whether [node] carries an AI mark that still matches it. Unlike
/// [isAiWritten] this holds for a block with no text (a divider the AI
/// wrote), so replacing the AI's text removes those too and repeating a write
/// doesn't pile them up.
bool _hasCurrentAiMark(Map<Object?, Object?> node) {
  final data = node['data'];
  if (data is! Map) return false;
  final tag = data[aiWrittenKey];
  return tag is String && tag == aiBlockFingerprint(node);
}

/// Whether [block] and its whole subtree are paragraphs known to hold nothing:
/// every part is read as expected and is empty. A part of another shape, or one
/// this version doesn't know, may be content, so the paragraph is kept (0244).
/// Shared by every append that drops the blank last line.
bool isEmptyParagraph(Object? block) {
  final todo = <Object?>[block];
  while (todo.isNotEmpty) {
    final node = todo.removeLast();
    if (node is! Map || node['type'] != 'paragraph' || !node.keys.every(_paragraphKeys.contains)) return false;
    final data = node['data'];
    if (data is! Map || !data.keys.every(_paragraphDataKeys.contains)) return false;
    final delta = data['delta'];
    if (delta is! List || !delta.every(_isEmptyInsert)) return false;
    if (!node.containsKey('children')) continue;
    final children = node['children'];
    if (children is! List) return false;
    todo.addAll(children);
  }
  return true;
}

const _paragraphKeys = {'type', 'data', 'children'};

/// What a paragraph's data holds besides its text only formats it or marks it.
const _paragraphDataKeys = {'delta', 'align', 'bgColor', 'textDirection', aiWrittenKey};

/// The text attributes that only format text, so on an empty insert they are
/// nothing. A formula or a link holds content of its own, and an attribute that
/// isn't listed here may.
const _formattingAttributes = {
  'bold',
  'italic',
  'underline',
  'strikethrough',
  'code',
  'font_color',
  'bg_color',
  'find_bg_color',
  'font_family',
  'font_size',
};

bool _isEmptyInsert(Object? op) {
  if (op is! Map || op['insert'] != '') return false;
  if (op.keys.any((k) => k != 'insert' && k != 'attributes')) return false;
  final attributes = op['attributes'];
  return attributes == null || (attributes is Map && attributes.keys.every(_formattingAttributes.contains));
}
