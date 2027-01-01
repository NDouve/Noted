import 'package:collection/collection.dart';
import 'package:appflowy_editor/appflowy_editor.dart';

enum SelectionMoveRange {
  character,
  word,
  line,
  block,
}

enum SelectionMoveDirection {
  forward,
  backward,
}

extension SelectionTransform on EditorState {
  /// backward delete one character
  Future<bool> deleteBackward() async {
    final selection = this.selection;
    if (selection == null || !selection.isCollapsed) {
      return false;
    }
    final node = getNodeAtPath(selection.start.path);
    final delta = node?.delta;
    if (node == null || delta == null) {
      return false;
    }
    final transaction = this.transaction;
    final index = delta.prevRunePosition(selection.startIndex);
    transaction.deleteText(node, index, selection.startIndex - index);
    await apply(transaction);

    return true;
  }

  /// Noted patch: makes a line of text for what is typed or pasted while the
  /// selection is only a block without text (a divider, an equation, an image,
  /// a table): the line goes after the block (after the table, in a cell) and
  /// gets the caret. The block stays. False if there is no such selection.
  Future<bool> insertLineAfterSelectedBlock() async {
    final transaction = lineAfterSelectedBlock(selection);
    if (transaction == null) {
      return false;
    }
    await apply(transaction);

    return true;
  }

  /// Noted patch: what [insertLineAfterSelectedBlock] applies for [selection].
  Transaction? lineAfterSelectedBlock(Selection? selection) {
    if (selection == null || !selection.isSingle) {
      return null;
    }
    var node = getNodeAtPath(selection.start.path);
    if (node == null || node.delta != null || node.path.isEmpty) {
      return null;
    }
    node = node.findParent((e) => e.type == TableBlockKeys.type) ?? node;
    final path = node.path.next;

    return transaction
      ..insertNode(path, paragraphNode())
      ..afterSelection = Selection.collapsed(Position(path: path));
  }

  /// Noted patch: puts an empty line where the caret is, if a deletion left no
  /// text there to type into.
  Future<void> insertLineAtCaretIfNone() async {
    final transaction = lineAtCaretIfNone(selection);
    if (transaction != null) {
      await apply(transaction);
    }
  }

  /// Noted patch: what [insertLineAtCaretIfNone] applies for [selection].
  Transaction? lineAtCaretIfNone(Selection? selection) {
    if (selection == null ||
        !selection.isCollapsed ||
        getNodeAtPath(selection.end.path)?.delta != null) {
      return null;
    }
    var path = selection.end.path;
    if (path.length != 1) {
      return null;
    }
    if (path.first > document.root.children.length) {
      path = [document.root.children.length];
    }

    return transaction
      ..insertNode(path, paragraphNode())
      ..afterSelection = Selection.collapsed(Position(path: path));
  }

  /// Deletes the selection.
  ///
  /// If the selection is collapsed, this function does nothing.
  ///
  /// If the node contains a delta, this function deletes the text in the selection,
  ///   else the node does not contain a delta, this function deletes the node.
  ///
  /// If both the first node and last node contain a delta,
  ///   this function merges the delta of the last node into the first node,
  ///   and deletes the nodes in between.
  ///
  /// If only the first node contains a delta,
  ///   this function deletes the text in the first node,
  ///   and deletes the nodes expect for the first node.
  ///
  /// For the other cases, this function just deletes all the nodes.
  Future<bool> deleteSelection(
    Selection selection, {
    List<String> ignoreNodeTypes = const [
      TableCellBlockKeys.type,
    ],
  }) async {
    final transaction =
        deletionOf(selection, ignoreNodeTypes: ignoreNodeTypes);
    if (transaction == null) {
      return false;
    }

    // Apply the transaction.
    await apply(transaction);

    return true;
  }

  /// Noted patch: what [deleteSelection] applies for [selection].
  Transaction? deletionOf(
    Selection selection, {
    List<String> ignoreNodeTypes = const [
      TableCellBlockKeys.type,
    ],
  }) {
    // Nothing to do if the selection is collapsed.
    if (selection.isCollapsed) {
      return null;
    }

    // Normalize the selection so that it is never reversed or extended.
    selection = selection.normalized;

    // Start a new transaction.
    final transaction = this.transaction;

    // Get the nodes that are fully or partially selected.
    final nodes = getNodesInSelection(selection);

    // If only one node is selected, then we can just delete the selected text
    // or node.
    var caret = selection.start;
    // Noted patch: a selection that starts at a block without text (a divider,
    // an equation, a table).
    if (nodes.first.delta == null &&
        !ignoreNodeTypes.contains(nodes.first.type)) {
      caret = _deleteFromBlock(transaction, selection, nodes, ignoreNodeTypes);
    } else if (nodes.length == 1) {
      // If table cell is selected, clear the cell node child.
      final node = ignoreNodeTypes.contains(nodes.first.type)
          ? nodes.first.children.first
          : nodes.first;
      if (node.delta != null) {
        transaction.deleteText(
          node,
          selection.startIndex,
          selection.length,
        );
      } else if (!ignoreNodeTypes.contains(node.parent?.type)) {
        transaction.deleteNode(node);
      }
    }

    // Otherwise, multiple nodes are selected, so we have to do more work.
    else {
      // The nodes are guaranteed to be in order, so we can determine which
      // nodes are at the beginning, middle, and end of the selection.
      assert(nodes.first.path < nodes.last.path);
      for (var i = 0; i < nodes.length; i++) {
        final node = nodes[i];

        // The first node is at the beginning of the selection.
        // All other nodes can be deleted.
        if (i != 0) {
          // Never delete a table cell node child
          if (ignoreNodeTypes.contains(node.parent?.type)) {
            // Noted patch: only the last node ends at the selection's end; the
            // others are selected whole.
            final length = node.id == nodes.last.id
                ? selection.end.offset
                : node.delta?.length ?? 0;
            if (node.delta != null &&
                !nodes.any(
                  (n) =>
                      n.id == node.parent?.parent?.id &&
                      !n.isParentOf(nodes.last),
                )) {
              transaction.deleteText(node, 0, length);
            }
          }
          // If first node was inside table cell then it wasn't mergable to last
          // node, So we should not delete the last node. Just delete part of
          // the text inside selection
          // Noted patch: unless it is a block without text, which goes.
          else if (node.id == nodes.last.id &&
              node.delta != null &&
              ignoreNodeTypes.contains(nodes.first.parent?.type)) {
            transaction.deleteText(
              node,
              0,
              selection.end.offset,
            );
          }
          // Noted patch: what holds the last node stays with it, if that isn't
          // merged into the first (one of them is in a table).
          else if (node.isParentOf(nodes.last) &&
              [nodes.first.parent?.type, nodes.last.parent?.type]
                  .any(ignoreNodeTypes.contains)) {
            if (node.delta != null) {
              transaction.deleteText(node, 0, node.delta!.length);
            }
          } else if (!ignoreNodeTypes.contains(node.type)) {
            transaction.deleteNode(node);
          }
          continue;
        }

        // If the last node is also a text node and not a node inside table cell,
        // and also the current node isn't inside table cell, then we can merge
        // the text between the two nodes.
        if (nodes.last.delta != null &&
            ![node.parent?.type, nodes.last.parent?.type]
                .any((type) => ignoreNodeTypes.contains(type))) {
          transaction.mergeText(
            node,
            nodes.last,
            leftOffset: selection.startIndex,
            rightOffset: selection.endIndex,
          );
        }

        // Otherwise, we can just delete the selected text.
        else {
          // Noted patch: to the end of it, also if the last node is a block
          // without text, whose offset said how much.
          transaction.deleteText(
            node,
            selection.startIndex,
            node.delta!.length - selection.startIndex,
          );
        }

        // Noted patch: the nested lines after the selection go under the first
        // node: the last node's own, and those after it and after the nodes
        // it is in, which go. (Nothing of a table does, see above.)
        final last = nodes.last;
        if (![node.parent?.type, last.parent?.type]
            .any(ignoreNodeTypes.contains)) {
          final kept = [if (last.delta != null) ...last.children];
          var line = last;
          while (line.parent != node && !line.parent!.isParentOf(node)) {
            kept.addAll(line.parent!.children.skip(line.path.last + 1));
            line = line.parent!;
          }
          transaction.insertNodes(
            indentableBlockTypes.contains(node.type) || node.isParentOf(last)
                ? node.path + [0]
                : node.path.next,
            kept,
          );
        }
      }
    }

    // After the selection is deleted, we want to move the selection to the
    // beginning of the deleted selection.
    transaction.afterSelection = Selection.collapsed(caret);
    AppFlowyEditorLog.editor
        .debug(transaction.operations.map((e) => e.toString()).toString());

    return transaction;
  }

  /// Noted patch: deletes [selection], which starts at a block without text, and
  /// returns the place of the caret, always in a line of text: the first one
  /// that is left of the selection, else the line that comes in its place, else
  /// an empty one added there. Cells stay, with a line in each.
  Position _deleteFromBlock(
    Transaction transaction,
    Selection selection,
    List<Node> nodes,
    List<String> cellTypes,
  ) {
    final last = nodes.last;
    final start = selection.start.path;
    final gone = <Node>[];
    Node? line;
    for (final node in nodes) {
      final inCell = cellTypes.contains(node.parent?.type);
      final delta = node.delta;
      if (node.findParent(gone.contains) != null) {
        continue;
      } else if (delta != null &&
          (node == last || node.isParentOf(last) || inCell)) {
        final length = node == last ? selection.endIndex : delta.length;
        transaction.deleteText(node, 0, length);
        line ??= node;
      } else if (!node.isParentOf(last) && !cellTypes.contains(node.type)) {
        if (inCell) {
          transaction.insertNode(node.path.next, paragraphNode());
        }
        transaction.deleteNode(node);
        gone.add(node);
      }
    }
    if (line != null && !cellTypes.contains(nodes.first.parent?.type)) {
      return Position(
        path: gone.reversed
            .fold(line.path, (path, n) => transformPath(n.path, path, -1)),
      );
    }
    final next = nodes.first.parent?.children
        .skip(start.last)
        .firstWhereOrNull((n) => !gone.contains(n));
    if (next?.delta == null && !cellTypes.contains(nodes.first.parent?.type)) {
      // The path is the one after the deletions already.
      transaction.add(
        InsertOperation(start, [paragraphNode()]),
        transform: false,
      );
    }

    return Position(path: start);
  }

  /// move the cursor forward.
  ///
  /// Don't hardcode the logic here.
  /// For example,
  ///   final position = node.selectable?.moveForward(selection.startIndex);
  ///   if (position == null) { ... // move to the previous node}
  ///   else { ... // move to the position }
  void moveCursorForward([
    SelectionMoveRange range = SelectionMoveRange.character,
  ]) {
    moveCursor(SelectionMoveDirection.forward, range);
  }

  /// move the cursor backward.
  void moveCursorBackward(SelectionMoveRange range) {
    moveCursor(SelectionMoveDirection.backward, range);
  }

  void moveCursor(
    SelectionMoveDirection direction, [
    SelectionMoveRange range = SelectionMoveRange.character,
  ]) {
    final selection = this.selection?.normalized;
    if (selection == null) {
      return;
    }

    // If the selection is not collapsed, then we want to collapse the selection
    if (!selection.isCollapsed && range != SelectionMoveRange.line) {
      // move the cursor to the start or end of the selection
      this.selection = selection.collapse(
        atStart: direction == SelectionMoveDirection.forward,
      );

      return;
    }

    // Noted patch: Home and End stay in their line: the caret's, when text is
    // selected.
    if (range == SelectionMoveRange.line) {
      final node = getNodeAtPath(this.selection!.end.path);
      final position = direction == SelectionMoveDirection.forward
          ? node?.selectable?.start()
          : node?.selectable?.end();
      if (position != null) {
        updateSelectionWithReason(
          Selection.collapsed(position),
          reason: SelectionUpdateReason.uiEvent,
        );
      }

      return;
    }

    final node = getNodeAtPath(selection.start.path);
    if (node == null) {
      return;
    }

    // Originally, I want to make this function as pure as possible,
    //  but I have to import the selectable here to compute the selection.
    final start = node.selectable?.start();
    final end = node.selectable?.end();
    final offset = direction == SelectionMoveDirection.forward
        ? selection.startIndex
        : selection.endIndex;
    {
      // the cursor is at the start of the node
      // move the cursor to the end of the previous node
      if (direction == SelectionMoveDirection.forward &&
          start != null &&
          start.offset >= offset) {
        final previousEnd = node
            .previousNodeWhere((element) => element.selectable != null)
            ?.selectable
            ?.end();
        if (previousEnd != null) {
          updateSelectionWithReason(
            Selection.collapsed(previousEnd),
            reason: SelectionUpdateReason.uiEvent,
          );
        }

        return;
      }
      // the cursor is at the end of the node
      // move the cursor to the start of the next node
      else if (direction == SelectionMoveDirection.backward &&
          end != null &&
          end.offset <= offset) {
        final nextStart = node
            .nextNodeWhere((element) => element.selectable != null)
            ?.selectable
            ?.start();
        if (nextStart != null) {
          updateSelectionWithReason(
            Selection.collapsed(nextStart),
            reason: SelectionUpdateReason.uiEvent,
          );
        }

        return;
      }
    }

    final delta = node.delta;
    switch (range) {
      case SelectionMoveRange.character:
        if (delta != null) {
          // move the cursor to the left or right by one character
          updateSelectionWithReason(
            Selection.collapsed(
              selection.start.copyWith(
                offset: direction == SelectionMoveDirection.forward
                    ? delta.prevRunePosition(offset)
                    : delta.nextRunePosition(offset),
              ),
            ),
            reason: SelectionUpdateReason.uiEvent,
          );
        } else {
          throw UnimplementedError();
        }
        break;

      case SelectionMoveRange.word:
        final delta = node.delta;
        if (delta != null) {
          final position = direction == SelectionMoveDirection.forward
              ? Position(
                  path: node.path,
                  offset: delta.prevRunePosition(offset),
                )
              : selection.start;
          // move the cursor to the left or right by one line
          final wordSelection =
              node.selectable?.getWordBoundaryInPosition(position);
          if (wordSelection != null) {
            updateSelectionWithReason(
              Selection.collapsed(
                direction == SelectionMoveDirection.forward
                    ? wordSelection.start
                    : wordSelection.end,
              ),
              reason: SelectionUpdateReason.uiEvent,
            );
          }
        } else {
          throw UnimplementedError();
        }

        break;

      default:
        throw UnimplementedError();
    }
  }
}
