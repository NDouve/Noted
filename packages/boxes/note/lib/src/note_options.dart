// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show FutureOr;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show DesignMetrics;

import 'note_page_undo.dart';

/// How another box type marks some of the note blocks it shows (for
/// example the AI box marks blocks an AI wrote). Opt-in: the note box itself
/// uses none.
final class NoteBlockMark {
  const NoteBlockMark({
    required this.dataKey,
    required this.isMarked,
    required this.color,
  });

  /// A top-level block is only a candidate while its data has this key; the
  /// check is cheap, [isMarked] runs only for those blocks.
  final String dataKey;

  /// Whether the block, given as JSON (`type`, `data`, `children`), is
  /// marked. Must not change the map.
  final bool Function(Map<String, Object?> block) isMarked;

  /// The color of the thin bar drawn at the left of a marked block.
  final Color Function(BuildContext context) color;
}

/// Options for [NoteEditorView]. The defaults are the plain note box.
final class NoteEditorOptions {
  const NoteEditorOptions({
    this.blockMark,
    this.beforeCommit,
    this.copyHandler,
    this.lockSignal,
    this.flushSignal,
    this.clearHistorySignal,
    this.stepsForgotten,
    this.privateInput = false,
    this.documentCurrent,
    this.cutRefused,
    this.cutStale,
    this.textRefused,
    this.pageUndo,
  });

  /// Marks some top-level blocks, in the editor and in the light view alike.
  /// The mark is drawn beside the block and takes no room.
  final NoteBlockMark? blockMark;

  /// Runs on the document JSON (`{"document": {...}}`) just before the
  /// editor commits it. Returns the JSON to commit; it must not change the
  /// map it is given (that is the editor's live data), but may return a
  /// copy.
  final Map<String, Object?> Function(Map<String, Object?> document)?
  beforeCommit;

  /// Takes copy and cut (Ctrl/Cmd+C and +X) instead of the clipboard: it is
  /// given the plain text of the selection, and nothing is written to the
  /// clipboard by the editor. It returns whether the text was copied; Cut
  /// deletes the selection only after it returned true. Null: the editor's
  /// own copy and cut.
  ///
  /// The editor's auxiliary text fields (the link dialog) copy and cut
  /// through it too.
  final FutureOr<bool> Function(String text)? copyHandler;

  /// Fires when the auxiliary editors this note opens (the link dialog) must
  /// close and clear what they hold, a waiting Cut must give up and the
  /// editor's private images must stop: the host ended this editor's
  /// generation (it locked the box or replaced the editor). Null: they stay
  /// until the user closes them.
  final Listenable? lockSignal;

  /// Fires when the host is about to end this editor's generation while it can
  /// still save: typed text the editor holds back (on iOS and Android it is
  /// applied a moment after it arrives) is applied and committed before the
  /// signal returns. Never during a build. Null: it is applied in its own time.
  final Listenable? flushSignal;

  /// Fires when what was typed before must not come back by Undo or Redo (an
  /// encrypted box's passphrase changed): the editor forgets its steps, and keeps its
  /// text, caret and generation. It may fire in a build. Null: never.
  final Listenable? clearHistorySignal;

  /// Called when the editor forgets steps it had, to undo or redo. Never their text.
  final VoidCallback? stepsForgotten;

  /// Whether the host's record still holds what this editor shows. A Cut
  /// deletes only while it returns true (a sync may have replaced the record
  /// while the Cut waited for its copy). Null: always.
  final bool Function()? documentCurrent;

  /// Called when a Cut is refused because the selection holds more than text
  /// (an image, an equation, a table's structure, a link or a mention): nothing
  /// was copied or deleted.
  final VoidCallback? cutRefused;

  /// Called when a Cut is refused before its copy because [documentCurrent] is
  /// false: nothing was copied or deleted, so no copy is left without its delete.
  final VoidCallback? cutStale;

  /// Called when a Cut or a Copy is refused because its text can't be held whole
  /// by the system clipboard (it contains U+0000): nothing was copied or deleted.
  final VoidCallback? textRefused;

  /// Opens the keyboard with learning, suggestions and autocorrect off (an
  /// encrypted box's editor; invariant 3). Default: the platform's own.
  final bool privateInput;

  /// How an editing session becomes one page undo step, which holds the
  /// document in the clear for as long as the page is open. Null (the default):
  /// none is recorded, as an encrypted box must have it (invariant 3).
  final NotePageUndo? pageUndo;
}

/// Binding an editor to the signals of its host.
extension NoteEditorSignals on NoteEditorOptions {
  /// Empties the Undo and Redo of [editor], telling [stepsForgotten] if it had steps.
  void forgetSteps(EditorState? editor) {
    final steps = editor?.undoManager;
    if (steps == null) return;
    if (steps.undoStack.isNonEmpty || steps.redoStack.isNonEmpty) stepsForgotten?.call();
    steps.undoStack.clear();
    steps.redoStack.clear();
  }

  void listen({required VoidCallback flush, required VoidCallback clearHistory}) {
    flushSignal?.addListener(flush);
    clearHistorySignal?.addListener(clearHistory);
  }

  void stopListening({required VoidCallback flush, required VoidCallback clearHistory}) {
    flushSignal?.removeListener(flush);
    clearHistorySignal?.removeListener(clearHistory);
  }
}

/// Wraps [child], a top-level block, with the mark of [mark] while it is
/// marked. Listens to [node], so typing ends the mark at once.
class MarkedBlock extends StatefulWidget {
  const MarkedBlock({
    super.key,
    required this.node,
    required this.mark,
    required this.child,
  });

  final Node node;
  final NoteBlockMark mark;
  final Widget child;

  @override
  State<MarkedBlock> createState() => _MarkedBlockState();
}

class _MarkedBlockState extends State<MarkedBlock> {
  @override
  void initState() {
    super.initState();
    widget.node.addListener(_changed);
  }

  @override
  void didUpdateWidget(MarkedBlock old) {
    super.didUpdateWidget(old);
    if (old.node != widget.node) {
      old.node.removeListener(_changed);
      widget.node.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.node.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The height of the block's own row, without nested children the user
  /// wrote under it; null while unmeasured or when the children can't be
  /// measured (the bar then spans the whole block).
  double? _ownHeight;

  void _measure() {
    if (!mounted) return;
    double? own;
    if (widget.node.children.isNotEmpty) {
      final size = context.size;
      var children = 0.0;
      var known = size != null;
      for (final c in widget.node.children) {
        final h = c.key.currentContext?.size?.height;
        if (h == null) {
          known = false;
          break;
        }
        children += h;
      }
      if (known) own = (size!.height - children).clamp(0.0, size.height);
    }
    final old = _ownHeight;
    if ((own == null) != (old == null) || (own != null && (own - old!).abs() > 0.5)) {
      setState(() => _ownHeight = own);
    }
  }

  /// A copy of [n] as JSON, without touching it (`Node.toJson` hands out
  /// the live attributes).
  Map<String, Object?> _json(Node n) => {
    'type': n.type,
    'data': Map<String, Object?>.of(n.attributes),
    if (n.children.isNotEmpty) 'children': [for (final c in n.children) _json(c)],
  };

  @override
  Widget build(BuildContext context) {
    final mark = widget.mark;
    if (!widget.node.attributes.containsKey(mark.dataKey) ||
        !mark.isMarked(_json(widget.node))) {
      return widget.child;
    }
    if (widget.node.children.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    } else if (_ownHeight != null) {
      _ownHeight = null;
    }
    return Stack(
      clipBehavior: Clip.none,
      // The block gets the constraints it would get without the mark.
      fit: StackFit.passthrough,
      children: [
        widget.child,
        Positioned(
          left: -DesignMetrics.space1 - 2,
          // Full height, so the bars of consecutive marked blocks meet.
          top: 0,
          // Down to the end of the block's own row, not across children.
          bottom: _ownHeight == null ? 0 : null,
          height: _ownHeight,
          width: 2,
          child: IgnorePointer(
            child: DecoratedBox(
              key: const ValueKey('note-block-mark'),
              decoration: BoxDecoration(
                color: mark.color(context),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
