import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

abstract class TextInputService {
  TextInputService({
    required this.onInsert,
    required this.onDelete,
    required this.onReplace,
    required this.onNonTextUpdate,
    required this.onPerformAction,
    this.onFloatingCursor,
    this.contentInsertionConfiguration,
  });

  Future<bool> Function(TextEditingDeltaInsertion insertion) onInsert;
  Future<bool> Function(TextEditingDeltaDeletion deletion) onDelete;
  Future<bool> Function(TextEditingDeltaReplacement replacement) onReplace;
  Future<bool> Function(TextEditingDeltaNonTextUpdate nonTextUpdate)
      onNonTextUpdate;
  Future<void> Function(TextInputAction action) onPerformAction;
  Future<void> Function(RawFloatingCursorPoint point)? onFloatingCursor;

  final ContentInsertionConfiguration? contentInsertionConfiguration;

  TextRange? get composingTextRange;

  bool get attached;

  void clearComposingTextRange();

  void updateCaretPosition(Size size, Matrix4 transform, Rect rect);

  /// Updates the [TextEditingValue] of the text currently being edited.
  ///
  /// Note that if there are IME-related requirements,
  /// please config `composing` value within [TextEditingValue]
  ///
  /// [BuildContext] is used to get current keyboard appearance(light or dark)
  void attach(
    TextEditingValue textEditingValue,
    TextInputConfiguration configuration,
  );

  /// Applies insertion, deletion and replacement
  ///   to the text currently being edited.
  ///   return false means will not apply
  ///
  /// For more information, please check [TextEditingDelta].
  Future<bool> apply(List<TextEditingDelta> deltas);

  /// Noted patch: takes what was typed and is not applied yet (on a phone keys
  /// wait 10 ms), as an edit of the text the line had, `line`. The caller puts it
  /// there: after a tap or a close it would go in at the wrong place, or be
  /// lost. Null if nothing waits.
  ({String line, int start, int end, String inserted})? takePendingEdit() =>
      null;

  /// Noted patch: takes the input that waits to be applied (on mobile it is
  /// debounced), as [onInsert] and the like would get it. The service holds it
  /// no more and won't apply it.
  List<TextEditingDelta> takeWaitingInput() => const [];

  /// Noted patch: forgets the input that waits to be applied.
  void dropWaitingInput() {}

  /// Closes the editing state of the text currently being edited.
  void close();
}
