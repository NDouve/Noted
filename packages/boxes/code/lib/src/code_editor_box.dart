// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:re_editor/re_editor.dart';

import 'code_highlighting.dart';
import 'json_equal.dart';
import 'live_record_guard.dart';
import 'tab_indent.dart';

/// The code font size, in the editor and in the read-only view.
const double codeFontSize = 13;

/// The line height, as a multiple of [codeFontSize].
const double codeLineHeight = 1.4;

const List<String> _codeFontFallback = ['Consolas', 'Menlo', 'Courier New'];

TextStyle _codeTextStyle(Color color) => TextStyle(
  fontFamily: 'monospace',
  fontFamilyFallback: _codeFontFallback,
  fontSize: codeFontSize,
  height: codeLineHeight,
  color: color,
);

/// A `re_editor` editor in the look both the editor and the read-only view
/// share: monospace, line numbers, no word wrap, the code starting at the
/// header's left inset.
CodeEditor buildCodeSurface(
  BuildContext context, {
  required CodeLineEditingController controller,
  required bool readOnly,
  FocusNode? focusNode,
  bool autofocus = false,
  CodeHighlightTheme? codeTheme,
  Map<Type, Action<Intent>>? shortcutOverrideActions,
}) {
  final scheme = Theme.of(context).colorScheme;
  return CodeEditor(
    controller: controller,
    focusNode: focusNode,
    autofocus: autofocus,
    readOnly: readOnly,
    showCursorWhenReadOnly: false,
    wordWrap: false,
    autocompleteSymbols: false,
    margin: EdgeInsets.only(left: NotedMetrics.of(context).space2),
    indicatorBuilder: (context, editingController, chunkController, notifier) => DefaultCodeLineNumber(
      controller: editingController,
      notifier: notifier,
      textStyle: _codeTextStyle(scheme.onSurfaceVariant),
      focusedTextStyle: _codeTextStyle(scheme.onSurface),
      minNumberCount: 1,
    ),
    style: CodeEditorStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: _codeFontFallback,
      fontSize: codeFontSize,
      fontHeight: codeLineHeight,
      textColor: scheme.onSurface,
      codeTheme: codeTheme,
    ),
    shortcutOverrideActions: shortcutOverrideActions,
  );
}

/// The code editor both the code block and the text file use: `re_editor`
/// with line numbers and no word wrap, committing to the page on every
/// change.
///
/// - Every change goes to the page through the canvas controller's `commit`
///   (no undo step), so the page always holds the editor's text.
/// - An editing session starts at the first change and ends when focus
///   leaves the editor, on Escape or when the host asks open editors to
///   commit; it records one canvas undo step ([undoFor] of the data it
///   started with) when the data changed.
/// - A [BoxContext.data] whose encoding differs from the last JSON this
///   editor wrote is an outside change: the editor loads its text, clears its
///   own history and starts over.
/// - Before every write the editor checks that the page's record is still the
///   one it wrote or loaded ([liveRecordMatches]): `applyExternal` replaces
///   the page before the widget is rebuilt. A record that differs is loaded as
///   an outside change and the write is dropped; one the module can't write
///   (sealed, switched off, disallowed, a newer data version) turns the editor
///   read-only.
/// - When the canvas turns read-only with a session open, the session's undo
///   step is recorded history-only (`recordContentStep`) after the same check,
///   and the session is dropped.
class CodeEditorBox<D> extends StatefulWidget {
  const CodeEditorBox({
    super.key,
    required this.box,
    required this.codec,
    required this.textOf,
    required this.withText,
    required this.undoFor,
    required this.maxBytes,
    required this.capNotice,
    this.language = 'plain',
    this.highlighting = const NoCodeHighlighting(),
    this.headerBuilder,
    this.readOnly = false,
    this.onSessionEnded,
    this.onData,
    this.onOutside,
    this.extraBytes,
    this.textReady,
  });

  final BoxContext<D> box;
  final BoxCodec<D> codec;

  /// The editor's text in [data].
  final String Function(D data) textOf;

  /// [data] with [text] in place of its text, everything else kept.
  final D Function(D data, String text) withText;

  /// The page undo step that restores [before].
  final BoxEdit Function(D before) undoFor;

  /// The most UTF-8 bytes the text may hold; an edit over it is refused with
  /// [capNotice].
  final int maxBytes;
  final String capNotice;

  /// The language id the [highlighting] seam is asked about.
  final String language;
  final CodeHighlighting highlighting;

  /// The header above the editor; it can reach the editor through its state.
  final Widget Function(BuildContext context, CodeEditorBoxState<D> editor)? headerBuilder;

  /// The editor can't be changed (for example the text is too large to edit).
  final bool readOnly;

  /// Called after an editing session that changed the data has ended and its
  /// undo step is recorded (the text file saves then).
  final VoidCallback? onSessionEnded;

  /// Called with the data the editor now holds whenever it changes it (a
  /// keystroke, a language change) or loads an outside change.
  final ValueChanged<D>? onData;

  /// Called, instead of [onData], with the data of a record the live-record
  /// guard found changed under the editor, after the editor loaded it (the host
  /// widget runs its own outside-change steps). Without it [onData] is called.
  final ValueChanged<D>? onOutside;

  /// Bytes a saved file holds beyond the UTF-8 of the editor's text, for a
  /// text with this many lines (a byte order mark, CRLF line breaks, a final
  /// line break). Counted against [maxBytes].
  final int Function(int lineCount)? extraBytes;

  /// Whether the editor's text, as [textOf] gives it for [data], is the text
  /// of the record's content (package-internal). Asked when the editor loads
  /// its text (at the start, and for each outside change), never per
  /// keystroke: while false the editor takes no input and shows read-only. A
  /// host whose text arrives after its record (the text file's file read) uses
  /// it so that text from another file is never typed into the adopted record.
  /// Null: always ready.
  final bool Function(D data)? textReady;

  @override
  State<CodeEditorBox<D>> createState() => CodeEditorBoxState<D>();
}

class CodeEditorBoxState<D> extends State<CodeEditorBox<D>> {
  late final CodeLineEditingController _ctl;
  final FocusNode _focus = FocusNode(debugLabel: 'CodeEditorBox');
  CanvasController? _canvas;

  // The box's data as this editor knows it, and the JSON it last wrote or
  // loaded. A box.data that encodes differently came from outside.
  late D _data;
  Object? _ownJson;

  // The page record's data object this editor last wrote (what the canvas
  // returned) or the guard decoded; null after a load, so the first write
  // after it decodes once. A record whose data is this object is unchanged.
  RawJson? _ownRaw;

  // Counts the outside loads and refusals: an operation that began before one
  // knows the editor no longer holds what it started with.
  int _epoch = 0;
  late String _lastText;
  late int _lastLines;
  late CodeLineEditingValue _lastValue;
  bool _applying = false;
  // Whether the text loaded is the record's own (see CodeEditorBox.textReady).
  late bool _ready;
  bool _blocked = false;
  String? _notice;

  // The open editing session: the data it started with.
  D? _sessionStart;
  Object? _sessionJson;
  bool _sessionOpen = false;

  /// The data the box holds now, text included.
  D get data => _data;

  /// Whether the page refused a write: the editor is read-only.
  bool get blocked => _blocked;

  /// The editor's text.
  String get text => _ctl.text;

  /// Whether the editor has the keyboard focus.
  bool get hasFocus => _focus.hasFocus;

  @override
  void initState() {
    super.initState();
    _data = widget.box.data;
    _ready = widget.textReady?.call(_data) ?? true;
    _ownJson = widget.codec.encode(_data);
    _ctl = CodeLineEditingController.fromText(widget.textOf(_data));
    _lastText = _ctl.text;
    _lastLines = _ctl.lineCount;
    _lastValue = _ctl.value;
    _ctl.addListener(_onController);
    _focus.addListener(_onFocus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (!identical(canvas, _canvas)) {
      _canvas?.removeListener(_onCanvas);
      _canvas = canvas;
      canvas?.addListener(_onCanvas);
    }
  }

  // The canvas turned read-only with a session open: it can't be ended through
  // editBox any more, so its undo step is recorded history-only. Only when the
  // page still holds this editor's record (the live-record guard, which loads
  // a changed one or turns the editor read-only): a session over a record that
  // changed under it gets no step.
  void _onCanvas() {
    final canvas = _canvas;
    if (canvas == null || !canvas.readOnly || !_sessionOpen) return;
    final start = _sessionStart as D;
    final startJson = _sessionJson;
    if (!_liveMatches()) return;
    _dropSession();
    if (jsonDeepEquals(startJson, _ownJson)) return;
    canvas.recordContentStep(widget.box.boxId, widget.undoFor(start));
  }

  @override
  void didUpdateWidget(CodeEditorBox<D> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final incoming = widget.box.data;
    if (jsonDeepEquals(widget.codec.encode(incoming), _ownJson)) {
      // The same record whose text has become available since the editor took
      // it (the text file's read finished): it loads that text, which it
      // could not before, and takes input.
      if (!_ready && (widget.textReady?.call(incoming) ?? true)) {
        _loadOutside(incoming, null);
      }
      return;
    }
    _loadOutside(incoming, null);
  }

  @override
  void dispose() {
    // An open session is not ended here: its undo step would be an editBox on
    // the page while the tree is locked for unmounting (it notifies the canvas,
    // which can't rebuild then), and a deferred one could reach a page that has
    // closed. Every change is already in the page; a page switch, close or exit
    // ran commitOpenEditors first, and a deleted box has no step to record.
    _canvas?.removeEditorCommit(_endSession);
    _canvas?.removeListener(_onCanvas);
    _ctl.removeListener(_onController);
    _focus.removeListener(_onFocus);
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  // An outside change (undo, redo, reload, merge, conflict choice): its text
  // replaces the editor's, whose own history must not bring back older text,
  // and the session starts over from it with no undo step. [raw] is the
  // record's data when the live-record guard found it (the host widget is then
  // told through onOutside); null when the host rebuilt the editor with it.
  void _loadOutside(D incoming, RawJson? raw) {
    _epoch++;
    _dropSession();
    _data = incoming;
    _ownJson = widget.codec.encode(incoming);
    _ownRaw = raw;
    (raw == null ? widget.onData : widget.onOutside ?? widget.onData)?.call(incoming);
    // After the host heard of the change: [CodeEditorBox.textReady] reads what
    // the host now knows (the text file's status for the new ref).
    _ready = widget.textReady?.call(incoming) ?? true;
    _applying = true;
    _ctl.text = widget.textOf(incoming);
    _ctl.clearHistory();
    _applying = false;
    _lastText = _ctl.text;
    _lastLines = _ctl.lineCount;
    _lastValue = _ctl.value;
    _notice = null;
    if (mounted) setState(() {});
  }

  void _onFocus() {
    if (!_focus.hasFocus) _endSession();
  }

  void _onController() {
    if (_applying) return;
    final text = _ctl.text;
    if (text == _lastText) {
      _lastValue = _ctl.value;
      return;
    }
    if (!_ready) {
      // The text is not this record's: back to the last accepted value.
      _applying = true;
      _ctl.value = _lastValue;
      _applying = false;
      return;
    }
    if (_refusedByCap(text)) {
      // Refused: back to the last accepted value.
      _applying = true;
      _ctl.value = _lastValue;
      _applying = false;
      setState(() => _notice = widget.capNotice);
      return;
    }
    _lastText = text;
    _lastLines = _ctl.lineCount;
    _lastValue = _ctl.value;
    _writeText(text);
  }

  // Over the cap and longer than the last accepted text: a block that is over
  // (foreign data, a larger cap before) can still be trimmed, never grown.
  bool _refusedByCap(String text) {
    final extra = widget.extraBytes?.call(_ctl.lineCount) ?? 0;
    if (text.length * 3 + extra <= widget.maxBytes) return false;
    final bytes = utf8.encode(text).length + extra;
    if (bytes <= widget.maxBytes) return false;
    final lastExtra = widget.extraBytes?.call(_lastLines) ?? 0;
    return bytes > utf8.encode(_lastText).length + lastExtra;
  }

  void _writeText(String text) {
    final before = _data;
    final beforeJson = _ownJson;
    final next = widget.withText(before, text);
    if (!_write(next)) return;
    if (!_sessionOpen) {
      _sessionOpen = true;
      _sessionStart = before;
      _sessionJson = beforeJson;
      _canvas?.addEditorCommit(_endSession);
    }
    if (_notice != null) setState(() => _notice = null);
  }

  // Whether the page's record is still the one this editor wrote or loaded; run
  // before every write. When it isn't, the change is dropped: a record that
  // differs is loaded (an outside change, the host widget told through
  // onOutside), one the module can't write turns the editor read-only.
  bool _liveMatches() {
    final canvas = _canvas;
    if (canvas == null) return true;
    switch (liveRecordMatches<D>(canvas, widget.box.boxId, widget.codec, ownRaw: _ownRaw, ownJson: _ownJson)) {
      case LiveMatch<D>(:final raw):
        _ownRaw = raw;
        return true;
      case LiveOutside<D>(:final data, :final raw):
        _loadOutside(data, raw);
        return false;
      case LiveBlocked<D>():
        _refused();
        return false;
    }
  }

  /// Whether the page still holds [d], this editor's data as it knew it when
  /// [d] was made: the live-record guard passes (a record that changed under
  /// the editor is loaded here) and [d] is what the editor holds now.
  bool isCurrent(D d) {
    if (!_liveMatches()) return false;
    return identical(d, _data) || jsonDeepEquals(widget.codec.encode(d), _ownJson);
  }

  // Puts [next] in the page without an undo step. False: refused, or the page
  // changed under the editor (the change is dropped).
  bool _write(D next) {
    final canvas = _canvas;
    if (canvas != null) {
      if (!_liveMatches()) return false;
      final record = canvas.commit(widget.box.boxId, next);
      if (record == null) {
        _refused();
        return false;
      }
      _ownRaw = record.data;
    } else {
      widget.box.commit(next);
    }
    _data = next;
    _ownJson = widget.codec.encode(next);
    widget.onData?.call(next);
    return true;
  }

  void _refused() {
    _epoch++;
    _dropSession();
    if (mounted) setState(() => _blocked = true);
  }

  // Forgets the session with no undo step (an outside change replaced it).
  void _dropSession() {
    if (!_sessionOpen) return;
    _sessionOpen = false;
    _sessionStart = null;
    _sessionJson = null;
    _canvas?.removeEditorCommit(_endSession);
  }

  /// Ends the editing session: one undo step when the data changed since it
  /// began. Safe to call with no session open.
  void endSession() => _endSession();

  void _endSession() {
    if (!_sessionOpen) return;
    final start = _sessionStart as D;
    final startJson = _sessionJson;
    _dropSession();
    if (jsonDeepEquals(startJson, _ownJson)) return;
    final canvas = _canvas;
    if (canvas == null) return;
    // A record that changed under the session: no write, no undo step.
    if (!_liveMatches()) return;
    final record = canvas.editBox(widget.box.boxId, _data, undo: widget.undoFor(start));
    if (record == null) {
      _refused();
      return;
    }
    _ownRaw = record.data;
    widget.onSessionEnded?.call();
  }

  /// Puts [next] in the page as this editor's own change, with no undo step
  /// and no session (the text file's save does, after it wrote the file). The
  /// editor keeps its text and history. False: the page refused it.
  bool commitOwn(D next) => _write(next);

  /// Replaces the editor's text with [text] without a write to the page (the
  /// text file's save, after the file read back in a form that differs from the
  /// editor's text only by its last empty line). The selection stays where it
  /// was, clamped into the new text; the editor's own history is dropped.
  void replaceTextQuietly(String text) {
    if (_ctl.text == text) return;
    final old = _ctl.selection;
    _applying = true;
    _ctl.text = text;
    _ctl.clearHistory();
    int line(int i) => i.clamp(0, _ctl.lineCount - 1);
    int offset(int i, int o) => o.clamp(0, _ctl.codeLines[line(i)].length);
    _ctl.selection = CodeLineSelection(
      baseIndex: line(old.baseIndex),
      baseOffset: offset(old.baseIndex, old.baseOffset),
      extentIndex: line(old.extentIndex),
      extentOffset: offset(old.extentIndex, old.extentOffset),
    );
    _applying = false;
    _lastText = _ctl.text;
    _lastLines = _ctl.lineCount;
    _lastValue = _ctl.value;
  }

  /// Changes the data other than by typing (the code block's language) as its
  /// own undo step, after ending the open session: [change] is applied to the
  /// data the editor holds then, text included. Nothing happens when the
  /// session's end, or this change, found the page's record changed under the
  /// editor (it is loaded instead) or refused.
  void editData(D Function(D current) change) {
    final epoch = _epoch;
    _endSession();
    if (_blocked || _epoch != epoch) return;
    final canvas = _canvas;
    final before = _data;
    final next = change(before);
    if (canvas != null) {
      if (!_liveMatches()) return;
      final record = canvas.editBox(widget.box.boxId, next, undo: widget.undoFor(before));
      if (record == null) {
        _refused();
        return;
      }
      _ownRaw = record.data;
    } else {
      widget.box.commit(next);
    }
    _data = next;
    _ownJson = widget.codec.encode(next);
    widget.onData?.call(next);
    if (mounted) setState(() {});
  }

  /// Copies the whole text to the clipboard.
  Future<void> copyText() => Clipboard.setData(ClipboardData(text: _ctl.text));

  bool get _readOnly => widget.readOnly || _blocked || !_ready;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final notice = _notice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?widget.headerBuilder?.call(context, this),
        Expanded(
          child: buildCodeSurface(
            context,
            controller: _ctl,
            focusNode: _focus,
            autofocus: widget.box.autofocus,
            readOnly: _readOnly,
            codeTheme: widget.highlighting.themeFor(widget.language),
            shortcutOverrideActions: {
              CodeShortcutIndentIntent: _EditorAction<CodeShortcutIndentIntent>(
                enabledWhen: () => !_readOnly && !_ctl.isComposing,
                onInvoke: () => indentSelection(_ctl),
              ),
              CodeShortcutOutdentIntent: _EditorAction<CodeShortcutOutdentIntent>(
                enabledWhen: () => !_readOnly && !_ctl.isComposing,
                onInvoke: () => outdentSelection(_ctl),
              ),
              // Escape always leaves the editor (the canvas takes it), even
              // with a selection, so Tab never traps focus.
              CodeShortcutEscIntent: _EditorAction<CodeShortcutEscIntent>(enabledWhen: () => false, onInvoke: () {}),
              // Ctrl+S is the canvas's (the text file's Save command): the
              // editor binds the key but does nothing with it.
              CodeShortcutSaveIntent: _EditorAction<CodeShortcutSaveIntent>(enabledWhen: () => false, onInvoke: () {}),
            },
          ),
        ),
        if (notice != null)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: m.space2, vertical: m.space1),
            child: Text(notice, style: NotedTypography.of(context).small.copyWith(color: scheme.error)),
          ),
      ],
    );
  }
}

class _EditorAction<T extends Intent> extends Action<T> {
  _EditorAction({required this.enabledWhen, required this.onInvoke});

  final bool Function() enabledWhen;
  final VoidCallback onInvoke;

  @override
  bool isEnabled(T intent) => enabledWhen();

  @override
  Object? invoke(T intent) {
    onInvoke();
    return null;
  }
}

/// The code in a read-only `re_editor` surface with line numbers: the code
/// block's view and the text file's.
class ReadOnlyCodeText extends StatefulWidget {
  const ReadOnlyCodeText({super.key, required this.text});

  final String text;

  @override
  State<ReadOnlyCodeText> createState() => _ReadOnlyCodeTextState();
}

class _ReadOnlyCodeTextState extends State<ReadOnlyCodeText> {
  late final CodeLineEditingController _ctl = CodeLineEditingController.fromText(widget.text);

  @override
  void didUpdateWidget(ReadOnlyCodeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != _ctl.text) {
      _ctl.text = widget.text;
      _ctl.clearHistory();
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => buildCodeSurface(context, controller: _ctl, readOnly: true);
}
