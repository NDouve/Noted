// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show DesignType, NotedMetrics, NotedTooltip;
import 'package:flutter_math_fork/flutter_math.dart';

import 'note_codec.dart';
import 'note_editor_state.dart';
import 'note_find.dart';
import 'note_link.dart' show DialogHold, SecureFieldScope, emptiedOnPop;

/// LaTeX equations in a note, as blocks and inside text.
///
/// appflowy_editor ships no equation component (decision 0022: its old
/// LaTeX plugin was dropped; only the table is built in), so both are written
/// here against its public block and text-span APIs. Rendering is
/// flutter_math_fork (Apache-2.0). The formula source is the only thing
/// stored: a `math_equation` block has `data.formula`, and an inline
/// equation is a one-character text run (see [NoteFormat.inlineMathChar])
/// whose `formula` attribute holds the source.

/// A new block equation node.
Node mathBlockNode([String formula = '']) => Node(
  type: NoteFormat.mathBlockType,
  attributes: {NoteFormat.formulaKey: formula},
);

/// The block-component builders for the note: appflowy's standard blocks plus
/// the equation block. [editor] is the state the blocks belong to; appflowy
/// hands it out through `provider`, which is not a dependency of this
/// package, so it is passed in instead.
Map<String, BlockComponentBuilder> mathBlockBuilders(EditorState editor) => {
  NoteFormat.mathBlockType: MathBlockComponentBuilder(editor),
};

/// A formula, rendered, or a placeholder when it is empty or invalid.
///
/// Parse and layout errors are caught by flutter_math_fork and routed to
/// [MathErrorPlaceholder], so malformed LaTeX never throws into the editor.
class MathView extends StatelessWidget {
  const MathView({
    super.key,
    required this.formula,
    required this.display,
    required this.style,
  });

  final String formula;

  /// True for a block equation (large operators, centred); false for one
  /// inside a line of text.
  final bool display;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    if (formula.trim().isEmpty) {
      return Text(
        display ? 'Empty equation: click to edit' : '[ ]',
        style: style.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontStyle: FontStyle.italic,
        ),
      );
    }
    final textStyle = style.color == null
        ? style.copyWith(color: Theme.of(context).colorScheme.onSurface)
        : style;
    return Math.tex(
      formula,
      mathStyle: display ? MathStyle.display : MathStyle.text,
      textStyle: textStyle,
      onErrorFallback: (error) =>
          MathErrorPlaceholder(formula: formula, style: textStyle),
    );
  }
}

/// What an equation that cannot be rendered shows: its source, marked.
class MathErrorPlaceholder extends StatelessWidget {
  const MathErrorPlaceholder({
    super.key,
    required this.formula,
    required this.style,
  });

  final String formula;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return NotedTooltip(
      message: 'This equation is not valid LaTeX',
      child: Text(
        formula,
        style: style.copyWith(
          color: scheme.error,
          fontFamily: 'monospace',
          decoration: TextDecoration.underline,
          decorationStyle: TextDecorationStyle.wavy,
          decorationColor: scheme.error,
        ),
      ),
    );
  }
}

/// Asks for a formula. Returns null if cancelled.
///
/// Opens on the root navigator, so [context] only has to be mounted now, and
/// the dialog is not scaled with a zoomed canvas.
///
/// With [copyHandler] and [lockSignal] (an encrypted box's), copy and cut in
/// the field go to the handler, and the dialog closes with the formula
/// cleared when the signal fires. [editor]'s options give both.
Future<String?> showMathDialog(
  BuildContext context, {
  required String initial,
  required bool block,
  EditorState? editor,
}) {
  final options = editor is NoteEditorState ? editor.options : null;
  final hold = DialogHold(
    initial: initial,
    copyHandler: options?.copyHandler,
    lockSignal: options?.lockSignal,
  );
  return showDialog<String>(
    context: context,
    useRootNavigator: true,
    builder: (_) => _MathDialog(hold: hold, block: block),
  ).whenComplete(hold.answered);
}

/// Runs [edit], which asks in a dialog, and then gives [editor] its caret and
/// the keyboard back: a dialog takes them. Without a caret of its own [edit]
/// leaves it where it was, or at [node]. Not if the box locked, or
/// the page turned read-only, meanwhile.
Future<void> givingCaretBack(
  EditorState editor,
  Node node,
  Future<void> Function() edit,
) async {
  final before =
      editor.selection ?? Selection.collapsed(Position(path: node.path));
  final lock = editor is NoteEditorState ? editor.options?.lockSignal : null;
  var locked = false;
  void onLock() => locked = true;
  lock?.addListener(onLock);
  try {
    await edit();
  } finally {
    lock?.removeListener(onLock);
  }
  if (locked || editor.isDisposed || !editor.editable) return;
  final caret = editor.selection ?? before;
  // The document may have changed while the dialog was open.
  Position? still(Position p) {
    final at = editor.getNodeAtPath(p.path);
    if (at == null || p.path.isEmpty) return null;
    return Position(
      path: p.path,
      offset: math.min(p.offset, at.delta?.length ?? 0),
    );
  }

  final (start, end) = (still(caret.start), still(caret.end));
  if (start == null || end == null) return;
  editor
      .updateSelectionWithReason(
        Selection(start: start, end: end),
        reason: SelectionUpdateReason.uiEvent,
      )
      .ignore();
}

class _MathDialog extends StatefulWidget {
  const _MathDialog({required this.hold, required this.block});

  /// The formula, the secure copy and the lock signal: emptied when the dialog
  /// closes (see [DialogHold]).
  final DialogHold hold;
  final bool block;

  @override
  State<_MathDialog> createState() => _MathDialogState();
}

class _MathDialogState extends State<_MathDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.hold.initial,
  );

  @override
  void dispose() {
    _controller.clear();
    _controller.dispose();
    widget.hold.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleMedium ?? const TextStyle();
    return SecureFieldScope(
      controller: _controller,
      hold: widget.hold,
      child: emptiedOnPop([_controller], _dialog(context, style)),
    );
  }

  Widget _dialog(BuildContext context, TextStyle style) {
    return AlertDialog(
      title: Text(widget.block ? 'Equation' : 'Inline equation'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('math-source'),
              autofillHints: null,
              controller: _controller,
              autofocus: true,
              minLines: 1,
              maxLines: widget.block ? 5 : 2,
              // In an encrypted box the keyboard learns and suggests nothing
              // from it.
              enableIMEPersonalizedLearning: widget.hold.copyHandler == null,
              enableSuggestions: widget.hold.copyHandler == null,
              autocorrect: widget.hold.copyHandler == null,
              contextMenuBuilder: SecureFieldScope.menuBuilder(
                widget.hold.copyHandler != null,
              ),
              decoration: const InputDecoration(
                labelText: 'LaTeX',
                hintText: r'x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}',
              ),
            ),
            SizedBox(height: NotedMetrics.of(context).space4),
            ListenableBuilder(
              listenable: _controller,
              builder: (_, _) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: MathView(
                  formula: _controller.text,
                  display: widget.block,
                  style: style,
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// Lets the user edit the equation block [node]. With [isNew] it was inserted
/// just now, and one Undo takes back the equation with its formula.
Future<void> editMathBlock(
  BuildContext context,
  EditorState editor,
  Node node, {
  bool isNew = false,
}) => givingCaretBack(
  editor,
  node,
  () => _editMathBlock(context, editor, node, isNew: isNew),
);

Future<void> _editMathBlock(
  BuildContext context,
  EditorState editor,
  Node node, {
  required bool isNew,
}) async {
  final caret = editor.selection;
  final inserted = isNew ? editor.undoManager.undoStack.last : null;
  Future<void> apply(Transaction tx) async {
    final undo = editor.undoManager.undoStack;
    if (inserted == null || undo.isEmpty || !identical(undo.last, inserted)) {
      return editor.apply(tx);
    }
    inserted
      ..addAll(tx.operations)
      ..afterSelection = tx.afterSelection;
    await editor.apply(
      tx,
      options: const ApplyOptions(source: TransactionSource.none),
    );
  }

  final current = node.attributes[NoteFormat.formulaKey];
  final formula = await showMathDialog(
    context,
    initial: current is String ? current : '',
    block: true,
    editor: editor,
  );
  // The block may have been deleted, or the editor dropped (the box locked),
  // while the dialog was open.
  if (node.parent == null || editor.isDisposed) return;
  // A table cell shows only its first block, so an equation there stands in
  // for the cell's text. Left empty (cancelled when new, or emptied), it
  // goes back to being a line of text.
  if (node.parent!.type == NoteFormat.tableCellType &&
      (formula ?? (current is String ? current : '')).isEmpty) {
    final path = node.path;
    await apply(
      editor.transaction
        ..insertNode(path, paragraphNode())
        ..deleteNode(node)
        ..afterSelection = Selection.collapsed(Position(path: path)),
    );
    return;
  }
  if (formula == null || formula == current) return;
  await apply(
    editor.transaction
      ..updateNode(node, {NoteFormat.formulaKey: formula})
      ..afterSelection = caret,
  );
}

/// Lets the user edit the inline equation at [index] in [node]; an emptied
/// formula removes it.
Future<void> editMathInline(
  BuildContext context,
  EditorState editor,
  Node node,
  int index,
) => givingCaretBack(
  editor,
  node,
  () => _editMathInline(context, editor, node, index),
);

Future<void> _editMathInline(
  BuildContext context,
  EditorState editor,
  Node node,
  int index,
) async {
  String? formulaAt() {
    final delta = node.delta;
    if (node.parent == null || delta == null || index >= delta.length) {
      return null;
    }
    final run = delta.slice(index, index + 1).firstOrNull;
    final f = run?.attributes?[NoteFormat.formulaKey];
    return f is String ? f : null;
  }

  final current = formulaAt();
  if (current == null) return;
  final formula = await showMathDialog(
    context,
    initial: current,
    block: false,
    editor: editor,
  );
  // Edits made while the dialog was open may have moved or removed the run.
  if (formula == null || editor.isDisposed || formulaAt() != current) return;
  final tx = editor.transaction;
  if (formula.isEmpty) {
    tx.deleteText(node, index, 1);
  } else {
    tx.formatText(node, index, 1, {NoteFormat.formulaKey: formula});
  }
  await editor.apply(tx);
}

/// Renders inline equations. Everything else goes to [fallback] (Noted's
/// link handling, `linkTextSpanDecorator`; never appflowy's own decorator,
/// whose link menu can't be closed by a lock).
TextSpanDecoratorForAttribute mathTextSpanDecorator(
  EditorState editor, {
  required TextSpanDecoratorForAttribute fallback,
}) =>
    (context, node, index, text, before, after) {
      final formula = text.attributes?[NoteFormat.formulaKey];
      if (formula is! String) {
        return fallback(context, node, index, text, before, after);
      }
      final style = before.style ?? const TextStyle();
      // Runs with the same formula merge into one text insert, but each
      // character is still one equation.
      return TextSpan(
        children: [
          for (var i = 0; i < text.text.length; i++)
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: _InlineMath(
                formula: formula,
                style: style,
                onTap: editor.editable
                    ? () => editMathInline(context, editor, node, index + i)
                    : null,
              ),
            ),
        ],
      );
    };

/// Like [mathTextSpanDecorator] for the light view, which has no editor:
/// inline equations are drawn the same way, and [onEdit] is called with the
/// node and the index of the equation when one is clicked (null: not
/// clickable). [fallback] makes the span of every other run.
TextSpanDecoratorForAttribute lightMathSpanDecorator({
  required TextSpanDecoratorForAttribute fallback,
  required void Function(BuildContext context, Node node, int index)? onEdit,
}) => (context, node, index, text, before, after) {
  final formula = text.attributes?[NoteFormat.formulaKey];
  if (formula is! String) {
    return fallback(context, node, index, text, before, after);
  }
  final style = before.style ?? const TextStyle();
  return TextSpan(
    children: [
      for (var i = 0; i < text.text.length; i++)
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: _InlineMath(
            formula: formula,
            style: style,
            onTap: onEdit == null
                ? null
                : () => onEdit(context, node, index + i),
          ),
        ),
    ],
  );
};

class _InlineMath extends StatelessWidget {
  const _InlineMath({
    required this.formula,
    required this.style,
    required this.onTap,
  });

  final String formula;
  final TextStyle style;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final child = MathView(formula: formula, display: false, style: style);
    if (onTap == null) return child;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: child,
      ),
    );
  }
}

/// Typing right after an equation must not continue it, so `formula` is not
/// inherited by the text appflowy inserts next to an inline equation.
///
/// appflowy decides which attributes new text inherits in one global
/// function; this wraps it once.
void installMathSlicing() {
  if (_slicingInstalled) return;
  _slicingInstalled = true;
  final inner = appflowyEditorSliceAttributes;
  appflowyEditorSliceAttributes = (delta, index) {
    final attributes = inner?.call(delta, index);
    if (attributes == null || !attributes.containsKey(NoteFormat.formulaKey)) {
      return attributes;
    }
    final rest = {...attributes}..remove(NoteFormat.formulaKey);
    return rest.isEmpty ? null : rest;
  };
}

bool _slicingInstalled = false;

/// The block equation component, shaped like appflowy's divider: one block
/// with no text, selectable as a whole.
class MathBlockComponentBuilder extends BlockComponentBuilder {
  MathBlockComponentBuilder(this.editor, {super.configuration});

  final EditorState editor;

  @override
  BlockComponentWidget build(BlockComponentContext blockComponentContext) {
    final node = blockComponentContext.node;
    return MathBlockComponentWidget(
      key: node.key,
      node: node,
      editor: editor,
      configuration: configuration,
      showActions: showActions(node),
      actionBuilder: (context, state) =>
          actionBuilder(blockComponentContext, state),
      actionTrailingBuilder: (context, state) =>
          actionTrailingBuilder(blockComponentContext, state),
    );
  }

  @override
  BlockComponentValidate get validate =>
      (node) => node.children.isEmpty;
}

/// The inside of an equation block: the rendered formula, centred, with the
/// find highlight when its source matches and a click target when [onTap] is
/// given. Shared by the editor's block and the light view's, which must look
/// the same.
Widget mathBlockContent(
  BuildContext context, {
  required Node node,
  required TextStyle textStyle,
  required VoidCallback? onTap,
}) {
  final formula = node.attributes[NoteFormat.formulaKey];
  Widget child = Center(
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: MathView(
        formula: formula is String ? formula : '',
        display: true,
        style: textStyle.copyWith(fontSize: DesignType.boxTitle.fontSize),
      ),
    ),
  );
  // Find on page: an equation block whose source matches is highlighted
  // (it shows math, not source, so the block is marked as a whole).
  final hits = NoteFindScope.of(context)?.hitsFor(node);
  if (hits != null) {
    child = DecoratedBox(
      key: ValueKey(
        hits.any((h) => h.current) ? 'find-math-current' : 'find-math-match',
      ),
      decoration: equationFindDecoration(
        context,
        current: hits.any((h) => h.current),
        radius: 6,
      ),
      child: child,
    );
  }
  if (onTap != null) {
    child = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: child,
      ),
    );
  }
  return child;
}

class MathBlockComponentWidget extends BlockComponentStatefulWidget {
  const MathBlockComponentWidget({
    super.key,
    required super.node,
    required this.editor,
    super.showActions,
    super.actionBuilder,
    super.actionTrailingBuilder,
    super.configuration = const BlockComponentConfiguration(),
  });

  final EditorState editor;

  @override
  State<MathBlockComponentWidget> createState() =>
      _MathBlockComponentWidgetState();
}

class _MathBlockComponentWidgetState extends State<MathBlockComponentWidget>
    with SelectableMixin, BlockComponentConfigurable {
  @override
  BlockComponentConfiguration get configuration => widget.configuration;

  @override
  Node get node => widget.node;

  final GlobalKey _contentKey = GlobalKey();

  RenderBox? get _renderBox => context.findRenderObject() as RenderBox?;

  @override
  Widget build(BuildContext context) {
    final editor = widget.editor;
    Widget child = mathBlockContent(
      context,
      node: node,
      textStyle: editor.editorStyle.textStyleConfiguration.text,
      onTap: editor.editable
          ? () => editMathBlock(context, editor, node)
          : null,
    );
    child = Padding(key: _contentKey, padding: padding, child: child);

    child = BlockSelectionContainer(
      node: node,
      delegate: this,
      listenable: editor.selectionNotifier,
      remoteSelection: editor.remoteSelections,
      blockColor: editor.editorStyle.selectionColor,
      cursorColor: editor.editorStyle.cursorColor,
      selectionColor: editor.editorStyle.selectionColor,
      supportTypes: const [
        BlockSelectionType.block,
        BlockSelectionType.cursor,
        BlockSelectionType.selection,
      ],
      child: child,
    );

    if (widget.showActions && widget.actionBuilder != null) {
      child = BlockComponentActionWrapper(
        node: node,
        actionBuilder: widget.actionBuilder!,
        actionTrailingBuilder: widget.actionTrailingBuilder,
        child: child,
      );
    }

    return Padding(padding: margin, child: child);
  }

  @override
  Position start() => Position(path: widget.node.path);

  @override
  Position end() => Position(path: widget.node.path, offset: 1);

  @override
  Position getPositionInOffset(Offset start) => end();

  @override
  bool get shouldCursorBlink => false;

  @override
  CursorStyle get cursorStyle => CursorStyle.cover;

  @override
  Rect getBlockRect({bool shiftWithBaseOffset = false}) =>
      getRectsInSelection(Selection.invalid()).first;

  @override
  Rect? getCursorRectInPosition(
    Position position, {
    bool shiftWithBaseOffset = false,
  }) {
    if (_renderBox == null) return null;
    return getRectsInSelection(
      Selection.collapsed(position),
      shiftWithBaseOffset: shiftWithBaseOffset,
    ).firstOrNull;
  }

  @override
  List<Rect> getRectsInSelection(
    Selection selection, {
    bool shiftWithBaseOffset = false,
  }) {
    final parentBox = _renderBox;
    if (parentBox == null) return [];
    final contentBox = _contentKey.currentContext?.findRenderObject();
    if (contentBox is RenderBox) {
      return [
        (shiftWithBaseOffset
                ? contentBox.localToGlobal(Offset.zero, ancestor: parentBox)
                : Offset.zero) &
            contentBox.size,
      ];
    }
    return [Offset.zero & parentBox.size];
  }

  @override
  Selection getSelectionInRange(Offset start, Offset end) =>
      Selection.single(path: widget.node.path, startOffset: 0, endOffset: 1);

  @override
  Offset localToGlobal(Offset offset, {bool shiftWithBaseOffset = false}) =>
      _renderBox!.localToGlobal(offset);

  @override
  TextDirection textDirection() => TextDirection.ltr;
}
