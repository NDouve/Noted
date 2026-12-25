import 'dart:async';
import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/engine_edit.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/text_diff.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/text_input_service.dart';
import 'package:appflowy_editor/src/editor/util/platform_extension.dart';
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
  // had already taken still arrive as edits of the line as it was before, and
  // nothing in a message says which line it is an edit of. So the values the
  // engine may be holding are kept until it answers with an edit of one of
  // them, and an edit of an older one is done to the line as it is now
  // ([rebaseEngineEdit]).

  /// What the engine sent last, or was given first. Null while closed.
  TextEditingValue? _received;

  /// What it was given after that, oldest first, and when.
  final List<({TextEditingValue value, Duration at})> _sent = [];

  /// What the engine holds once it has read everything sent to it.
  TextEditingValue? _expected;

  /// Edits not applied yet (mobile only: they are put together for a moment).
  final List<_EngineUpdate> _updates = [];
  Timer? _updatesTimer;

  static const int _maxSent = 16;

  /// By then the engine has read what it was sent.
  static const Duration _sentLimit = Duration(milliseconds: 500);

  static final Stopwatch _clock = Stopwatch()..start();

  @visibleForTesting
  static Duration Function() debugNow = () => _clock.elapsed;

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
    _received = value;
    if (base == value) {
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

  /// The value the engine made [value] of: the one it is the fewest
  /// keystrokes from, the oldest if several are (it may still read the later
  /// ones). Those before it are done with.
  TextEditingValue? _engineBaseOf(TextEditingValue value) {
    final received = _received;
    if (received == null || _sent.isEmpty) {
      return received;
    }
    final now = debugNow();
    final read = _sent.lastIndexWhere((s) => now - s.at > _sentLimit);
    var best = read;
    var cost = 0;
    if (read < 0) {
      cost = engineEditCost(received, value);
    }
    for (var i = max(read, 0); i < _sent.length; i++) {
      final c = engineEditCost(_sent[i].value, value);
      if (i == read || c < cost) {
        best = i;
        cost = c;
      }
    }
    if (best < 0) {
      return received;
    }
    final base = _sent[best].value;
    _sent.removeRange(0, best + 1);

    return base;
  }

  Future<void> _applyUpdate(_EngineUpdate update) async {
    final line = currentTextEditingValue;
    final base = update.base;
    var value = update.value;
    if (line != null &&
        base != null &&
        (line.text != base.text || line.selection != base.selection)) {
      value = rebaseEngineEdit(
        base: base,
        value: value,
        onto: line,
        compositionLasts: !_isMobile,
      );
    }
    if (attached) {
      _expected = _sent.isEmpty ? update.value : _sent.last.value;
      currentTextEditingValue = value;
    }
    if (value != line) {
      final willApply = await apply(getTextEditingDeltas(line ?? base, value));
      if (!willApply && line != null && attached) {
        currentTextEditingValue = line;
      }
    }
    // The line is not what the engine will hold: tell it.
    final now = currentTextEditingValue;
    if (now != null && now != _expected && attached && !_isComposingOnWindows) {
      _send(now);
    }
  }

  bool get _isComposingOnWindows {
    final composing = composingTextRange;

    return _isWindows &&
        composing != null &&
        composing.isValid &&
        !composing.isCollapsed;
  }

  void _send(TextEditingValue value) {
    _textInputConnection!.setEditingState(value);
    _expected = value;
    if (_received == null) {
      _received = value;

      return;
    }
    _sent.add((value: value, at: debugNow()));
    if (_sent.length > _maxSent) {
      _received = _sent.removeAt(0).value;
    }
  }

  @override
  void close() {
    keepEditorFocusNotifier.reset();
    currentTextEditingValue = null;
    _received = null;
    _expected = null;
    _sent.clear();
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
