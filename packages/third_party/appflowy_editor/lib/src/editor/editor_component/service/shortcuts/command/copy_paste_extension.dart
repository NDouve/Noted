import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';

final _listTypes = [
  BulletedListBlockKeys.type,
  TodoListBlockKeys.type,
  NumberedListBlockKeys.type,
];

extension EditorCopyPaste on EditorState {
  Future<void> pasteSingleLineNode(Node insertedNode) async {
    final selection = await deleteSelectionIfNeeded();
    if (selection == null) {
      return;
    }
    final node = getNodeAtPath(selection.start.path);
    final delta = node?.delta;
    if (node == null || delta == null) {
      return;
    }
    final transaction = this.transaction;
    final insertedDelta = insertedNode.delta;
    // if the node is empty paragraph (default), replace it with the inserted node.
    if (delta.isEmpty && node.type == ParagraphBlockKeys.type) {
      final List<Node> combinedChildren = [
        ...insertedNode.children.map((e) => e.deepCopy()),
        // if the original node has children, copy them to the inserted node.
        ...node.children.map((e) => e.deepCopy()),
      ];
      insertedNode = insertedNode.copyWith(children: combinedChildren);
      transaction.insertNode(selection.end.path, insertedNode);
      transaction.deleteNode(node);
      transaction.afterSelection = Selection.collapsed(
        Position(
          path: selection.end.path,
          offset: insertedDelta?.length ?? 0,
        ),
      );
    } else if (insertedDelta != null) {
      // if the node is not empty, insert the delta from inserted node after the selection.
      transaction.insertTextDelta(node, selection.endIndex, insertedDelta);
      if (_listTypes.contains(node.type) && insertedNode.children.isNotEmpty) {
        transaction.insertNodes(node.path + [0], insertedNode.children);
      }
    }
    await apply(transaction);
  }

  Future<void> pasteMultiLineNodes(List<Node> nodes) async {
    assert(nodes.length > 1);

    final selection = await deleteSelectionIfNeeded();
    if (selection == null) {
      return;
    }
    final node = getNodeAtPath(selection.start.path);
    final delta = node?.delta;
    if (node == null || delta == null) {
      return;
    }

    // Noted patch: a table cell holds one block, so the lines go in its text,
    // as Shift+Enter breaks them. As blocks of their own they were not shown.
    if (node.parent?.type == TableCellBlockKeys.type) {
      return _pasteLinesInCell(node, selection.startIndex, nodes);
    }

    final transaction = this.transaction;

    // check if the first node is a non-delta node,
    //  if so, insert the nodes after the current selection.
    final startWithNonDeltaBlock = nodes.first.delta == null;
    if (startWithNonDeltaBlock) {
      transaction.insertNodes(node.path.next, nodes);
      await apply(transaction);

      return;
    }

    final lastNodeLength = calculateLength(nodes);
    // merge the current selected node delta into the nodes.
    if (delta.isNotEmpty) {
      final firstNode = nodes.first;
      if (firstNode.delta != null) {
        nodes.first.insertDelta(
          delta.slice(0, selection.startIndex),
          insertAfter: false,
        );
      }

      final lastNode = nodes.last;
      if (lastNode.delta != null) {
        nodes.last.insertDelta(
          delta.slice(selection.endIndex),
        );
      }
    }

    // Noted patch: also of a line with text, if what is pasted there is plain.
    if (node.type != ParagraphBlockKeys.type &&
        (delta.isEmpty || nodes.first.type == ParagraphBlockKeys.type)) {
      nodes[0] = nodes.first.copyWith(
        type: node.type,
        attributes: {
          ...node.attributes,
          ...nodes.first.attributes,
        },
      );
    }

    // Noted patch: worked out before the sub-items are added, or the caret went
    // into the last of them.
    final path = calculatePath(selection.start.path, nodes);

    // Noted patch: copies. The line's own sub-items were moved out of it before
    // its deletion was recorded, so Undo brought it back without them.
    for (final child in node.children) {
      nodes.last.insert(child.deepCopy());
    }

    transaction.insertNodes(selection.end.path, nodes);

    // delete the current node.
    transaction.deleteNode(node);

    transaction.afterSelection = Selection.collapsed(
      Position(
        path: path,
        offset: lastNodeLength,
      ),
    );

    await apply(transaction);
  }

  Future<void> _pasteLinesInCell(Node node, int offset, List<Node> nodes) async {
    final lines = <Delta>[];
    var onlyText = true;
    void collect(Node block) {
      final delta = block.delta;
      delta == null ? onlyText = false : lines.add(delta);
      block.children.forEach(collect);
    }

    nodes.forEach(collect);
    final transaction = this.transaction;
    if (!onlyText) {
      // A block that is no text can't be in the cell's text: below the table.
      final table = node.findParent((n) => n.type == TableBlockKeys.type)!;
      transaction.insertNodes(table.path.next, nodes);
      await apply(transaction);

      return;
    }

    final inserted = Delta();
    for (var i = 0; i < lines.length; i++) {
      if (i > 0) {
        inserted.insert('\n');
      }
      inserted.addAll(lines[i]);
    }
    transaction
      ..insertTextDelta(node, offset, inserted)
      ..afterSelection = Selection.collapsed(
        Position(path: node.path, offset: offset + inserted.length),
      );
    await apply(transaction);
  }

  // delete the selection if it's not collapsed.
  Future<Selection?> deleteSelectionIfNeeded() async {
    final selection = this.selection;
    if (selection == null) {
      return null;
    }

    // Noted patch: a paste on a selected block (a divider, an equation) goes on
    // a line below it; it deleted the block and had no line to go into.
    if (await insertLineAfterSelectedBlock()) {
      return this.selection;
    }

    // delete the selection first.
    if (!selection.isCollapsed) {
      await deleteSelection(selection);
      await insertLineAtCaretIfNone();
    }

    // fetch selection again.selection = editorState.selection;
    assert(this.selection?.isCollapsed == true);

    return this.selection;
  }

  Path calculatePath(Path start, List<Node> nodes) {
    var path = start;
    for (var i = 0; i < nodes.length; i++) {
      path = path.next;
    }
    path = path.previous;
    if (nodes.last.children.isNotEmpty) {
      return [
        ...path,
        ...calculatePath([0], nodes.last.children.toList()),
      ];
    }

    return path;
  }

  int calculateLength(List<Node> nodes) {
    if (nodes.last.children.isNotEmpty) {
      return calculateLength(nodes.last.children.toList());
    }

    return nodes.last.delta?.length ?? 0;
  }
}

extension on Node {
  void insertDelta(Delta delta, {bool insertAfter = true}) {
    assert(delta.every((element) => element is TextInsert));
    if (this.delta == null) {
      updateAttributes({
        blockComponentDelta: delta.toJson(),
      });
    } else if (insertAfter) {
      updateAttributes(
        {
          blockComponentDelta: this
              .delta!
              .compose(
                Delta()
                  ..retain(this.delta!.length)
                  ..addAll(delta),
              )
              .toJson(),
        },
      );
    } else {
      updateAttributes(
        {
          blockComponentDelta: delta
              .compose(
                Delta()
                  ..retain(delta.length)
                  ..addAll(this.delta!),
              )
              .toJson(),
        },
      );
    }
  }
}
