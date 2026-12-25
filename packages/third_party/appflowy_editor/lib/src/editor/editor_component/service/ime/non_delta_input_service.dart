import 'dart:async';
import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/engine_edit.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/text_diff.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/text_input_service.dart';
import 'package:appflowy_editor/src/editor/util/platform_extension.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, visibleForTesting;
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
  // what the engine makes of that line. So it is known which one that was, and
  // an edit of an older one is done to the line as it is now
  // ([rebaseEngineEdit]).

  /// What the engine sent last, or was given first. Null while closed.
  _EngineLine? _received;

  /// What it was given after that and has not answered, oldest first.
  final List<_EngineLine> _sent = [];

  /// What the engine holds once it has read everything sent to it. Null if that
  /// is not known, or the space before the line is gone.
  TextEditingValue? _expected;

  /// Edits not applied yet (mobile only: they are put together for a moment).
  final List<_EngineUpdate> _updates = [];
  Timer? _updatesTimer;

  static const int _maxSent = 16;

  /// The ordinary space first; a tab is next, as a phone's keyboard passes over
  /// both when it looks if a sentence starts.
  static final List<String> _marks = [
    ' ',
    '\t',
    for (final code in [
      0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, //
      0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x202F, 0x205F, 0x3000,
    ])
      String.fromCharCode(code),
  ];

  /// Stands in for the platform the test runs on.
  @visibleForTesting
  static TargetPlatform? debugPlatform;

  bool get _isWindows => debugPlatform == null
      ? PlatformExtension.isWindows
      : debugPlatform == TargetPlatform.windows;

  bool get _isMobile => debugPlatform == null
      ? PlatformExtension.isMobile
      : debugPlatform == TargetPlatform.android ||
          debugPlatform == TargetPlatform.iOS;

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

    final base = _engineBaseOf(value);
    value = _received!.value;
    final composing = _updates.lastOrNull?.value.composing ?? composingTextRange;
    if (base == value &&
        (_isRange(value.composing) || !_isRange(composing))) {
      return;
    }

    if (!_isMobile) {
      unawaited(_applyUpdate(_EngineUpdate(base, value)));

      return;
    }

    // On mobile, the IME will send a lot of updateEditingValue events, so we
    // need to debounce it to combine them together.
    // Noted patch: a finished keystroke is not combined with the next one, as
    // it may be a shortcut (Enter, the space of "- ").
    final last = _updates.lastOrNull;
    if (last != null && last.value == base && !last.isKeystroke) {
      last.value = value;
    } else {
      _updates.add(_EngineUpdate(base, value));
    }
    _updatesTimer?.cancel();
    _updatesTimer = Timer(const Duration(milliseconds: 10), () async {
      while (_updates.isNotEmpty) {
        await _applyUpdate(_updates.removeAt(0));
      }
    });
  }

  /// The line the engine made [value] of. Those before it are done with, and
  /// [value] is what was received last.
  TextEditingValue? _engineBaseOf(TextEditingValue value) {
    final received = _received;
    final text = value.text;
    final mark = text.isEmpty ? null : text[0];

    // A Backspace at the start of the line took the mark. The line may have been
    // sent more than once, and which of them this was is not known.
    if (value.selection.extentOffset == 0) {
      final base = [received, ..._sent].nonNulls.lastWhereOrNull(
            (line) =>
                line.mark != null &&
                line.value.selection.extentOffset == 1 &&
                line.value.text.substring(1) == text,
          );
      if (base != null) {
        _received = (value: value, mark: null);

        return base.value;
      }
    }

    var line = received;
    if (received == null || received.mark != mark) {
      final i = _sent.indexWhere((s) => s.mark == mark);
      if (i >= 0) {
        line = _sent[i];
        _sent.removeRange(0, i + 1);
      } else if (received?.mark != null && _sent.isNotEmpty) {
        // The engine changed the mark itself.
        line = _sent.last;
        _sent.clear();
      }
    }
    if (line?.mark != null && _marks.contains(mark)) {
      value = value.copyWith(text: text.replaceRange(0, 1, ' '));
      _received = (value: value, mark: mark);
    } else {
      _received = (value: value, mark: null);
    }

    return line?.value;
  }

  /// What [update] makes of the line as it is now.
  TextEditingValue _rebased(_EngineUpdate update, TextEditingValue? line) {
    final base = update.base;
    if (line == null || base == null || line == base) {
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

  Future<void> _applyUpdate(_EngineUpdate update) async {
    final line = currentTextEditingValue;
    final base = update.base;
    final value = _rebased(update, line);
    if (attached) {
      final received = _received;
      _expected = received?.mark == null
          ? null
          : _sent.isEmpty
              ? received?.value
              : _sent.last.value;
      currentTextEditingValue = value;
    }
    if (value != line) {
      final willApply = await apply(getTextEditingDeltas(line ?? base, value));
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

  bool get _isComposingOnWindows =>
      _isWindows && _isRange(composingTextRange);

  static bool _isRange(TextRange? range) =>
      range != null && range.isValid && !range.isCollapsed;

  void _send(TextEditingValue value) {
    final used = {_received?.mark, for (final s in _sent) s.mark};
    final mark = _marks.firstWhere((m) => !used.contains(m));
    _textInputConnection!.setEditingState(
      value.copyWith(text: value.text.replaceRange(0, 1, mark)),
    );
    _expected = value;
    final line = (value: value, mark: mark);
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
    if (delta is TextEditingDeltaNonTextUpdate) {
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

/// Noted patch: a line as the engine holds it, but with an ordinary space
/// before it, and the mark that space is there. Null if the engine removed it.
typedef _EngineLine = ({TextEditingValue value, String? mark});

/// Noted patch: the engine made [value] of [base].
class _EngineUpdate {
  _EngineUpdate(this.base, this.value);

  final TextEditingValue? base;
  TextEditingValue value;

  /// One character typed, with no composition going on.
  bool get isKeystroke {
    final base = this.base;
    if (base == null ||
        !base.composing.isCollapsed ||
        !value.composing.isCollapsed) {
      return false;
    }
    final edit = engineEditBetween(base, value);

    return edit.start == edit.end && edit.inserted.length == 1;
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
