// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'dart:async' show unawaited;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show CanvasController, DesignType, DialogBodyWithNotice, NotedMetrics, showTypedTextNotice;
import 'package:noted_core/noted_core.dart' show BoxRecord, LiveBox;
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
    return Tooltip(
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
///
/// [store] puts a formula in the note now; false when the note can't take it any
/// more (it was changed elsewhere, its page was locked or left) or no longer
/// holds the last one stored. While the dialog holds a changed one it is
/// registered with the page's canvas ([NoteEditorState.drafts], never in an
/// encrypted box): a page that saves, closes or locks stores it first, and the
/// dialog stays open. Cancel puts [initial] back when one was stored; if it can't,
/// a notice says so.
Future<String?> showMathDialog(
  BuildContext context, {
  required String initial,
  required bool block,
  EditorState? editor,
  bool Function(String formula)? store,
}) {
  final options = editor is NoteEditorState ? editor.options : null;
  final drafts = store != null && editor is NoteEditorState ? editor.drafts?.call() : null;
  final hold = DialogHold(
    initial: initial,
    copyHandler: options?.copyHandler,
    lockSignal: options?.lockSignal,
  );
  return showDialog<String>(
    context: context,
    useRootNavigator: true,
    builder: (_) => _MathDialog(
      hold: hold,
      block: block,
      draft: drafts == null ? null : (canvas: drafts.canvas, boxId: drafts.boxId, store: store!),
    ),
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
  const _MathDialog({required this.hold, required this.block, this.draft});

  /// The formula, the secure copy and the lock signal: emptied when the dialog
  /// closes (see [DialogHold]).
  final DialogHold hold;
  final bool block;

  /// Where the formula is registered as a draft; null for a dialog without a
  /// page, or in an encrypted box.
  final ({CanvasController canvas, String boxId, bool Function(String formula) store})? draft;

  @override
  State<_MathDialog> createState() => _MathDialogState();
}

class _MathDialogState extends State<_MathDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.hold.initial,
  );

  // The formula as the note has it.
  late String _stored = widget.hold.initial.trim();
  bool _closed = false;

  // The formula typed last, for the notice of [_takeBack]: the field is empty by
  // then. Kept only with a draft, so never in an encrypted box.
  String _typed = '';

  // For Cancel, once a draft was stored: the formula from before, and the box
  // from before the first one and after the last.
  String? _first;
  BoxRecord? _before, _after;

  // Whether the page was locked while the dialog is open.
  bool _locked = false;

  @override
  void initState() {
    super.initState();
    if (widget.draft == null) return;
    _controller.addListener(_register);
    widget.draft!.canvas.addListener(_canvasChanged);
    _canvasChanged();
  }

  void _canvasChanged() => _locked = _locked || widget.draft!.canvas.readOnly;

  BoxRecord? get _box => switch (widget.draft!.canvas.page.node(widget.draft!.boxId)) {
    final BoxRecord box => box,
    _ => null,
  };

  // Registers the formula while it is another than the note has. An emptied field
  // is no text to keep.
  void _register() {
    final canvas = widget.draft!.canvas;
    final text = _controller.text.trim();
    if (text.isNotEmpty) _typed = text;
    if (_closed || canvas.isDisposed || text.isEmpty || text == _stored) return canvas.removeEditorCommit(_commitDraft);
    canvas.addEditorCommit(_commitDraft, boxId: widget.draft!.boxId);
  }

  void _commitDraft() {
    _store();
  }

  // Puts the formula in the note. False, said in the dialog, when it can't be.
  bool _store() {
    final text = _controller.text.trim();
    final before = _box;
    final isStored = !widget.draft!.canvas.readOnly && widget.draft!.store(text);
    if (isStored) {
      _stored = text;
      _first ??= widget.hold.initial;
      _before ??= before;
      _after = _box;
      widget.draft!.canvas.removeEditorCommit(_commitDraft);
    }
    if (mounted) setState(() => _refused = !isStored);
    return !_refused;
  }

  bool _refused = false;

  void _done() {
    final text = _controller.text.trim();
    if (widget.draft != null && (text != _stored || _isGone(text)) && (text.isNotEmpty || _first != null) && !_store()) return;
    _isDone = true;
    Navigator.of(context).pop(text);
  }

  // Whether [text], stored as a draft, was taken out of the note elsewhere since.
  bool _isGone(String text) {
    final data = _box?.data;
    if (_first == null || text.isEmpty || data == _after?.data) return false;
    bool holds(Object? json) => switch (json) {
      final Map<Object?, Object?> map => map[NoteFormat.formulaKey] == text || map.values.any(holds),
      final List<Object?> list => list.any(holds),
      _ => false,
    };
    return !holds(data?.decode());
  }

  bool _isDone = false;

  // Closed by Cancel, Escape or a click outside: what the drafts stored is taken
  // back, if the note still holds it.
  void _takeBack() {
    final first = _first;
    if (_isDone || first == null || first.trim() == _stored) return;
    final canvas = widget.draft!.canvas;
    if (!canvas.readOnly && (widget.draft!.store(first) || _putBoxBack(canvas))) return;
    // Said to be in the note only while the box holds just what the drafts made.
    final isLocked = canvas.readOnly && !canvas.isDisposed && _box != null && _box?.data == _after?.data;
    showTypedTextNotice(
      ScaffoldMessenger.maybeOf(context),
      message: isLocked
          ? 'This page is locked, so the equation you cancelled is still in the note:'
          : 'This note was changed elsewhere, so cancelling left it as it is now. You typed:',
      text: isLocked ? _stored : _typed,
    );
  }

  // The note's editor is gone (its page was locked meanwhile): the box goes back
  // to what it held, only if it holds just what the drafts made of it.
  bool _putBoxBack(CanvasController canvas) {
    final before = _before;
    final now = _box;
    if (canvas.isDisposed || before == null || now == null || now.data != _after?.data) return false;
    final was = canvas.modules.codecs.resolve(before);
    return was is LiveBox && canvas.replaceBoxData({now.id: was.data}) == 1;
  }

  void _endDraft() {
    _closed = true;
    if (widget.draft == null) return;
    _controller.removeListener(_register);
    widget.draft!.canvas.removeListener(_canvasChanged);
    widget.draft!.canvas.removeEditorCommit(_commitDraft);
  }

  @override
  void dispose() {
    _endDraft();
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
      child: PopScope(
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop || _closed) return;
          _endDraft();
          _takeBack();
        },
        child: emptiedOnPop([_controller], _dialog(context, style)),
      ),
    );
  }

  Widget _dialog(BuildContext context, TextStyle style) {
    return AlertDialog(
      title: Text(widget.block ? 'Equation' : 'Inline equation'),
      content: SizedBox(
        width: 420,
        child: DialogBodyWithNotice(
          notice: _refused
              ? "${_locked ? 'This page was locked while you typed' : 'This note was changed elsewhere'}, so the equation can't go in the note. "
                    'Copy it before you close this.'
              : null,
          noticeKey: const ValueKey('math-refused'),
          noticeStyle: TextStyle(color: Theme.of(context).colorScheme.error),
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
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _done,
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
  Future<void> apply(Transaction tx, {bool isDraft = false}) async {
    final undo = editor.undoManager.undoStack;
    if (inserted == null || undo.isEmpty || !identical(undo.last, inserted)) {
      return editor.apply(tx, withUpdateSelection: !isDraft);
    }
    inserted.addAll(tx.operations);
    if (!isDraft) inserted.afterSelection = tx.afterSelection;
    await editor.apply(
      tx,
      options: const ApplyOptions(source: TransactionSource.none),
      withUpdateSelection: !isDraft,
    );
  }

  Object? now() => node.attributes[NoteFormat.formulaKey];
  // The dialog is still open when it is a draft: a moved selection takes the
  // keyboard from it.
  Future<void> put(String formula, {bool isDraft = false}) {
    final tx = editor.transaction
      ..updateNode(node, {NoteFormat.formulaKey: formula});
    if (!isDraft) tx.afterSelection = caret;
    return apply(tx, isDraft: isDraft);
  }

  final initial = now();
  var last = initial;
  final formula = await showMathDialog(
    context,
    initial: initial is String ? initial : '',
    block: true,
    editor: editor,
    store: (formula) {
      if (node.parent == null || editor.isDisposed || now() != last) return false;
      last = formula;
      unawaited(put(formula, isDraft: true)); // applied at once
      return true;
    },
  );
  final current = now();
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
  await put(formula);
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

  var current = formulaAt();
  if (current == null) return;
  // Edits made while the dialog was open may have moved or removed the run.
  bool there() => !editor.isDisposed && formulaAt() == current;
  Future<void> put(String formula) async {
    if (!there() || formula == current) return;
    current = formula;
    final tx = editor.transaction;
    if (formula.isEmpty) {
      tx.deleteText(node, index, 1);
    } else {
      tx.formatText(node, index, 1, {NoteFormat.formulaKey: formula});
    }
    // The dialog is still open when it is a draft: a moved selection takes the
    // keyboard from it.
    await editor.apply(tx, withUpdateSelection: false);
  }

  final formula = await showMathDialog(
    context,
    initial: current!,
    block: false,
    editor: editor,
    store: (formula) {
      if (!there()) return false;
      unawaited(put(formula)); // applied at once
      return true;
    },
  );
  if (formula == null) return;
  await put(formula);
  // Emptied, it is gone: the caret goes where it was.
  if (current!.isEmpty && node.parent != null && !editor.isDisposed) {
    await editor.updateSelectionWithReason(
      Selection.collapsed(Position(path: node.path, offset: math.min(index, node.delta?.length ?? 0))),
    );
  }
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
