import 'dart:async';
import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/engine_edit.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/text_diff.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/text_input_service.dart';
import 'package:appflowy_editor/src/editor/util/platform_extension.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        debugDefaultTargetPlatformOverride,
        visibleForTesting;
import 'package:flutter/services.dart';

// string from flutter callback
const String _deleteBackwardSelectorName = 'deleteBackward:';

class NonDeltaTextInputService extends TextInputService with TextInputClient {
  NonDeltaTextInputService({
    required super.onInsert,
    required super.onDelete,
    required super.onReplace,
    required super.onNonTextUpdate,
    required super.onPerformAction,
    super.contentInsertionConfiguration,
    super.onFloatingCursor,
  });

  @override
  TextRange? composingTextRange;

  @override
  bool get attached => _textInputConnection?.attached ?? false;

  @override
  AutofillScope? get currentAutofillScope => throw UnimplementedError();

  @override
  TextEditingValue? get currentTextEditingValue => _currentTextEditingValue;

  TextEditingValue? _currentTextEditingValue;

  set currentTextEditingValue(TextEditingValue? newValue) {
    _currentTextEditingValue = newValue;
  }

  TextInputConnection? _textInputConnection;

  // Noted patch: what the connection is given in place of this service.
  _ReleasableTextInputClient? _connectionClient;

  // Noted patch: which value the engine edited. An edit the app makes to the
  // line (a list shortcut, Enter, a paste) is sent to the engine, but keys it
  // had already taken still arrive as edits of the line as it was before. The
  // editor's lines have a space before them for the engine; it is another kind
  // of space ([_marks]) for each line the engine may hold, and comes back in
  // what the engine makes of that line ([_engineUpdate] takes it out). So it is
  // known which one that was, and an edit of an older one is done to the line
  // as it is now ([rebaseEngineEdit]).

  /// What the engine sent last, or was given first. Null while closed.
  _EngineLine? _received;

  /// The selection in it is the engine's own, not one the editor sent.
  bool _selectedByEngine = false;

  /// What it was given after that and has not answered, oldest first.
  final List<_EngineLine> _sent = [];

  /// What the engine holds once it has read everything sent to it. Null if that
  /// is not known, or the space before the line is gone.
  TextEditingValue? _expected;

  /// Edits not applied yet (mobile only: they are put together for a moment).
  final List<_EngineUpdate> _updates = [];
  Timer? _updatesTimer;

  /// How many are being applied: a caret that moves now is moved by them. Never
  /// a reason to keep the next ones waiting.
  int _applying = 0;

  static const int _maxSent = 16;

  /// The ordinary space first; a tab is next, as a phone's keyboard passes over
  /// both when it looks if a sentence starts. Those that somebody types are last.
  static final List<String> _marks = [
    ' ',
    '\t',
    for (final code in [
      0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2008, 0x2009, 0x200A, //
      0x2007, 0x205F, 0x2000, 0x2001, 0x1680, 0x202F, 0xA0, 0x3000,
    ])
      String.fromCharCode(code),
  ];

  /// Whether anything of a line is still kept (tests).
  @visibleForTesting
  bool get debugHoldsText =>
      _currentTextEditingValue != null ||
      _received != null ||
      _expected != null ||
      _sent.isNotEmpty ||
      _updates.isNotEmpty ||
      (_updatesTimer?.isActive ?? false);

  /// Stands in for the platform the test runs on.
  @visibleForTesting
  static TargetPlatform? get debugPlatform => PlatformExtension.debugPlatform;
  @visibleForTesting
  static set debugPlatform(TargetPlatform? platform) =>
      PlatformExtension.debugPlatform = platform;

  bool get _isWindows => PlatformExtension.isWindows;

  // Flutter's platform override (tests) counts too.
  bool get _isMobile =>
      PlatformExtension.isMobile ||
      debugDefaultTargetPlatformOverride == TargetPlatform.android ||
      debugDefaultTargetPlatformOverride == TargetPlatform.iOS;

  // when using gesture to move cursor on mobile, the floating cursor will be visible
  bool _isFloatingCursorVisible = false;

  @override
  Future<bool> apply(List<TextEditingDelta> deltas) async {
    final formattedDeltas = deltas.map((e) => e.format()).toList();
    bool willApply = true;
    for (final delta in formattedDeltas) {
      _updateComposing(delta);
      if (delta is TextEditingDeltaInsertion) {
        if (!(await onInsert(delta))) willApply = false;
      } else if (delta is TextEditingDeltaDeletion) {
        if (!(await onDelete(delta))) willApply = false;
      } else if (delta is TextEditingDeltaReplacement) {
        if (!(await onReplace(delta))) willApply = false;
      } else if (delta is TextEditingDeltaNonTextUpdate) {
        if (!(await onNonTextUpdate(delta))) willApply = false;
      }
    }

    return willApply;
  }

  @override
  void attach(
    TextEditingValue textEditingValue,
    TextInputConfiguration configuration,
  ) {
    final formattedValue = textEditingValue.format();

    // On Windows, the IME (e.g. Korean / other CJK) owns the editing state
    // while a composing region is active. Pushing `setEditingState` back to the
    // engine mid-composition cancels/forks the composition and corrupts the
    // text (jamo get scrambled / duplicated). The text input connection is
    // already attached at this point, so we simply skip re-attaching while a
    // composition is in progress and let the IME drive the state.
    if (_isComposingOnWindows) {
      // Noted patch: the line it is now, sent when the composition ends.
      if (attached &&
          formattedValue.isValid() &&
          currentTextEditingValue?.text != formattedValue.text) {
        currentTextEditingValue = formattedValue;
      }

      return;
    }

    if (!formattedValue.isValid()) {
      return;
    }
    if (_expected == formattedValue) {
      currentTextEditingValue = formattedValue;

      return;
    }

    if (_textInputConnection == null ||
        _textInputConnection!.attached == false) {
      // Noted patch: Flutter keeps the last connection, and so its client,
      // after it closes. The client it gets is a forwarder that [close]
      // empties, so the closed service (its editor state, text and undo
      // history) is not kept.
      _connectionClient = _ReleasableTextInputClient(this);
      _textInputConnection = TextInput.attach(
        _connectionClient!,
        configuration,
      );
      _received = null;
      _sent.clear();
    }

    currentTextEditingValue = formattedValue;
    _send(formattedValue);
    _textInputConnection!.show();

    AppFlowyEditorLog.input.debug(
      'attach text editing value: $textEditingValue',
    );
  }

  @override
  void updateEditingValue(TextEditingValue value) {
    // Compensate for a Flutter Windows behavior change: during IME composition
    // (e.g. Korean / other CJK), the engine reports the caret collapsed at the
    // START (left edge) of the composing region. The downstream insert/replace
    // logic assumes the caret sits at the END of the composing text, so without
    // this normalization each new jamo is inserted to the LEFT of the syllable
    // and the text ends up reversed/scrambled (e.g. "ㅕㄴㅇ와" instead of the
    // platform's "와ㅕㄴㅇ").
    value = _normalizeComposingSelection(value);

    if (PlatformExtension.isIOS && _isFloatingCursorVisible) {
      // on iOS, when using gesture to move cursor, this function will be called
      // which may cause the unneeded delta being applied
      // so we ignore the updateEditingValue event when the floating cursor is visible
      AppFlowyEditorLog.editor.debug(
        'ignore updateEditingValue event when the floating cursor is visible',
      );

      return;
    }

    final update = _engineUpdate(value);
    final base = update.base;
    value = update.value;
    final composing = _updates.lastOrNull?.value.composing ?? composingTextRange;
    if (base == value &&
        (_isRange(value.composing) || !_isRange(composing))) {
      return;
    }

    if (!_isMobile) {
      unawaited(_applyUpdate(update));

      return;
    }

    // On mobile, the IME will send a lot of updateEditingValue events, so we
    // need to debounce it to combine them together.
    // Noted patch: a finished keystroke is not combined with the next one, as
    // it may be a shortcut (Enter, the space of "- "). Nor is Enter combined
    // with the end of a composition before it.
    final last = _updates.lastOrNull;
    final enter = update.enterAfterText;
    if (last != null &&
        last.value == base &&
        !last.standsAlone &&
        !update.isEnter) {
      last.value = enter?.base ?? value;
    } else {
      _updates.add(
        enter == null
            ? update
            : _EngineUpdate(
                base,
                enter.base!,
                selectedByEngine: update.selectedByEngine,
              ),
      );
    }
    if (enter != null) {
      _updates.add(enter);
    }
    _updatesTimer?.cancel();
    // Back at what the editor has, so what waits was undone.
    final line = currentTextEditingValue;
    if (_applying == 0 &&
        line != null &&
        _sent.isEmpty &&
        _received?.value == line &&
        _updates.fold(line, (v, u) => _rebased(u, v)) == line) {
      _updates.clear();

      return;
    }
    _updatesTimer = Timer(const Duration(milliseconds: 10), () async {
      _applying++;
      try {
        while (_updates.isNotEmpty) {
          await _applyUpdate(_updates.removeAt(0));
        }
      } finally {
        _applying--;
      }
    });
  }

  /// The line the engine made [value] of, and [value] as the editor has its
  /// lines: with an ordinary space before it. The lines before that one are done
  /// with, and [value] is what was received last.
  ///
  /// The mark is only looked for where the engine can have it, so the same
  /// character in the text stays: it is the first one, or, if the engine's caret
  /// was before it, after what was typed there.
  _EngineUpdate _engineUpdate(TextEditingValue value) {
    final text = value.text;
    final received = _received;
    final lines = [received, ..._sent].nonNulls.toList();

    // A Backspace at the start of the line took the mark. The line may have been
    // sent more than once, and which of them this was is not known.
    if (value.selection.extentOffset == 0) {
      final base = lines.lastWhereOrNull(
        (line) =>
            line.mark != null &&
            line.value.selection.extentOffset == 1 &&
            line.value.text.substring(1) == text,
      );
      if (base != null) {
        _received = (value: _marked(value), raw: value, mark: null, at: 0);

        return _EngineUpdate(base.value, value);
      }
    }

    final line = _lineOf(value, lines);
    if (line == null) {
      _received = (value: value, raw: value, mark: null, at: 0);

      return _EngineUpdate(null, value);
    }
    final sent = _sent.indexOf(line);
    if (sent >= 0) {
      _sent.removeRange(0, sent + 1);
    }

    final mark = line.mark;
    final edit = engineEditBetween(line.raw, value);
    int? at;
    if (mark != null) {
      if (edit.end <= line.at) {
        at = line.at + edit.inserted.length - (edit.end - edit.start);
      } else if (edit.start > line.at) {
        at = line.at;
      }
      if (_overMark(line, value)) {
        at = null;
      } else if (at == null || at >= text.length || text[at] != mark) {
        at = text.startsWith(mark) ? 0 : null;
      }
    }
    final TextEditingValue now;
    if (at == 0) {
      now = value.copyWith(text: text.replaceRange(0, 1, _whitespace));
    } else if (at != null) {
      now = _marked(value, without: at);
    } else {
      // The mark went with what was replaced. The same character in what
      // replaced it was typed or pasted.
      now = _marked(value);
    }
    // What is before the mark is the start of the line.
    final inLine = now.copyWith(
      selection: now.selection.copyWith(
        baseOffset: max(1, now.selection.baseOffset),
        extentOffset: max(1, now.selection.extentOffset),
      ),
    );
    _received = (
      value: inLine,
      raw: value,
      mark: at == null ? null : mark,
      at: at ?? 0,
    );
    final selected = _selectedByEngine;
    _selectedByEngine =
        text == line.raw.text && value.selection != line.raw.selection;

    return _EngineUpdate(
      line.value,
      _isRange(now.selection) ? inLine : now,
      selectedByEngine: selected && line.raw == received?.raw,
    );
  }

  /// Which of [lines] (the one received last, and those sent since) the engine
  /// made [value] of: the one with the mark it starts with. If the mark may be
  /// elsewhere, the one it takes the least to make [value] of.
  _EngineLine? _lineOf(TextEditingValue value, List<_EngineLine> lines) {
    final received = _received;
    if (received == null) {
      return null;
    }
    final text = value.text;
    final marked = lines.firstWhereOrNull(
      (line) =>
          line.mark != null && line.at == 0 && text.startsWith(line.mark!),
    );
    final certain = marked != null &&
        received.mark != null &&
        received.at == 0 &&
        received.raw.selection.extentOffset > 0 &&
        !lines.any(
          (l) => l.mark != _whitespace && text.indexOf(l.mark ?? '', 1) > 0,
        );
    if (certain || lines.length == 1) {
      return marked ?? received;
    }
    if (marked == null && _overMark(received, value)) {
      return received;
    }

    int cost(_EngineLine line) {
      // Only the caret moved, maybe out of a selection.
      if (line.raw.text == value.text) {
        return 0;
      }
      final edit = engineEditBetween(line.raw, value);
      final selection = line.raw.selection;
      final typedOver = !selection.isCollapsed &&
          edit.start == selection.start &&
          edit.end == selection.end;

      return edit.inserted.length + (typedOver ? 0 : edit.end - edit.start);
    }

    var best = marked ?? received;
    var least = cost(best);
    for (final line in lines) {
      final c = cost(line);
      if (c < least) {
        (best, least) = (line, c);
      }
    }

    return best;
  }

  /// Whether [value] is [line] with something else for its selected text, the
  /// mark in it (the keyboard's Select all).
  static bool _overMark(_EngineLine line, TextEditingValue value) {
    final selection = line.raw.selection;
    if (!_isRange(selection) ||
        selection.start > line.at ||
        line.at >= selection.end) {
      return false;
    }
    final edit = engineEditBetween(line.raw, value);
    final selected = selection.textInside(line.raw.text);

    // More than was selected is a paste, also if it begins with the same.
    return edit.start == selection.start &&
        edit.end == selection.end &&
        (edit.inserted.length > selected.length ||
            !edit.inserted.startsWith(selected));
  }

  /// [value] with an ordinary space before it, and without the character
  /// [without].
  static TextEditingValue _marked(TextEditingValue value, {int? without}) {
    int move(int offset) => offset < 0
        ? offset
        : without != null && offset > without
            ? offset
            : offset + 1;
    final text = value.text;
    final selection = value.selection;
    final composing = value.composing;

    return TextEditingValue(
      text: _whitespace +
          (without == null ? text : text.replaceRange(without, without + 1, '')),
      selection: TextSelection(
        baseOffset: move(selection.baseOffset),
        extentOffset: move(selection.extentOffset),
      ),
      composing: composing.isValid
          ? TextRange(start: move(composing.start), end: move(composing.end))
          : composing,
    );
  }

  /// What [update] makes of the line as it is now.
  TextEditingValue _rebased(_EngineUpdate update, TextEditingValue? line) {
    final base = update.base;
    if (line == null || base == null || line == base) {
      return update.value;
    }
    if (_selectionOf(update, line) != line.selection) {
      return update.value;
    }

    return rebaseEngineEdit(
      base: base,
      value: update.value,
      onto: line,
      compositionLasts: !_isMobile,
    );
  }

  @override
  ({String line, int start, int end, String inserted})? takePendingEdit() {
    if (_applying > 0) {
      return null;
    }
    final line = currentTextEditingValue;
    _updatesTimer?.cancel();
    if (line == null || _updates.isEmpty) {
      return null;
    }
    final value = _updates.fold(line, (v, update) => _rebased(update, v));
    _updates.clear();
    if (value.text == line.text) {
      return null;
    }
    final edit = engineEditBetween(line, value);

    // Without the leading space.
    return (
      line: line.text.substring(1),
      start: max(0, edit.start - 1),
      end: max(0, edit.end - 1),
      inserted: edit.inserted,
    );
  }

  @override
  List<TextEditingDelta> takeWaitingInput() {
    var line = currentTextEditingValue;
    final updates = List.of(_updates);
    _updatesTimer?.cancel();
    _updates.clear();
    final deltas = <TextEditingDelta>[];
    for (final update in updates) {
      final value = _rebased(update, line);
      if (value != line) {
        deltas.addAll(
          _overSelection(line, _selectionOf(update, line), value) ??
              getTextEditingDeltas(line ?? update.base, value),
        );
      }
      line = value;
    }
    currentTextEditingValue = line;
    final formatted = [for (final delta in deltas) delta.format()];
    formatted.forEach(_updateComposing);

    return formatted;
  }

  @override
  void dropWaitingInput() {
    _updatesTimer?.cancel();
    if (_updates.isEmpty) {
      return;
    }
    _updates.clear();
    // The engine's line has the text in it: it gets the editor's again.
    _received = null;
    _expected = null;
    _sent.clear();
    _selectedByEngine = false;
    final line = currentTextEditingValue;
    if (attached && line != null) {
      _send(line);
    }
  }

  Future<void> _applyUpdate(_EngineUpdate update) async {
    final line = currentTextEditingValue;
    final base = update.base;
    final value = _rebased(update, line);
    if (attached) {
      final received = _received;
      _expected = received?.mark == null ||
              received!.at != 0 ||
              // The mark is selected, or the caret is before it.
              received.raw.selection.start == 0
          ? null
          : _sent.isEmpty
              ? received?.value
              : _sent.last.value;
      currentTextEditingValue = value;
    }
    if (value != line) {
      final willApply = await apply(
        _overSelection(line, _selectionOf(update, line), value) ?? getTextEditingDeltas(line ?? base, value),
      );
      // Nor does a Backspace at the start of the page do anything: the space
      // it took has to come back.
      final nothingDone = !willApply ||
          value.selection.extentOffset == 0 && currentTextEditingValue == value;
      if (nothingDone && line != null && attached) {
        currentTextEditingValue = line;
      }
    }
    // The line is not what the engine will hold: tell it.
    final now = currentTextEditingValue;
    if (now != null && now != _expected && attached && !_isComposingOnWindows) {
      _send(now);
    }
  }

  /// The selection [update] was made in: that of [line], unless the engine made
  /// its own.
  static TextSelection _selectionOf(
    _EngineUpdate update,
    TextEditingValue? line,
  ) {
    final base = update.base;

    return base != null &&
            update.selectedByEngine &&
            !base.selection.isCollapsed &&
            line?.text == base.text
        ? base.selection
        : line?.selection ?? const TextSelection.collapsed(offset: -1);
  }

  /// Text typed over [selection] of [line], as a replacement of all of it: the
  /// difference of the texts alone leaves out what the two have in common, and
  /// may only be a deletion.
  static List<TextEditingDelta>? _overSelection(
    TextEditingValue? line,
    TextSelection selection,
    TextEditingValue value,
  ) {
    if (line == null || selection.isCollapsed || line.text == value.text) {
      return null;
    }
    final edit = engineEditBetween(line.copyWith(selection: selection), value);
    if (edit.inserted.isEmpty ||
        edit.start != selection.start ||
        edit.end != selection.end) {
      return null;
    }

    return [
      TextEditingDeltaReplacement(
        oldText: line.text,
        replacementText: edit.inserted,
        replacedRange: TextRange(start: edit.start, end: edit.end),
        selection: value.selection,
        composing: value.composing,
      ),
    ];
  }

  bool get _isComposingOnWindows =>
      _isWindows && _isRange(composingTextRange);

  static bool _isRange(TextRange? range) =>
      range != null && range.isValid && !range.isCollapsed;

  void _send(TextEditingValue value) {
    final used = {_received?.mark, for (final s in _sent) s.mark};
    final mark = _marks.firstWhere((m) => !used.contains(m));
    final raw = value.copyWith(text: value.text.replaceRange(0, 1, mark));
    _textInputConnection!.setEditingState(raw);
    _expected = value;
    final line = (value: value, raw: raw, mark: mark, at: 0);
    if (_received == null) {
      _received = line;

      return;
    }
    _sent.add(line);
    if (_sent.length > _maxSent) {
      _sent.removeAt(0);
    }
  }

  @override
  void close() {
    keepEditorFocusNotifier.reset();
    currentTextEditingValue = null;
    _received = null;
    _expected = null;
    _sent.clear();
    _updatesTimer?.cancel();
    _updatesTimer = null;
    _updates.clear();
    _selectedByEngine = false;
    composingTextRange = null;
    _textInputConnection?.close();
    _textInputConnection = null;
    _connectionClient?.release();
    _connectionClient = null;
  }

  @override
  void updateCaretPosition(Size size, Matrix4 transform, Rect rect) {
    // Noted patch: a plain Size. In a debug build the editor's own size is a
    // `_DebugSize`, which points to its render box, and the connection (kept
    // by Flutter after it closes) keeps the size.
    _textInputConnection
      ?..setEditableSizeAndTransform(Size(size.width, size.height), transform)
      ..setCaretRect(rect)
      ..setComposingRect(rect.translate(0, rect.height));
  }

  @override
  void clearComposingTextRange() {
    composingTextRange = TextRange.empty;
  }

  @override
  void connectionClosed() {}

  @override
  void insertTextPlaceholder(Size size) {}

  @override
  Future<void> performAction(TextInputAction action) async {
    AppFlowyEditorLog.editor.debug('performAction: $action');

    return onPerformAction(action);
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {
    AppFlowyEditorLog.editor.debug('performPrivateCommand: $action, $data');
  }

  @override
  void removeTextPlaceholder() {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void showToolbar() {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    switch (point.state) {
      case FloatingCursorDragState.Start:
        _isFloatingCursorVisible = true;
        break;

      case FloatingCursorDragState.Update:
        _isFloatingCursorVisible = true;
        break;

      case FloatingCursorDragState.End:
        _isFloatingCursorVisible = false;
        break;
    }

    onFloatingCursor?.call(point);
  }

  @override
  void didChangeInputControl(
    TextInputControl? oldControl,
    TextInputControl? newControl,
  ) {}

  @override
  void performSelector(String selectorName) {
    AppFlowyEditorLog.editor.debug('performSelector: $selectorName');

    final currentTextEditingValue = this.currentTextEditingValue?.unformat();
    if (currentTextEditingValue == null) {
      return;
    }

    if (selectorName == _deleteBackwardSelectorName) {
      final oldText = currentTextEditingValue.text;
      final selection = currentTextEditingValue.selection;
      final deleteRange = selection.isCollapsed
          ? TextRange(
              start: selection.start - 1,
              end: selection.end,
            )
          : selection;
      final deleteSelection = TextSelection(
        baseOffset: selection.baseOffset - 1,
        extentOffset: selection.extentOffset - 1,
      );

      if (!deleteRange.isValid) {
        return;
      }

      // valid the result
      onDelete(
        TextEditingDeltaDeletion(
          oldText: oldText,
          deletedRange: deleteRange,
          selection: deleteSelection,
          composing: TextRange.empty,
        ),
      );
    }
  }

  @override
  void insertContent(KeyboardInsertedContent content) {
    assert(
      contentInsertionConfiguration?.allowedMimeTypes
              .contains(content.mimeType) ??
          false,
    );
    contentInsertionConfiguration?.onContentInserted.call(content);
  }

  // On Windows the IME reports the caret at the start of the composing region
  // during composition; move it to the end so the rest of the pipeline (which
  // assumes caret-at-end) inserts the composing text in the correct position.
  TextEditingValue _normalizeComposingSelection(TextEditingValue value) {
    if (!_isWindows) {
      return value;
    }
    final composing = value.composing;
    final selection = value.selection;
    if (composing.isValid &&
        !composing.isCollapsed &&
        selection.isCollapsed &&
        selection.baseOffset == composing.start) {
      return value.copyWith(
        selection: TextSelection.collapsed(offset: composing.end),
      );
    }

    return value;
  }

  void _updateComposing(TextEditingDelta delta) {
    // Noted patch: a phone's keyboard may start a new composition right after
    // the last one; its range is not part of that.
    if (delta is TextEditingDeltaNonTextUpdate || _isMobile) {
      composingTextRange = delta.composing;
    } else {
      composingTextRange = composingTextRange != null &&
              composingTextRange!.start != -1 &&
              delta.composing.end != -1
          ? TextRange(
              start: composingTextRange!.start,
              end: delta.composing.end,
            )
          : delta.composing;
    }

    // solve the issue where the Chinese IME doesn't continue deleting after the input content has been deleted.
    if (PlatformExtension.isMacOS &&
        (composingTextRange?.isCollapsed ?? false)) {
      composingTextRange = TextRange.empty;
    }
  }
}

/// Noted patch: a line as the engine holds it ([raw]) and with an ordinary space
/// before it ([value]), the mark that space is there, and where it is. The mark
/// is null if the engine removed it.
typedef _EngineLine = ({
  TextEditingValue value,
  TextEditingValue raw,
  String? mark,
  int at,
});

/// Noted patch: the engine made [value] of [base].
class _EngineUpdate {
  _EngineUpdate(this.base, this.value, {this.selectedByEngine = false});

  final TextEditingValue? base;
  TextEditingValue value;

  /// The selection of [base] was made by the engine (Select all on a phone's
  /// keyboard).
  final bool selectedByEngine;

  /// Not to be put together with what comes after it: one character typed, with
  /// no composition going on, or anything done to a selection.
  bool get standsAlone {
    final base = this.base;
    if (base != null && !base.selection.isCollapsed) {
      return true;
    }
    if (base == null ||
        !base.composing.isCollapsed ||
        !value.composing.isCollapsed) {
      return false;
    }
    final edit = engineEditBetween(base, value);

    return edit.start == edit.end && edit.inserted.length == 1;
  }

  bool get isEnter {
    final base = this.base;

    return base != null && engineEditBetween(base, value).inserted == '\n';
  }

  /// The Enter of an edit that ends a composition with it.
  _EngineUpdate? get enterAfterText {
    final base = this.base;
    final caret = value.selection.extentOffset;
    if (base == null ||
        base.composing.isCollapsed ||
        !value.selection.isCollapsed) {
      return null;
    }
    final edit = engineEditBetween(base, value);
    final inserted = edit.inserted;
    if (inserted.length < 2 ||
        inserted.indexOf('\n') != inserted.length - 1 ||
        edit.start + inserted.length != caret) {
      return null;
    }

    return _EngineUpdate(
      TextEditingValue(
        text: value.text.replaceRange(caret - 1, caret, ''),
        selection: TextSelection.collapsed(offset: caret - 1),
      ),
      value,
    );
  }
}

/// Noted patch: passes everything on to its target until [release]; after
/// that it answers as a client with nothing in it.
class _ReleasableTextInputClient with TextInputClient {
  _ReleasableTextInputClient(this._target);

  TextInputClient? _target;

  void release() => _target = null;

  @override
  TextEditingValue? get currentTextEditingValue =>
      _target?.currentTextEditingValue;

  @override
  AutofillScope? get currentAutofillScope => _target?.currentAutofillScope;

  @override
  void updateEditingValue(TextEditingValue value) =>
      _target?.updateEditingValue(value);

  @override
  void performAction(TextInputAction action) =>
      _target?.performAction(action);

  @override
  void insertContent(KeyboardInsertedContent content) =>
      _target?.insertContent(content);

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) =>
      _target?.performPrivateCommand(action, data);

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) =>
      _target?.updateFloatingCursor(point);

  @override
  void showAutocorrectionPromptRect(int start, int end) =>
      _target?.showAutocorrectionPromptRect(start, end);

  @override
  bool onFocusReceived() => _target?.onFocusReceived() ?? false;

  @override
  void connectionClosed() => _target?.connectionClosed();

  @override
  void didChangeInputControl(
    TextInputControl? oldControl,
    TextInputControl? newControl,
  ) =>
      _target?.didChangeInputControl(oldControl, newControl);

  @override
  void showToolbar() => _target?.showToolbar();

  @override
  void insertTextPlaceholder(Size size) => _target?.insertTextPlaceholder(size);

  @override
  void removeTextPlaceholder() => _target?.removeTextPlaceholder();

  @override
  void performSelector(String selectorName) =>
      _target?.performSelector(selectorName);
}

const String _whitespace = ' ';
const int _len = _whitespace.length;

extension on TextEditingValue {
  bool isValid() {
    if (selection.baseOffset < 0 ||
        selection.extentOffset < 0 ||
        selection.baseOffset > text.length ||
        selection.extentOffset > text.length) {
      return false;
    }

    return true;
  }

  // The IME will not report the backspace button if the cursor is at the beginning of the text.
  // Therefore, we need to add a transparent symbol at the start to ensure that we can capture the backspace event.
  TextEditingValue format() {
    final text = _whitespace + this.text;
    final selection = this.selection >> _len;

    TextRange composing = this.composing >> _len;
    final textLength = text.length;

    // check invalid composing
    if (composing.start > textLength || composing.end > textLength) {
      composing = TextRange.empty;
    }

    return TextEditingValue(
      text: text,
      selection: selection,
      composing: composing,
    );
  }

  TextEditingValue unformat() {
    return TextEditingValue(
      text: text << _len,
      selection: selection << _len,
      composing: composing << _len,
    );
  }
}

extension on TextEditingDelta {
  TextEditingDelta format() {
    if (this is TextEditingDeltaInsertion) {
      return (this as TextEditingDeltaInsertion).format();
    } else if (this is TextEditingDeltaDeletion) {
      return (this as TextEditingDeltaDeletion).format();
    } else if (this is TextEditingDeltaReplacement) {
      return (this as TextEditingDeltaReplacement).format();
    } else if (this is TextEditingDeltaNonTextUpdate) {
      return (this as TextEditingDeltaNonTextUpdate).format();
    }
    throw UnimplementedError();
  }
}

extension TextEditingDeltaInsertionExtension on TextEditingDeltaInsertion {
  TextEditingDeltaInsertion format() {
    final startWithSpace = oldText.startsWith(_whitespace);

    return TextEditingDeltaInsertion(
      oldText: startWithSpace ? oldText << _len : oldText,
      textInserted: textInserted,
      insertionOffset:
          startWithSpace ? insertionOffset - _len : insertionOffset,
      selection: startWithSpace ? selection << _len : selection,
      composing: startWithSpace ? composing << _len : composing,
    );
  }
}

extension on TextEditingDeltaDeletion {
  TextEditingDeltaDeletion format() => TextEditingDeltaDeletion(
        oldText: oldText << _len,
        deletedRange: deletedRange << _len,
        selection: selection << _len,
        composing: composing << _len,
      );
}

extension on TextEditingDeltaReplacement {
  TextEditingDeltaReplacement format() => TextEditingDeltaReplacement(
        oldText: oldText << _len,
        replacementText: replacementText,
        replacedRange: replacedRange << _len,
        selection: selection << _len,
        composing: composing << _len,
      );
}

extension on TextEditingDeltaNonTextUpdate {
  TextEditingDeltaNonTextUpdate format() => TextEditingDeltaNonTextUpdate(
        oldText: oldText << _len,
        selection: selection << _len,
        composing: composing << _len,
      );
}

extension on TextSelection {
  TextSelection operator <<(int shiftAmount) => shift(-shiftAmount);

  TextSelection operator >>(int shiftAmount) => shift(shiftAmount);

  TextSelection shift(int shiftAmount) => TextSelection(
        baseOffset: max(0, baseOffset + shiftAmount),
        extentOffset: max(0, extentOffset + shiftAmount),
      );
}

extension on TextRange {
  TextRange operator <<(int shiftAmount) => shift(-shiftAmount);

  TextRange operator >>(int shiftAmount) => shift(shiftAmount);

  TextRange shift(int shiftAmount) => !isValid
      ? this
      : TextRange(
          start: max(0, start + shiftAmount),
          end: max(0, end + shiftAmount),
        );
}

extension on String {
  String operator <<(int shiftAmount) => shift(shiftAmount);

  String shift(int shiftAmount) {
    if (shiftAmount > length) {
      return '';
    }

    return substring(shiftAmount);
  }
}
