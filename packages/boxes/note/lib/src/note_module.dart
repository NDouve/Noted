// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'math_blocks.dart';
import 'math_input.dart';
import 'note_caret.dart';
import 'note_clipboard.dart';
import 'note_codec.dart';
import 'note_commands.dart';
import 'note_editor_state.dart';
import 'note_find.dart';
import 'note_link.dart';
import 'note_light_view.dart';
import 'note_options.dart';
import 'note_page_undo.dart';
import 'note_theme.dart';
import 'table_formulas.dart';
import 'table_menu.dart';
import 'table_headers.dart';
import 'vertical_caret.dart';

/// The plain note box module: an appflowy_editor document that grows with
/// its content (0004, 0015). Always on; it is the box a click creates.
///
/// A note shows its blocks in a light view (`note_light_view.dart`) and
/// builds the real editor only while it is being edited: a page can hold
/// hundreds of notes and an editor per note made opening the page and every
/// frame slow.
final class NoteModule extends BoxModule<NoteData> {
  const NoteModule();

  @override
  BoxCodec<NoteData> get codec => const NoteCodec();

  @override
  NoteData dataForTypedText(String text) => NoteData({
    'document': {
      'type': 'page',
      'children': [
        for (final line in text.split('\n'))
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                if (line.isNotEmpty) {'insert': line},
              ],
            },
          },
      ],
    },
  });

  @override
  Widget buildEditor(BuildContext context, BoxContext<NoteData> box) =>
      _NoteEditor(box: box, editable: true, options: const NoteEditorOptions(pageUndo: plainNotePageUndo));

  @override
  Widget buildView(BuildContext context, BoxContext<NoteData> box) =>
      _NoteEditor(box: box, editable: false);

  @override
  bool linkAt(String boxId, Offset global) {
    for (final s in (_NoteEditorState._live[boxId] ?? const <_NoteEditorState>[]).reversed) {
      if (s.mounted) return s._hasLinkAt(global);
    }
    return false;
  }

  @override
  List<Command> commands(CommandHost host) => noteCommands(host);

  @override
  List<ExportFormat> exportFormats(NoteData data) =>
      const [ExportFormat.text, ExportFormat.markdown, ExportFormat.html, ExportFormat.png];

  /// The note as plain text, escaped markdown or a standalone page, from the
  /// saved data, or as the host'"'"'s picture of its read-only view.
  @override
  Future<ExportedFile?> export(NoteData data, ExportFormat format, ExportContext context) async =>
      switch (format.id) {
        'text' => ExportedFile('', utf8.encode(const NoteCodec().snapshotText(data))),
        'markdown' => ExportedFile('', utf8.encode(noteToMarkdown(data.document, export: true))),
        'html' => ExportedFile('', utf8.encode(noteToHtml(data.document))),
        'png' => switch (await context.renderView()) {
          final png? => ExportedFile('', png),
          _ => null,
        },
        _ => null,
      };

  /// The file name suffix of the import file the app hands over: the blocks
  /// of a note as `{"version":1,"blocks":[...]}` (an agreement between the
  /// app's import and this module, not part of the Box API). [fileAffinity]
  /// stays 0, so a dropped or pasted file never reaches [createFromFile].
  static const String blocksFileSuffix = '.noted-blocks.json';

  /// A note from an import file (`<stem>.noted-blocks.json`, its blocks
  /// checked as saved note data is) or from a markdown file (`.md`,
  /// `.markdown`, through [markdownToNoteBlocks]). Null for anything else,
  /// an invalid file or no content. Nothing is stored.
  @override
  Future<(NoteData, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async {
    final name = file.name.toLowerCase();
    List<Map<String, Object?>>? blocks;
    if (name.endsWith(blocksFileSuffix)) {
      blocks = decodeNoteBlocksFile(file.bytes);
    } else if (name.endsWith('.md') || name.endsWith('.markdown')) {
      final b = markdownToNoteBlocks(utf8.decode(file.bytes, allowMalformed: true));
      blocks = b.isEmpty ? null : b;
    }
    if (blocks == null) return null;
    var cols = 0;
    for (final b in blocks) {
      if (b['type'] != NoteFormat.tableType) continue;
      final n = (b['data'] as Map?)?['colsLen'];
      if (n is int && n > cols) cols = n;
    }
    final width = cols == 0 ? 480.0 : (cols * 160.0 + 40).clamp(480.0, 1100.0);
    final data = NoteData({
      'document': {'type': 'page', 'children': blocks},
    });
    return (data, Size(width, 40));
  }
}

/// Copies what is selected in a note on the page of [canvas], as Ctrl+C in that note
/// does: for a button, where there is no keyboard. Null when no text is selected, and
/// false when the clipboard didn't take it.
Future<bool>? copySelectedNoteText(CanvasController canvas) {
  for (final s in _NoteEditorState._live.values.expand((l) => l)) {
    final editor = s._editor;
    if (editor == null || editor.isDisposed || !identical(_NoteEditorState._canvasOf(s), canvas)) continue;
    final selection = editor.selection?.normalized;
    if (selection == null || selection.isCollapsed) continue;
    if (blocksText(selectedBlocks(editor, selection)).isNotEmpty) return NoteClipboard.copySelection(editor);
  }
  return null;
}

/// The note box's editor and read-only view for a [NoteData] box, for box
/// types that show a note document (for example the AI box). With the
/// default [options] it is exactly the plain note box.
class NoteEditorView extends StatelessWidget {
  const NoteEditorView({
    super.key,
    required this.box,
    required this.editable,
    this.options = const NoteEditorOptions(),
  });

  final BoxContext<NoteData> box;
  final bool editable;
  final NoteEditorOptions options;

  @override
  Widget build(BuildContext context) =>
      _NoteEditor(box: box, editable: editable, options: options);
}

class _NoteEditor extends StatefulWidget {
  const _NoteEditor({
    required this.box,
    required this.editable,
    this.options = const NoteEditorOptions(),
  });

  final BoxContext<NoteData> box;
  final bool editable;
  final NoteEditorOptions options;

  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

/// How many note views of box [boxId] are registered as live (not offscreen).
@visibleForTesting
int noteLiveCount(String boxId) => _NoteEditorState._live[boxId]?.length ?? 0;

/// Test hook: when false every note keeps its editor (the light view is never
/// used), so a test can compare the two.
@visibleForTesting
bool noteLightViewEnabled = true;

/// The standard blocks for the light view, made once per theme and shared by
/// every note: they hold no state, only the configuration the editor's
/// blocks are built from.
ColorScheme? _lightScheme;
Map<String, BlockComponentBuilder>? _lightBuilders;
Map<String, BlockComponentBuilder>? _privateLightBuilders;

Map<String, BlockComponentBuilder> _lightBuildersFor(ColorScheme scheme, {required bool privateImages}) {
  if (_lightBuilders == null || _lightScheme != scheme) {
    _lightScheme = scheme;
    _lightBuilders = themedStandardBlocks(
      scheme,
      paragraphPlaceholder: 'Type here',
    );
    _privateLightBuilders = themedStandardBlocks(
      scheme,
      paragraphPlaceholder: 'Type here',
      privateImages: true,
    );
  }
  return privateImages ? _privateLightBuilders! : _lightBuilders!;
}

class _NoteEditorState extends State<_NoteEditor>
    implements NoteCommandTarget, EditorHistory {
  /// The editor's state, made when the note is first edited and then kept
  /// (also while the light view is shown). Null until then. Its undo history
  /// lasts as long as the editing session ([_endSession]).
  NoteEditorState? _editor;

  /// The note states that are in the tree, by box id.
  static final Map<String, List<_NoteEditorState>> _live = {};

  /// Whether the editor widget is in the tree. Otherwise the light view is.
  bool _editing = false;

  /// The note's document for the light view, made from the data when there
  /// is no editor yet. Never edited.
  Document? _lightDoc;

  /// Built once per editor state: a new map on every build would make the
  /// editor rebuild every block.
  late Map<String, BlockComponentBuilder> _builders;

  /// The typing shortcuts, with the slash menu in the theme's colors.
  late List<CharacterShortcutEvent> _shortcuts;

  /// The theme the builders and shortcuts were made for; null until the
  /// first build.
  ColorScheme? _scheme;
  late EditorScrollController _scroll;
  late StreamSubscription<EditorTransactionValue> _sub;
  final FocusNode _focus = FocusNode(debugLabel: 'note');

  /// How the keyboard opens the note: the light view has no editor to focus.
  late final _NoteDoor _door = _NoteDoor(_openAtEnd);
  final GlobalKey _rootKey = GlobalKey();
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _footerKey = GlobalKey();
  final GlobalKey _lightKey = GlobalKey();
  final GlobalKey _lightHeaderKey = GlobalKey();
  final GlobalKey _lightFooterKey = GlobalKey();
  final GlobalKey<TableHeadersState> _headersKey = GlobalKey();
  late TableFormulas _formulas;
  bool _syncing = false;
  bool _measureScheduled = false;
  bool _revealScheduled = false;
  bool _demoteScheduled = false;
  void Function()? _forgetLock;

  /// The editor is there only because the light view can't draw this note
  /// yet (nobody asked to edit it); it goes back to the light view as soon
  /// as the note can be drawn, without waiting for a focus change.
  bool _forced = false;

  /// The route this note is on; while a menu or dialog is above it the
  /// editor stays (its own overlays take the focus).
  ModalRoute<Object?>? _route;

  /// The data the editor currently shows: either what it was loaded from or
  /// what it last committed.
  late NoteData _shown;

  @override
  void initState() {
    super.initState();
    installMathSlicing();
    installLinkGuard();
    // An encrypted box's lock closes a question before opening a link.
    final lock = widget.options.lockSignal;
    if (lock != null) _forgetLock = registerLinkLockSignal(lock);
    lock?.addListener(_lockFired);
    widget.options.flushSignal?.addListener(_flushInput);
    // A view drawn only to be rasterised for an export is not a box the user
    // works in (Box API 0.18).
    if (!widget.box.offscreen) (_live[widget.box.boxId] ??= []).add(this);
    _focus.addListener(_focusChanged);
    widget.box.find.addListener(_findChanged);
    // The host's hold on the editor focus (an app menu has it for a moment).
    _rebindHold();
    _shown = widget.box.data;
    if (!widget.box.offscreen) _takeCaret();
    // A box a click just created starts as an editor, and so does a note
    // the light view can't draw.
    _forced = !noteLightable(_document.root);
    _editing =
        !noteLightViewEnabled ||
        (widget.editable && (widget.box.autofocus || _carried != null)) ||
        _forced;
  }

  /// The note's blocks: the editor's document once there is an editor, else
  /// a read-only one made from the data.
  Document get _document =>
      _editor?.document ?? (_lightDoc ??= Document.fromJson(_shown.document));

  // Find on page (Box API 0.6). The matches in this note's blocks, found in
  // the note's own snapshot; rebuilt when the query, the current match or
  // the note's content changes.
  BoxFind? _findFor;
  NoteData? _findData;
  NoteFind? _findModel;

  void _findChanged() => _rebuildSoon();

  /// setState that is safe to ask for at any time.
  void _rebuildSoon() {
    if (!mounted) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      setState(() {});
    } else {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
  }

  NoteFind? _currentFind() {
    final f = widget.box.find.value;
    if (f == null) {
      _findFor = null;
      return _findModel = null;
    }
    if (f != _findFor || !identical(_findData, _shown)) {
      _findFor = f;
      _findData = _shown;
      _findModel = NoteFind.build(_shown, f, widget.box.boxId);
    }
    return _findModel;
  }

  // The note commands (insert table, insert equation) act on the editor
  // that has focus.
  // The editor focus hold (CanvasController.editorFocusHeld), or null off a
  // canvas. While it is true the editor stays mounted, and the selection the
  // editor loses with its focus is put back when the focus comes back.
  ValueListenable<bool>? _held;
  Selection? _savedSelection;

  bool get _holding => _held?.value ?? false;

  // Listens to the hold of the controller of the canvas this note is on now:
  // the canvas can be given another controller (another page) without this
  // note being made again.
  void _rebindHold() {
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (!identical(canvas, _canvas)) {
      _dropSession();
      _canvas?.removeListener(_canvasChanged);
      _canvas?.editorHistory.detach(this);
      _canvas = canvas;
      canvas?.addListener(_canvasChanged);
      _offerHistory();
      _own = _pageData();
    }
    final now = canvas?.editorFocusHeld;
    if (identical(now, _held)) return;
    _held?.removeListener(_holdChanged);
    _held = now;
    _savedSelection = null;
    _held?.addListener(_holdChanged);
  }

  void _holdChanged() {
    if (_holding) {
      final editor = _editor;
      if (_editing && editor != null && !editor.isDisposed) _savedSelection = editor.selection;
      return;
    }
    // Released: the demote check runs again, with the real focus.
    _savedSelection = null;
    _scheduleDemote();
  }

  // The editing session -------------------------------------------------
  //
  // With [NoteEditorOptions.pageUndo], what is edited until the note is left is
  // one page undo step (as in the code block, 0282). Every change is in the page
  // already, so the step is only recorded. The editor's own history belongs to
  // the session and goes with it: kept, it would take back what the page's step
  // covers a second time.

  CanvasController? _canvas;

  // The box's data in the page as this note last took it or committed it. A
  // record with other data was changed by someone else.
  RawJson? _own;

  // The page's data before the session's first change; null: no session.
  RawJson? _sessionStart;

  // The page's data before the first of the undos the editor could still redo.
  RawJson? _undoneFrom;

  // In a session that began with an empty note, the longest data it had: what a
  // note filled and emptied in one go held. Null: none, or it began filled.
  RawJson? _fullest;

  bool get _sessionOpen => _sessionStart != null;

  RawJson? _pageData() => switch (_canvas?.page.node(widget.box.boxId)) {
    BoxRecord(:final data) => data,
    _ => null,
  };

  // A change was committed over [before], the page's data until then.
  void _sessionChange(RawJson? before, TransactionSource source) {
    final own = _own;
    final now = _own = _pageData();
    if (widget.options.pageUndo == null) return;
    if (before == null || now == null || identical(now, before) || before != own) {
      // Refused, or made over a change from outside: undoing it would take that
      // change back too (0204).
      _dropHistory();
      return;
    }
    // A table's measurements are not an edit (0066).
    if (source == TransactionSource.none) return;
    if (source == TransactionSource.userEdit) _undoneFrom = null;
    if (source == TransactionSource.undo) _undoneFrom ??= before;
    if (_fullest case final f? when now.text.length > f.text.length) _fullest = now;
    if (_sessionOpen) return;
    _sessionStart = before;
    if (_emptyNote(before)) _fullest = now;
    _canvas?.addEditorCommit(_endSession, boxId: widget.box.boxId);
    // Changed without its editor (a to-do ticked in the light view).
    if (!_focus.hasFocus) _scheduleDemote();
  }

  // Forgets the session and the editor's steps, the change being told of among
  // them: the editor records it only after this.
  void _dropHistory() {
    _dropSession();
    final editor = _editor;
    scheduleMicrotask(() {
      if (editor != null && !editor.isDisposed) _clearHistory(editor);
    });
  }

  static bool _emptyNote(RawJson data) =>
      const NoteCodec().isEmpty(NoteData(data.decode()! as Map<String, Object?>));

  void _clearHistory(EditorState editor) {
    editor.undoManager.undoStack.clear();
    editor.undoManager.redoStack.clear();
    _canvas?.editorHistory.changed();
  }

  // A note made by typing (0318) holds its text already. Once its editor has
  // the keyboard (after appflowy has opened its own text input), the text is
  // put again as a step of the editor's, so Undo takes it, with the caret after.
  void _takeTypedSoon() => scheduleMicrotask(_takeTyped);

  void _takeTyped() {
    final editor = _editor;
    if (!mounted || editor == null || editor.isDisposed || !_focus.hasFocus) return;
    if (editor.selection == null || editor.document.root.children.isEmpty) return;
    final text = _canvas?.takeTypedText(widget.box.boxId);
    if (text == null || text.isEmpty) return;
    final lines = text.split('\n');
    final clear = editor.transaction
      ..deleteNodes([...editor.document.root.children])
      ..insertNode([0], paragraphNode());
    unawaited(editor.apply(clear, options: const ApplyOptions(source: TransactionSource.none), withUpdateSelection: false));
    final put = editor.transaction..insertText(editor.getNodeAtPath([0])!, 0, lines.first);
    if (lines.length > 1) {
      put.insertNodes([1], [for (final line in lines.skip(1)) paragraphNode(text: line)]);
    }
    put.afterSelection = Selection.collapsed(Position(path: [lines.length - 1], offset: lines.last.length));
    unawaited(editor.apply(put));
  }

  // The canvas's Undo and Redo use the editor's own steps first, as Ctrl+Z and
  // Ctrl+Y do here: from the focus until the note is left ([_demote]) or locked.
  void _offerHistory() {
    if (widget.editable && _focus.hasFocus) _canvas?.editorHistory.attach(this);
  }

  @override
  bool get canUndo => _editor?.undoManager.undoStack.isNonEmpty ?? false;

  @override
  bool get canRedo => _editor?.undoManager.redoStack.isNonEmpty ?? false;

  @override
  void undo() => _editor?.undoManager.undo();

  @override
  void redo() => _editor?.undoManager.redo();

  // Forgets the session with no undo step.
  void _dropSession() {
    if (!_sessionOpen) return;
    _sessionStart = _undoneFrom = _fullest = null;
    _canvas?.removeEditorCommit(_endSession);
  }

  // Ends the session: one page undo step if the note differs from what it was,
  // and one page redo step for what the editor could still redo. A new note
  // filled and emptied again is two steps, so its text stays in undo.
  void _endSession() {
    final start = _sessionStart;
    final fullest = _fullest;
    final undone = _undoneFrom;
    final canvas = _canvas;
    final how = widget.options.pageUndo;
    final editor = _editor;
    _dropSession();
    if (start == null || canvas == null || how == null || editor == null || editor.isDisposed) return;
    // A record that changed under the session: no step (0285).
    if (_pageData() == _own) {
      final id = widget.box.boxId;
      final redoable = undone != null && editor.undoManager.redoStack.isNonEmpty;
      if (fullest != null && !redoable && const NoteCodec().isEmpty(_shown) && !_emptyNote(fullest)) {
        canvas.recordContentStep(id, NoteDocumentEdit(how, start));
        canvas.recordContentStep(id, NoteDocumentEdit(how, fullest));
      } else if (!sameNoteDocument(start, _shown)) {
        canvas.recordContentStep(id, NoteDocumentEdit(how, start));
      }
      if (redoable) canvas.recordContentStep(id, NoteDocumentEdit(how, undone), undone: true);
    }
    _clearHistory(editor);
  }

  // A drag or a resize records its own step: what was typed before it goes
  // below that.
  void _canvasChanged() {
    _focusViewChanged();
    if (_sessionOpen && _canvas!.isInteracting) _endSession();
  }

  // The caret over a new editor --------------------------------------------
  //
  // A change from outside gives the note a new document and editor, and an AI or
  // encrypted box a new note state; so does a page that is read-only for a
  // moment. What the caret was at goes with it: the user types on.

  // Taken from the state this one replaces, until this one's document is there.
  CarriedSelection? _carried;

  // Whether this state got its caret that way: it isn't put at the start.
  bool _caretGiven = false;

  // The selection while the page is read-only, for when it no longer is.
  Selection? _paused;

  // Where the next editor starts scrolled to, or where this one was as it went.
  double _scrollTo = 0;

  // The next change of selection leaves the scroll position alone.
  bool _keepScroll = false;

  // Whether the box locked, or an encrypted box replaced this note: nothing of
  // it waits past this frame.
  bool _ended = false;

  // Where the caret was in a note that went as the page became read-only, by
  // the canvas, for a box that shows no note then (an encrypted one): the place
  // only, never text.
  static final Expando<({String boxId, Selection selection, double scroll})> _left = Expando('note caret');

  double _scrollNow() =>
      _headerKey.currentContext?.findAncestorStateOfType<ScrollableState>()?.position.pixels ?? _scrollTo;

  // The selection to give back: the user's here, or the one that waits for the
  // page to be editable again.
  Selection? get _caret =>
      (_focus.hasFocus ? _editor?.selection : null) ?? (_holding ? _savedSelection : null) ?? _paused;

  // Takes the caret from the state of this box on this canvas that goes in this
  // frame, or that went when the page became read-only.
  void _takeCaret() {
    final canvas = _canvas;
    if (canvas == null) return;
    final id = widget.box.boxId;
    final left = _left[canvas];
    _left[canvas] = null;
    for (final s in (_live[id] ?? const <_NoteEditorState>[]).reversed) {
      if (identical(s, this) || !identical(s._canvas, canvas)) continue;
      final selection = s._caret;
      if (selection == null) return;
      // Closed as Focus view showed another box: the caret is not in it any more.
      if (s._ended && canvas.selectedId != id) return;
      final carried = CarriedSelection(s._document.root, selection);
      if (!widget.editable) {
        _scrollTo = s._scrollTo;
        _paused = carried.into(_document.root);
      } else if (s.widget.editable || s._focus.hasFocus || _mayFocus(canvas)) {
        // (A caret that waited can have been left for something else since.)
        _scrollTo = s._scrollTo;
        _carried = carried;
        _caretGiven = true;
      }
      return;
    }
    if (left == null || left.boxId != id || !widget.editable || !_mayFocus(canvas)) return;
    _scrollTo = left.scroll;
    _carried = CarriedSelection(_document.root, left.selection);
    _caretGiven = true;
  }

  @override
  void deactivate() {
    // Before the focus goes with the editor.
    _scrollTo = _scrollNow();
    final canvas = _canvas;
    final selection = _caret;
    if (canvas != null && canvas.readOnly && selection != null && !_ended && !widget.box.offscreen) {
      _left[canvas] = (boxId: widget.box.boxId, selection: selection, scroll: _scrollTo);
    }
    super.deactivate();
  }

  // Whether the user is still at this box: it is selected, and nothing outside
  // the page took the keyboard.
  bool _mayFocus(CanvasController canvas) {
    if (canvas.selectedId != widget.box.boxId) return false;
    final now = FocusManager.instance.primaryFocus;
    if (now == null) return true;
    final here = Focus.maybeOf(context, scopeOk: true, createDependency: false);
    return here == null || identical(now, here) || here.ancestors.contains(now);
  }

  bool _shownInFocusView = false;

  // Focus view that starts with this note not being edited gives it the caret:
  // nothing else on the screen could take what is typed.
  void _focusViewChanged() {
    final shown = _canvas?.focusViewId == widget.box.boxId;
    if (shown == _shownInFocusView) return;
    _shownInFocusView = shown;
    if (!shown || _canvas?.editingId == widget.box.boxId) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted && _shownInFocusView && !_focus.hasFocus) _openAtEnd();
    });
  }

  // The selection at [s], held to what the document still has.
  Selection _fitted(EditorState editor, Selection s) {
    Position fit(Position p) {
      final node = editor.getNodeAtPath(p.path);
      if (node != null) {
        final length = node.delta?.length ?? 0;
        return Position(path: p.path, offset: p.offset > length ? length : p.offset);
      }
      final root = editor.document.root.children;
      if (root.isEmpty) return Position(path: [0]);
      final last = root.last;
      return Position(path: last.path, offset: last.delta?.length ?? 0);
    }

    return Selection(start: fit(s.start), end: fit(s.end));
  }

  // The editor got its focus back while the hold lasts: its selection comes
  // back too, as a UI event (as [_activate] does).
  void _restoreSelection() {
    final saved = _savedSelection;
    final editor = _editor;
    if (saved == null || editor == null || !_holding) return;
    _savedSelection = null;
    _reselect(saved);
  }

  // Selects [saved] in the editor there is now, after the frame that shows it.
  void _reselect(Selection saved, {bool keepScroll = false}) {
    final editor = _editor!;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_editing || editor.isDisposed || !identical(editor, _editor)) return;
      final selection = _fitted(editor, saved);
      _keepScroll = keepScroll && editor.selection != selection;
      editor.updateSelectionWithReason(
        selection,
        reason: SelectionUpdateReason.uiEvent,
      );
    });
  }

  void _focusChanged() {
    NoteCommandFocus.report(
      this,
      focused: widget.editable && _focus.hasFocus,
    );
    if (_focus.hasFocus) {
      _restoreSelection();
      _takeTypedSoon();
    }
    _offerHistory();
    if (!_focus.hasFocus) {
      _scheduleDemote();
    } else if (!_editing) {
      // The editor was on its way out (it is still in the tree until the
      // next frame) and the user got back into it.
      _editing = true;
      _forced = false;
      _rebuildSoon();
    }
  }

  // A single click on a link (see [linkTextSpanDecorator]): Noted's link dialog
  // with Open, Copy and Remove, closed by the box's lock like the Ctrl+K one.
  Future<void> _linkClicked(BuildContext _, Node node, int index, int length) async {
    final editor = _editor;
    if (!mounted || editor == null || editor.isDisposed) return;
    if (!widget.editable) {
      final href = linkOfSelection(
        editor,
        Selection.single(path: node.path, startOffset: index, endOffset: index + length),
      );
      if (href != null) await _viewLink(href);
      return;
    }
    final boxId = widget.box.boxId;
    final canvas = _canvasOf(this);
    await editLinkIn(
      context,
      editor,
      editorNow: () => _liveEditorOf(boxId, canvas),
      copyHandler: widget.options.copyHandler,
      lockSignal: widget.options.lockSignal,
      privateInput: widget.options.privateInput,
      linkActions: true,
    );
  }

  // The dialog of a link in a note that can't be edited.
  Future<void> _viewLink(String href) => viewLink(
    context,
    href,
    copyHandler: widget.options.copyHandler,
    lockSignal: widget.options.lockSignal,
    privateInput: widget.options.privateInput,
  );

  @override
  bool get canInsert =>
      mounted && widget.editable && _editor != null && _focus.hasFocus;

  @override
  EditorState? get commandEditor => canInsert ? _editor : null;

  void _selectionChanged() {
    NoteCommandFocus.edited(this);
    _takeTypedSoon();
  }

  @override
  Future<void> editLink() async {
    final editor = _editor;
    if (!canInsert || editor == null) {
      linkLog('insert link skipped: note not editable');
      return;
    }
    final boxId = widget.box.boxId;
    final canvas = _canvasOf(this);
    await editLinkIn(
      context,
      editor,
      editorNow: () => _liveEditorOf(boxId, canvas),
      copyHandler: widget.options.copyHandler,
      lockSignal: widget.options.lockSignal,
      privateInput: widget.options.privateInput,
    );
  }

  @override
  bool pageHistory({required bool redo}) {
    // The canvas this editor is on; the editor knows its box, not the page.
    final c = mounted
        ? context.findAncestorStateOfType<PageCanvasState>()?.controller
        : null;
    // A mounted canvas's controller is live, so no disposed check is needed
    // (and none is added to the controller's API).
    if (c == null || c.readOnly) return false;
    // An open session is the newest step: undo ends and reverts it (the editor
    // can hold fewer steps than were made), and there is no redo above it (0282).
    final start = _sessionStart;
    final can = redo
        ? c.canRedo && !c.hasOpenEditorCommits
        : c.canUndo || (start != null && !sameNoteDocument(start, _shown));
    if (!can) return false;
    if (redo) {
      c.redo();
      return true;
    }
    // This editor goes with the page's step: what it can redo comes after that.
    // The end of a session records that itself ([_endSession]).
    final own = _editor!.undoManager;
    BoxRecord? redone;
    var steps = 0;
    while (!_sessionOpen && own.redoStack.isNonEmpty) {
      own.redo();
      steps++;
    }
    if (steps > 0) {
      final box = c.page.node(widget.box.boxId);
      if (box is BoxRecord) redone = box;
    }
    for (; steps > 0; steps--) {
      own.undo();
    }
    c.undo(redone: redone);
    return true;
  }

  @override
  void insertFilesBeside(List<IncomingFile> files) => widget.box.insertFilesBeside(files);

  @override
  Future<void> insertTable() async {
    if (canInsert) await insertTableAtCaret(_editor!, context);
  }

  @override
  Future<void> insertEquation() async {
    if (canInsert) await insertEquationAtCaret(_editor!, context);
  }

  // The editor's life ---------------------------------------------------

  // The canvas (page) a note state is on, or null.
  static Object? _canvasOf(_NoteEditorState s) =>
      s.mounted ? s.context.findAncestorStateOfType<PageCanvasState>()?.controller : null;

  /// The editor of the note box [boxId] on the page [canvas] as it is now,
  /// which may not be the one asked about earlier: the box replaces its editor
  /// when its data changes from outside, and a rebuilt box has a new state.
  /// Made if the box has none (it is in the light view); null if the box is
  /// gone or read-only. A box of the same id on another page is never taken.
  static EditorState? _liveEditorOf(String boxId, Object? canvas) {
    for (final state in (_live[boxId] ?? const <_NoteEditorState>[]).reversed) {
      if (!state.mounted || !state.widget.editable) continue;
      if (canvas != null && !identical(_canvasOf(state), canvas)) continue;
      state._ensureEditor();
      return state._editor;
    }
    return null;
  }

  /// Makes the editor state from the note's data, if there is none.
  void _ensureEditor() {
    if (_editor != null) return;
    // Give the editor its own deep copy: it mutates its document in place.
    final json =
        jsonDecode(jsonEncode(_shown.document)) as Map<String, dynamic>;
    final editor = NoteEditorState(
      document: Document.fromJson(json),
      options: widget.options,
    );
    _editor = editor;
    final o = widget.options;
    if (o.copyHandler == null && o.lockSignal == null && !o.privateInput) {
      editor.drafts = () {
        final canvas = mounted ? context.findAncestorStateOfType<PageCanvasState>()?.controller : null;
        return canvas == null ? null : (canvas: canvas, boxId: widget.box.boxId);
      };
    }
    _lightDoc = null;
    _scroll = EditorScrollController(editorState: editor, shrinkWrap: true);
    _formulas = TableFormulas(editor);
    // Fills in the stored value of formula cells that have none (before the
    // listener below, so loading never counts as an edit).
    if (widget.editable) _formulas.initialize();
    _sub = editor.transactionStream.listen(_onTransaction);
    editor.selectionNotifier.addListener(_caretMoved);
    HardwareKeyboard.instance.addHandler(_keyPressed);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointerPressed);
    editor.selectionNotifier.addListener(_selectionChanged);
    editor.toggledStyleNotifier.addListener(_selectionChanged);
    _applyTheme(_scheme!, renderer: false);
  }

  // The commit is the transaction's own ([_onTransaction]).
  void _flushInput() => _editor?.service.keyboardService?.applyWaitingInput();

  // The box locked (an encrypted box): the history keeps the text of every
  // step, so it goes now, without waiting for the frame that removes the
  // editor. Every edit was sealed when it was made, so nothing is lost.
  void _lockFired() {
    _ended = true;
    _canvas?.editorHistory.detach(this);
    // A click on a link in the light view waits with the address.
    cancelReadLinkClick(this);
    final editor = _editor;
    if (editor == null || editor.isDisposed) return;
    // A Cut still waiting for its copy deletes nothing (R1): nothing may be
    // applied to the document after the generation ended, so no history is made.
    editor.revokeCuts();
    // A click on a link that still waits for its menu holds the editor.
    cancelLinkClick(editor);
    // Input still held back would be typed into the editor, and its history,
    // before that frame. What could be sealed was applied by the flush signal.
    editor.service.keyboardService?.dropInput();
    editor.undoManager.undoStack.clear();
    editor.undoManager.redoStack.clear();
  }

  void _disposeEditor() {
    final editor = _editor;
    if (editor == null) return;
    cancelLinkClick(editor);
    editor.selectionNotifier.removeListener(_caretMoved);
    HardwareKeyboard.instance.removeHandler(_keyPressed);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointerPressed);
    _lastCaret = null;
    editor.selectionNotifier.removeListener(_selectionChanged);
    editor.toggledStyleNotifier.removeListener(_selectionChanged);
    _sub.cancel();
    _scroll.dispose();
    editor.dispose();
    _editor = null;
  }

  /// Makes the blocks and the slash menu for [scheme]. The editor widget
  /// only reads the builders when it starts, so on a theme change the
  /// editor's renderer is replaced too.
  void _applyTheme(ColorScheme scheme, {required bool renderer}) {
    final editor = _editor!;
    _scheme = scheme;
    _builders = _blockBuilders(
      editor,
      scheme,
      _formulas,
      privateImages: widget.options.privateInput,
      imageStop: widget.options.lockSignal,
    );
    _shortcuts = _characterShortcuts(scheme, widget.options.privateInput);
    if (renderer) {
      editor.renderer = BlockComponentRenderer(builders: {..._builders});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rebindHold();
    final scheme = Theme.of(context).colorScheme;
    final changed = scheme != _scheme;
    final first = _scheme == null;
    _scheme = scheme;
    if (changed && _editor != null) _applyTheme(scheme, renderer: !first);
    final route = ModalRoute.of(context);
    final covered = _route != null && !_route!.isCurrent;
    _route = route;
    // A menu or dialog above this note just went away.
    if (covered && route != null && route.isCurrent) _scheduleDemote();
    if (first && _editing) {
      _ensureEditor();
      if (_forced) _scheduleDemote();
      final carried = _carried;
      _carried = null;
      if (carried != null) {
        final selection = carried.into(_editor!.document.root);
        if (_holding) {
          _savedSelection = selection;
        } else {
          _reselect(selection, keepScroll: true);
        }
      }
    }
  }

  /// Puts the editor in the tree, with the caret at [selection].
  /// [afterMount] runs once the editor is there.
  void _activate({Selection? selection, VoidCallback? afterMount}) {
    if (!mounted) return;
    _ensureEditor();
    _forced = false;
    if (!_editing) setState(() => _editing = true);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final editor = _editor;
      if (!mounted || !_editing || editor == null || editor.isDisposed) return;
      if (selection != null) {
        // A UI event: the editor takes the keyboard focus. (Only a change of
        // selection does that, and the one it had when it was last in the
        // tree may be the same.)
        editor.selection = null;
        editor.updateSelectionWithReason(
          selection,
          reason: SelectionUpdateReason.uiEvent,
        );
      }
      afterMount?.call();
    });
  }

  // The last block with text in [node], itself included: a list item's children
  // come after its own text.
  static Node? _lastText(Node node) {
    for (final child in node.children.reversed) {
      if (_lastText(child) case final found?) return found;
    }
    return node.delta == null ? null : node;
  }

  // The caret at the end of the note's text: opened from the keyboard, no point
  // was chosen. A picture or divider after it is passed over; the caret is on the
  // last one only if the note has no text at all.
  void _openAtEnd() {
    if (!mounted || !widget.editable) return;
    final last = _lastText(_document.root) ?? _document.root.children.lastOrNull;
    _activate(
      selection: Selection.collapsed(
        last == null ? Position(path: [0]) : Position(path: last.path, offset: last.delta?.length ?? 0),
      ),
    );
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Back to the light view once the editor lost the focus, unless one of
  /// its own menus or dialogs is open or a change is being applied.
  void _scheduleDemote() {
    if (!(_editing || _sessionOpen) || _demoteScheduled) return;
    _demoteScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _demoteScheduled = false;
      _demote();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _demote() {
    final editor = _editor;
    if (!mounted || editor == null) return;
    if (_focus.hasFocus || keepEditorFocusNotifier.shouldKeepFocus || _holding) return;
    final route = _route;
    if (route != null && !route.isCurrent) return;
    _canvas?.editorHistory.detach(this);
    _endSession();
    if (!_editing || !noteLightViewEnabled) return;
    if (!noteLightable(editor.document.root)) return;
    if (_hasTable(editor.document.root)) {
      // appflowy's table adds listeners to its nodes that it never removes,
      // and the ones left by an unmounted editor measure the table with a
      // stale layout and fight the live ones (row heights flip forever
      // after a column is duplicated). So an editor with a table is not
      // mounted a second time: one the user has been in stays; one that was
      // only there for the light view to wait for the table's measurements is thrown away, and the next click
      // makes a new one from the committed data.
      if (!_forced) return;
      if (!noteLightable(Document.fromJson(_shown.document).root)) return;
      setState(() => _editing = false);
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_editing) {
          _disposeEditor();
          _lightDoc = null;
          // The light view was built from the editor's document: build it
          // again from the saved data.
          setState(() {});
        }
      });
      return;
    }
    _scrollTo = 0;
    setState(() => _editing = false);
  }

  void _onTransaction(EditorTransactionValue value) {
    final (time, _, options) = value;
    if (time != TransactionTime.after) return;
    _scheduleMeasure();
    NoteCommandFocus.edited(this);
    if (_forced && _editing && !_focus.hasFocus) _scheduleDemote();
    // Once the editor has recorded this change.
    scheduleMicrotask(() => _canvas?.editorHistory.changed());
    if (!widget.editable || _syncing) return;
    // appflowy keeps what could be redone when typing follows an undo of
    // everything; redone after that it lands in the wrong text.
    if (options.resolvedSource == TransactionSource.userEdit) _editor!.undoManager.redoStack.clear();
    // Formula values, and references after rows or columns changed. Its own
    // transactions come back here and are skipped; this call commits.
    _syncing = true;
    try {
      _formulas.sync(options.resolvedSource);
    } finally {
      _syncing = false;
    }
    final json = _editor!.document.toJson();
    final doc = widget.options.beforeCommit?.call(json) ?? json;
    // Only the document is the editor's: every other key of the box's data
    // (its `settings`, keys of a newer build) is kept as it is.
    final next = NoteData({..._shown.document, ...doc});
    _shown = next;
    final canvas = _canvas;
    final was = canvas?.page.node(widget.box.boxId);
    final before = _pageData();
    widget.box.commit(next);
    final isEdit = options.resolvedSource != TransactionSource.none;
    final page = _editor!.drafts?.call();
    // An encrypted box's note has no drafts: its measurements are no edits either.
    if (page == null && !isEdit && !identical(canvas?.page.node(widget.box.boxId), was)) {
      canvas?.committedView(widget.box.boxId);
    }
    if (page != null && page.canvas.recordEditOver(page.boxId, isEdit: isEdit)) {
      // The page undoes this one.
      _own = _pageData();
      _dropHistory();
    } else {
      _sessionChange(before, options.resolvedSource);
    }
    // Find on page: the highlights follow what was typed.
    if (widget.box.find.value != null) _findChanged();
    // The light view shows the editor's document.
    if (!_editing) _rebuildSoon();
  }

  @override
  void didUpdateWidget(_NoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _rebindHold();
    final own = _own;
    // Whether someone else changed the box since this note last took or
    // committed it (0204).
    final outside = own != (_own = _pageData());
    if (oldWidget.options.lockSignal != widget.options.lockSignal) {
      _forgetLock?.call();
      _forgetLock = null;
      oldWidget.options.lockSignal?.removeListener(_lockFired);
      final lock = widget.options.lockSignal;
      if (lock != null) _forgetLock = registerLinkLockSignal(lock);
      lock?.addListener(_lockFired);
    }
    if (oldWidget.options.flushSignal != widget.options.flushSignal) {
      oldWidget.options.flushSignal?.removeListener(_flushInput);
      widget.options.flushSignal?.addListener(_flushInput);
    }

    if (oldWidget.box.find != widget.box.find) {
      oldWidget.box.find.removeListener(_findChanged);
      widget.box.find.addListener(_findChanged);
    }
    // Data changed outside this editor (for example a reload): start over.
    if (!identical(widget.box.data, _shown)) {
      // The object of the last build again is no change: the host took no commit
      // and nothing came from outside, so the editor keeps its edits and its undo
      // history. So is another object with the last build's content while the
      // page holds what this note last took or committed. The same content is a
      // change when the page says so: an older version of the box came back, and
      // typing on over the newer text would type over what is not in the page.
      if (identical(widget.box.data, oldWidget.box.data) ||
          !outside &&
              jsonEncode(widget.box.data.document) ==
                  jsonEncode(oldWidget.box.data.document)) {
        return;
      }
      // The same content in another object (the host decoded it again): the
      // editor already shows it.
      // A change to the other keys only (the box's settings) leaves the
      // document the editor shows as it is.
      if (jsonEncode(widget.box.data.document['document']) == jsonEncode(_shown.document['document'])) {
        _shown = widget.box.data;
        return;
      }
      _dropSession();
      final caret = _caret;
      final carried = caret == null ? null : CarriedSelection(_document.root, caret);
      _scrollTo = _scrollNow();
      _disposeEditor();
      _lightDoc = null;
      _shown = widget.box.data;
      if (!_editing && !noteLightable(_document.root)) {
        _editing = true;
        _forced = true;
      }
      if (_editing) _ensureEditor();
      _canvas?.editorHistory.changed();
      final selection = carried?.into(_document.root);
      if (_paused != null) _paused = selection;
      if (_savedSelection != null) _savedSelection = selection;
      if (_editing && _focus.hasFocus && selection != null) {
        _reselect(selection, keepScroll: true);
      }
    }
  }

  @override
  void dispose() {
    _forgetLock?.call();
    cancelReadLinkClick(this);
    widget.options.lockSignal?.removeListener(_lockFired);
    widget.options.flushSignal?.removeListener(_flushInput);
    NoteCommandFocus.release(this);
    final live = _live[widget.box.boxId];
    if (live != null && (live..remove(this)).isEmpty) _live.remove(widget.box.boxId);
    widget.box.find.removeListener(_findChanged);
    _held?.removeListener(_holdChanged);
    _focus.removeListener(_focusChanged);
    // An open session has no step: the box is gone, or the page switch or close
    // that takes the note away has ended it ([CanvasController.commitOpenEditors]).
    _dropSession();
    _canvas?.removeListener(_canvasChanged);
    _canvas?.editorHistory.detach(this);
    _disposeEditor();

    _focus.dispose();
    _door.dispose();
    super.dispose();
  }

  /// Whether a link is under the screen point [global]: in the light view
  /// through its own hit test, in the editor through the delta's `href` at
  /// the position (only inside the box).
  bool _hasLinkAt(Offset global) {
    if (!_editing) {
      final root = _lightKey.currentContext?.findRenderObject();
      return root != null && lightHitTest(root, global)?.href != null;
    }
    final editor = _editor;
    final box = context.findRenderObject();
    if (editor == null || box is! RenderBox || !box.hasSize) return false;
    // box.size is in the box's own (unscaled) units, so test in its own space.
    if (!(Offset.zero & box.size).contains(box.globalToLocal(global))) return false;
    return linkGlyphAt(editor, global);
  }

  // The light view's clicks ----------------------------------------------

  void _lightTap(LightHit? hit) {
    if (!mounted || _editing) return;
    if (hit == null) {
      _activate(selection: Selection.collapsed(Position(path: [0])));
      return;
    }
    // A click on a link does what it does in the editor (0267).
    final href = hit.href;
    if (href != null && !widget.editable) {
      readLinkClick(this, '${hit.node.path}:${hit.linkStart}', href, onMenu: () {
        if (mounted) unawaited(_viewLink(href));
      });
      return;
    }
    if (href != null &&
        !HardwareKeyboard.instance.isShiftPressed &&
        (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed)) {
      editorLaunchUrl(href);
      return;
    }
    if (hit.onMath && widget.editable) {
      _lightEditMathBlock(hit.node);
      return;
    }
    _activate(
      selection: Selection.collapsed(
        Position(path: hit.node.path, offset: hit.offset),
      ),
    );
    if (href != null) _clickEnteredLink(hit);
  }

  // The click that entered the note was on a link: the editor counts it.
  void _clickEnteredLink(LightHit hit) {
    final editor = _editor!;
    final node = editor.getNodeAtPath(hit.node.path);
    var index = 0;
    for (final op in node?.delta?.whereType<TextInsert>() ?? const <TextInsert>[]) {
      if (hit.linkStart == index) {
        clickLink(context, editor, node!, index, op, onMenu: _linkClicked);
        return;
      }
      index += op.length;
    }
  }

  void _lightEditMathBlock(Node lightNode) {
    final path = lightNode.path;
    _activate(
      selection: Selection.collapsed(Position(path: path)),
      afterMount: () {
        final editor = _editor;
        final node = editor?.getNodeAtPath(path);
        if (editor != null && node != null && mounted) {
          editMathBlock(context, editor, node);
        }
      },
    );
  }

  void _lightEditMathInline(Node lightNode, int index) {
    final path = lightNode.path;
    _activate(
      selection: Selection.collapsed(Position(path: path, offset: index)),
      afterMount: () {
        final editor = _editor;
        final node = editor?.getNodeAtPath(path);
        if (editor != null && node != null && mounted) {
          editMathInline(context, editor, node, index);
        }
      },
    );
  }

  /// Checks or unchecks a to-do item without putting the editor in the
  /// tree: the change goes through the editor's state, so it can be undone.
  void _lightToggleTodo(Node lightNode) {
    final path = lightNode.path;
    _ensureEditor();
    final editor = _editor!;
    final node = editor.getNodeAtPath(path);
    if (node == null || node.type != TodoListBlockKeys.type) return;
    final checked = node.attributes[TodoListBlockKeys.checked] == true;
    editor.apply(
      editor.transaction
        ..updateNode(node, {TodoListBlockKeys.checked: !checked}),
      withUpdateSelection: false,
    );
  }

  // Layout ----------------------------------------------------------------

  GlobalKey get _headerKeyNow => _editing ? _headerKey : _lightHeaderKey;
  GlobalKey get _footerKeyNow => _editing ? _footerKey : _lightFooterKey;

  /// While the box has auto height: after the next frame, asks the host to
  /// resize the box to fit the document.
  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (!mounted || !widget.box.autoHeight) return;
      final root = _rootKey.currentContext?.findRenderObject();
      if (root is RenderBox && root.hasSize) _fitHeight(root);
    });
  }

  // Whether the last thing the user did was a click or a tap (what they click is
  // in view), and else the key they pressed last.
  bool _clicked = false;
  LogicalKeyboardKey? _lastKey;

  // The selection before the latest change of it.
  Selection? _lastCaret;

  // How often the page may still be asked to show the caret of this change: once,
  // and again when the box grew or scrolled for it.
  int _follow = 0;

  bool _keyPressed(KeyEvent event) {
    if (event is! KeyUpEvent) {
      _clicked = false;
      _lastKey = event.logicalKey;
    }
    return false;
  }

  void _pointerPressed(PointerEvent event) {
    if (event is PointerDownEvent) _clicked = true;
  }

  // The page follows the caret of an edit of the user's own and of a caret key.
  // Not a click, Select all, or a caret given back after a change from outside
  // ([_keepScroll]).
  void _caretMoved() {
    final editor = _editor;
    final selection = editor?.selection;
    if (editor != null && selection != null && !_syncing && !_keepScroll && _focus.hasFocus) {
      final follows = switch (editor.selectionUpdateReason) {
        SelectionUpdateReason.transaction => !_clicked || selection != _lastCaret,
        SelectionUpdateReason.uiEvent => !_clicked && _lastKey != LogicalKeyboardKey.keyA,
        _ => false,
      };
      if (follows) _follow = 2;
      // Typing with a phone's keyboard, which sends no key.
      if (editor.selectionUpdateReason == SelectionUpdateReason.transaction) _clicked = false;
    }
    _lastCaret = selection;
    _scheduleReveal();
  }

  /// Keeps the caret in view: the box scrolls when its height is fixed, and the
  /// page follows what the user types ([_followOnPage]).
  ///
  /// This replaces appflowy's auto-scroll, which is switched off. Its
  /// scroller keeps a 220 px square around the caret in view; in a viewport
  /// shorter than that the square sticks out of both edges at once, and
  /// Flutter's EdgeDraggingAutoScroller scrolls up, down, up... forever: the
  /// app froze. Its caret rectangle is also wrong on a zoomed canvas, so even
  /// with a smaller square it stopped short when zoomed out. Here the caret
  /// is measured correctly at any zoom ([caretOnScreen]) and the editor
  /// scrolls once, just enough to show it, so nothing can loop.
  void _scheduleReveal() {
    if (_revealScheduled) return;
    _revealScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (mounted) _revealCaret();
    });
  }

  void _revealCaret() {
    final editor = _editor;
    final keep = _keepScroll;
    _keepScroll = false;
    final follow = _follow;
    _follow = 0;
    if (editor == null || !_editing || keep) return;
    final selection = editor.selection;
    final header = _headerKey.currentContext;
    if (selection == null || header == null) return;
    final scrollable = Scrollable.maybeOf(header);
    final viewport = scrollable?.context.findRenderObject();
    if (scrollable == null || viewport is! RenderBox || !viewport.hasSize) {
      return;
    }
    final caret = caretOnScreen(editor, selection.end);
    if (caret == null) return;
    final (rect, scale) = caret;
    final visible = MatrixUtils.transformRect(
      viewport.getTransformTo(null),
      Offset.zero & viewport.size,
    );
    final position = scrollable.position;
    double? target;
    if (rect.top < visible.top) {
      target =
          position.pixels - (visible.top - rect.top) / scale - _revealMargin;
    } else if (rect.bottom > visible.bottom) {
      target =
          position.pixels +
          (rect.bottom - visible.bottom) / scale +
          _revealMargin;
    }
    if (target == null) {
      if (follow > 0) _followOnPage(editor, rect);
      return;
    }
    position.jumpTo(
      target.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
    // Where the caret is once the box has scrolled, or grown to its text.
    if (follow > 1) {
      _follow = follow - 1;
      _scheduleReveal();
      SchedulerBinding.instance.ensureVisualUpdate();
    } else if (follow > 0) {
      _followOnPage(editor, rect);
    }
  }

  // Has the page show the caret, at [rect] on the screen. Nothing is laid out
  // for it: the caret is measured for the box already.
  void _followOnPage(EditorState editor, Rect rect) {
    if (_canvas?.showArea(rect) != true) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (editor.isDisposed || !identical(editor, _editor)) return;
      editor.service.keyboardService?.updateCaretPosition();
    });
  }

  /// The editor needs a finite height (it hosts its own Overlay), so it fills
  /// the box and the content is measured instead. In shrink-wrap mode
  /// appflowy lays the document out as a Column of header, blocks, footer:
  /// the content height is the header's top to the footer's bottom, which
  /// holds even while the editor is scrolled. The light view lays its blocks
  /// out the same way and has the same header and footer.
  void _fitHeight(RenderBox root) {
    final header = _headerKeyNow.currentContext?.findRenderObject();
    final footer = _footerKeyNow.currentContext?.findRenderObject();
    if (header is! RenderBox || footer is! RenderBox) return;
    if (!header.hasSize || !footer.hasSize) return;
    final top = header.localToGlobal(Offset.zero, ancestor: root).dy;
    final bottom = footer
        .localToGlobal(Offset(0, footer.size.height), ancestor: root)
        .dy;
    final b = widget.box.bounds;
    final h = math.max(bottom - top, minBoxHeight);
    if ((h - b.height).abs() < 0.5) return;
    widget.box.requestBounds(Rect.fromLTWH(b.left, b.top, b.width, h));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    _scheduleMeasure();
    // A box with a height the user set scrolls its overflow; BoxScrollScope
    // keeps Ctrl+wheel zooming the canvas.
    return BoxScrollScope(
      child: NotificationListener<ScrollNotification>(
        // A table scrolling sideways moves its column headers.
        onNotification: (_) {
          _headersKey.currentState?.refresh();
          return false;
        },
        child: KeyedSubtree(
          key: _rootKey,
          child: RawGestureDetector(
            // Above the light view and the editor, so a drag that starts on
            // the light view keeps going after the editor replaces it.
            excludeFromSemantics: true,
            gestures: {
              _LightDragRecognizer:
                  GestureRecognizerFactoryWithHandlers<_LightDragRecognizer>(
                    () => _LightDragRecognizer(
                      allowed: () => !_editing,
                      debugOwner: this,
                    ),
                    (r) => r
                      ..dragStartBehavior = DragStartBehavior.down
                      ..onStart = _lightDragStart
                      ..onUpdate = _lightDragUpdate
                      ..onEnd = _lightDragFinished
                      ..onCancel = _lightDragEnd,
                  ),
            },
            child: Focus(
              focusNode: _door,
              canRequestFocus: widget.editable,
              skipTraversal: true,
              includeSemantics: false,
              child: NoteFindScope(
                find: _currentFind(),
                child: _editing ? _editorView(scheme) : _lightView(scheme),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // A drag that starts on the light view: the first press mounts the
  // editor with the caret where it was made, and the drag then selects in
  // the editor, as it would have had the editor been there already.

  /// Where the drag started in the document, and where the pointer is now
  /// (null while no drag from the light view is going on).
  Position? _dragAnchor;
  Offset? _dragAt;

  void _lightDragStart(DragStartDetails d) {
    if (_editing) return;
    final root = _lightKey.currentContext?.findRenderObject();
    final hit = root == null ? null : lightHitTest(root, d.globalPosition);
    final anchor = hit == null
        ? Position(path: [0])
        : Position(path: hit.node.path, offset: hit.offset);
    _dragAnchor = anchor;
    _dragAt = d.globalPosition;
    _activate(
      selection: Selection.collapsed(anchor),
      afterMount: _applyDrag,
    );
  }

  void _lightDragUpdate(DragUpdateDetails d) {
    if (_dragAnchor == null) return;
    _dragAt = d.globalPosition;
    _applyDrag();
  }

  void _lightDragFinished(DragEndDetails _) => _lightDragEnd();

  void _lightDragEnd() {
    _dragAnchor = null;
    _dragAt = null;
  }

  /// Selects from the drag's start to the pointer, once the editor is laid
  /// out (before that, the post-mount call does it).
  void _applyDrag() {
    final editor = _editor;
    final anchor = _dragAnchor;
    final at = _dragAt;
    if (editor == null || anchor == null || at == null || !_editing) return;
    if (editor.isDisposed) return;
    final end = positionOnScreen(editor, at);
    if (end == null) return;
    editor.updateSelectionWithReason(
      Selection(start: anchor, end: end),
      reason: SelectionUpdateReason.uiEvent,
    );
  }

  Widget _lightView(ColorScheme scheme) => NoteLightView(
    key: _lightKey,
    document: _document,
    builders: _lightBuildersFor(scheme, privateImages: widget.options.privateInput),
    scheme: scheme,
    headerKey: _lightHeaderKey,
    footerKey: _lightFooterKey,
    blockWrapper: _blockWrapper(),
    actions: LightActions(
      editable: widget.editable,
      onTap: _lightTap,
      onToggleTodo: _lightToggleTodo,
      onEditMathBlock: _lightEditMathBlock,
      onEditMathInline: _lightEditMathInline,
    ),
  );

  /// Draws the options' block mark, if any, beside top-level blocks.
  BlockComponentWrapper? _blockWrapper() {
    final mark = widget.options.blockMark;
    if (mark == null) return null;
    return (context, {required node, required child}) =>
        node.parent?.type == PageBlockKeys.type
        ? MarkedBlock(key: ObjectKey(node), node: node, mark: mark, child: child)
        : child;
  }

  Widget _editorView(ColorScheme scheme) {
    _ensureEditor();
    return Stack(
      fit: StackFit.expand,
      children: [
        _editorWidget(scheme),
        if (widget.editable)
          Positioned.fill(
            child: TableHeaders(
              key: _headersKey,
              editor: _editor!,
              rootKey: _rootKey,
            ),
          ),
      ],
    );
  }

  Widget _editorWidget(ColorScheme scheme) {
    final editor = _editor!;
    return AppFlowyEditor(
        editorState: editor,
        editorScrollController: _scroll,
        editable: widget.editable,
        shrinkWrap: true,
        // Caret-follow is done by _revealCaret; see there for why.
        disableAutoScroll: true,
        blockComponentBuilders: _builders,
        blockWrapper: _blockWrapper(),
        characterShortcutEvents: _shortcuts,
        commandShortcutEvents: _formulas.commandShortcuts(
          switch (widget.options.copyHandler) {
            final handler? => _withCopyHandler(noteCommandShortcuts, handler),
            null => noteCommandShortcuts,
          },
        ),
        // An encrypted box keeps the keyboard from
        // learning, suggesting or correcting what it types (invariant 3,
        // decision 0247).
        textInputConfigurationBuilder: !widget.options.privateInput
            ? null
            : (base) => base.copyWith(
                enableIMEPersonalizedLearning: false,
                enableSuggestions: false,
                autocorrect: false,
              ),
        focusNode: _focus,
        autoFocus: widget.editable && widget.box.autofocus && !_caretGiven,
        header: _StartScrolled(
          // One per editor: the next one starts where this one was.
          key: ObjectKey(editor),
          offset: _scrollTo,
          child: SizedBox(key: _headerKey, height: _verticalPadding),
        ),
        footer: SizedBox(key: _footerKey, height: _verticalPadding),
        editorStyle: EditorStyle.desktop(
          // Applied around every block, so only horizontal; the header and
          // footer give the vertical padding.
          padding: const EdgeInsets.symmetric(horizontal: DesignMetrics.space2),
          textSpanDecorator: findSpanDecorator(
            formulaSpanDecorator(
              editor,
              mathTextSpanDecorator(
                editor,
                fallback: linkTextSpanDecorator(editor, onMenu: _linkClicked),
              ),
            ),
          ),
          cursorColor: scheme.primary,
          selectionColor: scheme.primary.withValues(alpha: 0.25),
          textStyleConfiguration: noteTextStyles(scheme),
        ),
    );
  }
}

/// Puts the scroll view it is in at [offset] before its first layout (the
/// view clamps it to its content), so no frame shows the top.
class _StartScrolled extends StatefulWidget {
  const _StartScrolled({super.key, required this.offset, required this.child});

  final double offset;
  final Widget child;

  @override
  State<_StartScrolled> createState() => _StartScrolledState();
}

class _StartScrolledState extends State<_StartScrolled> {
  @override
  void initState() {
    super.initState();
    if (widget.offset == 0) return;
    context.findAncestorStateOfType<ScrollableState>()?.position.correctPixels(widget.offset);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The node the canvas finds in a note when the keyboard opens the box. Asked
/// for the focus it opens the editor, which takes the focus; it never has it
/// itself, so the focus never comes back to it.
class _NoteDoor extends FocusNode {
  _NoteDoor(this._open) : super(debugLabel: 'note door');

  final VoidCallback _open;

  @override
  void requestFocus([FocusNode? node]) => _open();
}

/// A pan that only starts on a note without its editor; while the editor
/// is there, its own gestures handle the pointer and this one stays out of
/// the arena.
class _LightDragRecognizer extends PanGestureRecognizer {
  _LightDragRecognizer({required this.allowed, super.debugOwner});

  final bool Function() allowed;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      allowed() && super.isPointerAllowed(event);
}

const double _verticalPadding = 6;

/// Page pixels kept between the caret and the edge when scrolling to it.
const double _revealMargin = 4;

/// Localization delegates the note editor needs. Add these to the app's
/// `localizationsDelegates`.
const List<LocalizationsDelegate<Object>> noteLocalizationsDelegates = [
  AppFlowyEditorLocalizations.delegate,
];

/// appflowy's standard blocks (which include the table), with a placeholder
/// short enough to fit on one line of a new note, plus the equation block.
Map<String, BlockComponentBuilder> _blockBuilders(
  EditorState editor,
  ColorScheme scheme,
  TableFormulas formulas, {
  required bool privateImages,
  Listenable? imageStop,
}) => {
  ...themedStandardBlocks(
    scheme,
    paragraphPlaceholder: 'Type here',
    tableMenuBuilder: tableMenuBuilder(formulas, scheme),
    privateImages: privateImages,
    imageStop: imageStop,
  ),
  ...mathBlockBuilders(editor),
};

/// [base] with copy and cut sending the selection's plain text to [handler]
/// instead of the clipboard (`NoteEditorOptions.copyHandler`).
List<CommandShortcutEvent> _withCopyHandler(
  List<CommandShortcutEvent> base,
  FutureOr<bool> Function(String text) handler,
) => [
  for (final e in base)
    if (e.key == copyCommand.key)
      e.copyWith(handler: (s) => _copyTo(s, handler, cut: false))
    else if (e.key == cutCommand.key)
      e.copyWith(handler: (s) => _copyTo(s, handler, cut: true))
    else
      e,
];

KeyEventResult _copyTo(
  EditorState editor,
  FutureOr<bool> Function(String text) handler, {
  required bool cut,
}) {
  final selection = editor.selection?.normalized;
  if (selection == null || selection.isCollapsed) return KeyEventResult.ignored;
  // A Cut takes only what its copy holds: text (R1). A selection with more in
  // it (an image, an equation, a table's structure, a link, a mention) is
  // refused whole: nothing is copied and nothing is deleted.
  if (cut && _holdsMoreThanText(editor, selection)) {
    if (editor is NoteEditorState) editor.options?.cutRefused?.call();
    return KeyEventResult.handled;
  }
  // A Cut on a document the host no longer shows is refused before it copies,
  // so a copy is never left without its delete.
  if (cut && editor is NoteEditorState && !(editor.options?.documentCurrent?.call() ?? true)) {
    editor.options?.cutStale?.call();
    return KeyEventResult.handled;
  }
  final text = editor.getTextInSelection(selection).join('\n');
  // An empty selected text is never a copy, so a Cut of it deletes nothing.
  if (text.isEmpty) return KeyEventResult.handled;
  // Text the system clipboard can't hold whole (a U+0000 ends a Windows
  // clipboard text, a lone surrogate becomes U+FFFD) is never copied, so a Cut of
  // it deletes nothing either.
  if (!AppFlowyClipboard.holdsWhole(text)) {
    if (editor is NoteEditorState) editor.options?.textRefused?.call();
    return KeyEventResult.handled;
  }
  final token = cut ? (editor is NoteEditorState ? editor.takeCutToken() : CutToken()) : null;
  // The wait below keeps only a weak reference to the editor and a fingerprint
  // of the text, never the editor or the text (invariant 3): a lock during the
  // wait must be able to release them. The text goes to the handler here, in
  // this synchronous frame, so the waiting frame never holds it.
  FutureOr<bool> copied;
  try {
    copied = handler(text);
  } on Object {
    copied = false;
  }
  unawaited(_copyThenCut(WeakReference(editor), selection, textFingerprint(text), copied, token));
  return KeyEventResult.handled;
}

/// Whether [selection] holds more than text a copy of its plain text keeps: a
/// node without text (image, block equation, divider, a table's structure), or
/// an inline equation, a mention or a link, whose content the text loses.
bool _holdsMoreThanText(EditorState editor, Selection selection) {
  final nodes = editor.getNodesInSelection(selection);
  if (nodes.isEmpty) return true;
  final range = selection.normalized;
  for (final node in nodes) {
    final delta = node.delta;
    if (delta == null) return true;
    final from = listEquals(node.path, range.start.path) ? range.start.offset : 0;
    final to = listEquals(node.path, range.end.path) ? range.end.offset : delta.length;
    var at = 0;
    for (final op in delta.whereType<TextInsert>()) {
      final end = at + op.length;
      if (end > from && at < to) {
        final attributes = op.attributes;
        if (attributes != null && notPlainText.any(attributes.containsKey)) return true;
      }
      at = end;
    }
  }
  return false;
}

// Cut deletes only once the handler reports that the text was copied: a
// refused or failed copy must not lose the text. And only on the document it
// started on: its token is not revoked (no transaction since, its generation
// not ended), the selection still holds the same plain text, and the host says
// its record is still what the editor shows (a sync may have replaced it).
Future<void> _copyThenCut(
  WeakReference<EditorState> weak,
  Selection selection,
  (int, int) fingerprint,
  FutureOr<bool> pending,
  CutToken? token,
) async {
  var copied = true;
  try {
    copied = await pending;
  } on Object {
    copied = false;
  }
  final editor = weak.target;
  // The Cut has its answer: it stops waiting, whichever it is.
  if (token != null && editor is NoteEditorState) editor.retireCut(token);
  if (token == null || !copied || editor == null || editor.isDisposed) return;
  if (token.revoked) return;
  if (_holdsMoreThanText(editor, selection)) return;
  // The text may have changed while the copy was going.
  if (textFingerprint(editor.getTextInSelection(selection).join('\n')) != fingerprint) return;
  if (editor is NoteEditorState && !(editor.options?.documentCurrent?.call() ?? true)) return;
  await editor.deleteSelection(selection);
}

bool _hasTable(Node root) =>
    root.children.any((n) => n.type == TableBlockKeys.type);

/// appflowy's typing shortcuts, with the math ones first and the slash menu
/// extended with the equation item.
List<CharacterShortcutEvent> _characterShortcuts(ColorScheme scheme, bool privateInput) => [
  inlineMathShortcut,
  blockMathShortcut,
  for (final e in standardCharacterShortcutEvents)
    if (e.key != slashCommand.key) e,
  noteSlashCommandWith(noteSelectionMenuStyle(scheme), images: !privateInput),
];
