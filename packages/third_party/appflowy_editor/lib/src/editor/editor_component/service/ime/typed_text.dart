// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Noted patch (PATCHES.md, 32): typed text that waited, put in at the selection
// it was typed over, wherever the caret is by then. The document has changed
// when it returns.

import 'dart:async';
import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/painting.dart' show TextRange;

extension TypedText on EditorState {
  /// Puts [text] in at [at], as typing does: over what is selected, and on a new
  /// line below a selected block without text. Enter makes a new line (not in a
  /// table cell). In one line it replaces [range], if given.
  ///
  /// The editor's selection stays as it is. Returns the caret after the text,
  /// and where a selection [other] of the document as it was is now. Null if
  /// there is nothing to do.
  ({Position caret, Selection? other})? putTyped(
    Selection at,
    String text, {
    TextRange? range,
    Selection? other,
  }) {
    at = at.normalized;
    final before = _nodes;
    final first = getNodeAtPath(at.start.path);
    final last = getNodeAtPath(at.end.path);
    if (first == null || last == null) {
      return null;
    }

    var start = at.start;
    var end = at.end;
    Position caret;
    final below = lineAfterSelectedBlock(at);
    if (below != null) {
      if (text.isEmpty) {
        return null;
      }
      caret = _applyAt(at, below);
      // The line is what Enter makes there.
      if (text.startsWith('\n')) {
        text = text.substring(1);
      }
      range = null;
    } else if (!at.isSingle) {
      final deletion = deletionOf(at);
      if (deletion == null) {
        return null;
      }
      caret = _applyAt(at, deletion);
      final line = lineAtCaretIfNone(Selection.collapsed(caret));
      if (line != null) {
        caret = _applyAt(at, line);
      }
      range = null;
    } else {
      final length = first.delta?.length;
      if (length == null) {
        return null;
      }
      range ??= TextRange(start: at.startIndex, end: at.endIndex);
      range = TextRange(
        start: min(range.start, length),
        end: min(range.end, length),
      );
      start = caret = Position(path: first.path, offset: range.start);
      end = Position(path: first.path, offset: range.end);
    }

    final node = getNodeAtPath(caret.path);
    if (node?.delta != null) {
      final to = range?.end ?? caret.offset;
      if (text.contains('\n') &&
          node!.parent?.type != TableCellBlockKeys.type) {
        caret = _putLines(at, node, caret.offset, to, text.split('\n'));
      } else if (text.isNotEmpty || to > caret.offset) {
        caret = _putInLine(at, node!, caret.offset, to, text);
      }
    }

    Position moved(Position position) {
      final i = before.indexWhere((e) => e.path.equals(position.path));
      if (i < 0) {
        return caret;
      }
      final from = before.indexWhere((e) => e.path.equals(start.path));
      var to = before.indexWhere((e) => e.path.equals(end.path));
      if (below != null) {
        // The block stays, with all that is in it.
        while (to + 1 < before.length &&
            before[to + 1].path.length > below.afterSelection!.end.path.length) {
          to++;
        }
        if (i <= to) {
          return position;
        }
      } else if (i < from ||
          i == from && before[i].text && position.offset <= start.offset) {
        return position;
      }

      // What comes after the place is as far from the end as before.
      final after = _nodes;
      final now = after.length - (before.length - i);
      if (now < 0 || now >= after.length) {
        return caret;
      }
      final path = after[now].path;
      if (i > to) {
        return Position(path: path, offset: position.offset);
      }
      if (i < to || !before[i].text || position.offset < end.offset) {
        return caret;
      }

      return Position(
        path: path,
        offset: position.offset -
            end.offset +
            (path.equals(caret.path) ? caret.offset : 0),
      );
    }

    return (
      caret: caret,
      other: other == null
          ? null
          : Selection(start: moved(other.start), end: moved(other.end)),
    );
  }

  /// Every block, in the order of the document.
  List<({Path path, bool text})> get _nodes {
    final all = <({Path path, bool text})>[];
    void add(Node node) {
      for (final child in node.children) {
        all.add((path: child.path, text: child.delta != null));
        add(child);
      }
    }

    add(document.root);

    return all;
  }

  /// Applies [transaction] for what was typed at [at]; its caret.
  Position _applyAt(Selection at, Transaction transaction) {
    transaction.beforeSelection = at;
    // The document is changed before it returns its future.
    unawaited(apply(transaction, withUpdateSelection: false));

    return transaction.afterSelection!.end;
  }

  Position _putInLine(
    Selection at,
    Node node,
    int start,
    int end,
    String text,
  ) {
    final transaction = this.transaction;
    if (end == start) {
      transaction.insertText(
        node,
        start,
        text,
        toggledAttributes: toggledStyle,
        sliceAttributes: sliceUpcomingAttributes,
      );
    } else if (text.isEmpty) {
      transaction.deleteText(node, start, end - start);
    } else {
      transaction.replaceText(node, start, end - start, text);
    }
    transaction.afterSelection = Selection.collapsed(
      Position(path: node.path, offset: start + text.length),
    );

    return _applyAt(at, transaction);
  }

  /// The text of [node] from [start] to [end] becomes [lines], as Enter between
  /// them makes them.
  Position _putLines(
    Selection at,
    Node node,
    int start,
    int end,
    List<String> lines,
  ) {
    const lists = {
      BulletedListBlockKeys.type,
      NumberedListBlockKeys.type,
      TodoListBlockKeys.type,
    };
    final delta = node.delta!;
    final path = node.path;
    final children = node.children.map((n) => n.deepCopy()).toList();
    // Enter in an empty list item ends the list.
    final ends = lists.contains(node.type) &&
        delta.isEmpty &&
        lines.length == 2 &&
        lines.first.isEmpty;
    final direction = node.attributes[blockComponentTextDirection];
    final nodes = [
      for (final (i, text) in lines.indexed.skip(1))
        Node(
          type: lists.contains(node.type) && !ends
              ? node.type
              : ParagraphBlockKeys.type,
          attributes: {
            if (direction != null) blockComponentTextDirection: direction,
            if (node.type == TodoListBlockKeys.type && !ends)
              TodoListBlockKeys.checked: false,
            blockComponentDelta: (i < lines.length - 1
                    ? (Delta()..insert(text))
                    : Delta(
                        operations: [
                          if (text.isNotEmpty) TextInsert(text),
                          ...delta.slice(end),
                        ],
                      ))
                .toJson(),
          },
          children: i < lines.length - 1 ? const [] : children,
        ),
    ];
    final transaction = this.transaction;
    if (ends) {
      transaction
        ..insertNodes(path, nodes)
        ..deleteNode(node);
    } else {
      transaction.deleteText(node, start, delta.length - start);
      if (lines.first.isNotEmpty) {
        transaction.insertText(node, start, lines.first);
      }
      if (children.isNotEmpty) {
        transaction.deleteNodes(node.children);
      }
      transaction.insertNodes(path.next, nodes);
    }
    final to = [...path]..last += ends ? 0 : lines.length - 1;
    transaction.afterSelection = Selection.collapsed(
      Position(path: to, offset: lines.last.length),
    );

    return _applyAt(at, transaction);
  }
}
