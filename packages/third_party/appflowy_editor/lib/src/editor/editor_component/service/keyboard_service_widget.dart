import 'dart:async';
import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/delta_input_on_floating_cursor_update.dart';
import 'package:appflowy_editor/src/editor/util/platform_extension.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'ime/delta_input_impl.dart';
import 'ime/engine_edit.dart';
import 'ime/typed_text.dart';

// handle software keyboard and hardware keyboard
class KeyboardServiceWidget extends StatefulWidget {
  const KeyboardServiceWidget({
    super.key,
    this.commandShortcutEvents = const [],
    this.characterShortcutEvents = const [],
    this.focusNode,
    this.contentInsertionConfiguration,
    this.textInputConfigurationBuilder,
    required this.child,
  });

  final ContentInsertionConfiguration? contentInsertionConfiguration;

  /// Noted patch: changes the text input configuration attached with. Null
  /// keeps the default.
  final TextInputConfiguration Function(TextInputConfiguration base)?
      textInputConfigurationBuilder;
  final FocusNode? focusNode;
  final List<CommandShortcutEvent> commandShortcutEvents;
  final List<CharacterShortcutEvent> characterShortcutEvents;
  final Widget child;

  @override
  State<KeyboardServiceWidget> createState() => KeyboardServiceWidgetState();
}

@visibleForTesting
class KeyboardServiceWidgetState extends State<KeyboardServiceWidget>
    implements AppFlowyKeyboardService {
  late final SelectionGestureInterceptor interceptor;
  late final EditorState editorState = context.read<EditorState>();
  late final TextInputService textInputService;
  late final FocusNode focusNode;

  final List<AppFlowyKeyboardServiceInterceptor> interceptors = [];

  // previous selection
  Selection? previousSelection;

  // Noted patch: what a tap took out of the input service, and the selection it
  // was typed at, until the tap is through.
  ({
    Selection at,
    ({String line, int start, int end, String inserted}) edit,
  })? _pending;

  // use for IME only
  bool enableIMEShortcuts = true;

  // use for hardware keyboard only
  bool enableKeyboardShortcuts = true;

  @override
  void initState() {
    super.initState();

    editorState.selectionNotifier.addListener(_onSelectionChanged);

    interceptor = SelectionGestureInterceptor(
      key: 'keyboard',
      canTap: (details) {
        enableIMEShortcuts = true;
        _takePendingEdit();
        if (_pending != null) {
          // If the tap leaves the selection as it is.
          scheduleMicrotask(() => _applyPendingEdit(taken: true));
        }
        focusNode.requestFocus();
        textInputService.close();

        return true;
      },
    );
    editorState.service.selectionService
        .registerGestureInterceptor(interceptor);

    textInputService = buildTextInputService();
    // Noted patch: input still waiting doesn't outlive the editor state.
    editorState.onDispose.addListener(textInputService.dropWaitingInput);

    focusNode = widget.focusNode ?? FocusNode(debugLabel: 'keyboard service');
    focusNode.addListener(_onFocusChanged);

    keepEditorFocusNotifier.addListener(_onKeepEditorFocusChanged);
  }

  @override
  void dispose() {
    // Noted patch: nor this widget. The editor state may be shown again by
    // another one, where the timer would type the input at the new caret, and
    // nothing may be applied while the tree is taken down.
    editorState.onDispose.removeListener(textInputService.dropWaitingInput);
    dropInput();
    editorState.selectionNotifier.removeListener(_onSelectionChanged);
    editorState.service.selectionService.unregisterGestureInterceptor(
      'keyboard',
    );
    focusNode.removeListener(_onFocusChanged);
    if (widget.focusNode == null) {
      focusNode.dispose();
    }
    keepEditorFocusNotifier.removeListener(_onKeepEditorFocusChanged);
    super.dispose();
  }

  @override
  void disable({
    bool showCursor = false,
    UnfocusDisposition disposition = UnfocusDisposition.previouslyFocusedChild,
  }) {
    focusNode.unfocus(disposition: disposition);
  }

  @override
  void enable() {
    focusNode.requestFocus();
  }

  @override
  void enableShortcuts() {
    enableKeyboardShortcuts = true;
  }

  @override
  void disableShortcuts() {
    enableKeyboardShortcuts = false;
  }

  // Used in mobile only
  @override
  void closeKeyboard() {
    _applyPendingEdit();
    textInputService.close();
  }

  // Used in mobile only
  @override
  void enableKeyBoard(Selection selection) {
    _attachTextInputService(selection);
  }

  // Noted patch: see [AppFlowyKeyboardService.updateCaretPosition].
  @override
  void updateCaretPosition() => _updateCaretPosition(editorState.selection);

  // Noted patch: closing forgets what waits too, and unlike dropWaitingInput it
  // sends the platform nothing more of the line.
  @override
  void dropInput() {
    _pending = null;
    textInputService.close();
  }

  // Noted patch: as onInsert, onReplace and onDelete, without the waits.
  @override
  void applyWaitingInput() {
    _applyPendingEdit(taken: true);
    var typed = <TextEditingDelta>[];
    for (final delta in textInputService.takeWaitingInput()) {
      // A Backspace at the start of the line: it takes nothing of its text.
      if (delta is TextEditingDeltaDeletion && delta.deletedRange.isCollapsed) {
        _applyDeltas(typed);
        typed = [];
        if (editorState.selection != null) {
          // The document is changed before it returns its future.
          unawaited(onDelete(delta, editorState));
        }
      } else if (delta is! TextEditingDeltaNonTextUpdate) {
        typed.add(delta);
      }
    }
    _applyDeltas(typed);
  }

  void _applyDeltas(List<TextEditingDelta> deltas) {
    final at = editorState.selection?.normalized;
    if (at == null || deltas.isEmpty) {
      return;
    }
    final line = deltas.first.oldText;
    final last = deltas.last;
    final now = switch (last) {
      TextEditingDeltaInsertion() => last.oldText.replaceRange(
          last.insertionOffset,
          last.insertionOffset,
          last.textInserted,
        ),
      TextEditingDeltaReplacement() => last.oldText.replaceRange(
          last.replacedRange.start,
          last.replacedRange.end,
          last.replacementText,
        ),
      TextEditingDeltaDeletion() => last.oldText
          .replaceRange(last.deletedRange.start, last.deletedRange.end, ''),
      _ => last.oldText,
    };
    final edit = engineEditBetween(
      TextEditingValue(
        text: line,
        selection: _getCurrentTextEditingValue(at)?.selection ??
            const TextSelection.collapsed(offset: -1),
      ),
      TextEditingValue(text: now, selection: last.selection),
    );
    final typed = editorState.putTyped(
      at,
      edit.inserted,
      range: TextRange(start: edit.start, end: edit.end),
    );
    if (typed != null) {
      editorState.selection = Selection.collapsed(typed.caret);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget child = widget.child;
    // if there is no command shortcut event, we don't need to handle hardware keyboard.
    // like in read-only mode.
    if (widget.commandShortcutEvents.isNotEmpty) {
      // the Focus widget is used to handle hardware keyboard.
      child = Focus(
        focusNode: focusNode,
        onKeyEvent: _onKeyEvent,
        child: child,
      );
    }

    // ignore the default behavior of the space key on web
    if (kIsWeb) {
      child = Shortcuts(
        shortcuts: {
          LogicalKeySet(LogicalKeyboardKey.space):
              const DoNothingAndStopPropagationIntent(),
        },
        child: child,
      );
    }

    return child;
  }

  @override
  void registerInterceptor(AppFlowyKeyboardServiceInterceptor interceptor) {
    interceptors.add(interceptor);
  }

  @override
  void unregisterInterceptor(AppFlowyKeyboardServiceInterceptor interceptor) {
    interceptors.remove(interceptor);
  }

  /// handle hardware keyboard
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (!enableKeyboardShortcuts) {
      return KeyEventResult.ignored;
    }

    if ((event is! KeyDownEvent && event is! KeyRepeatEvent) ||
        !enableIMEShortcuts) {
      if (textInputService.composingTextRange != TextRange.empty) {
        return KeyEventResult.skipRemainingHandlers;
      }

      return KeyEventResult.ignored;
    }

    for (final shortcutEvent in widget.commandShortcutEvents) {
      // check if the shortcut event can respond to the raw key event
      if (shortcutEvent.canRespondToRawKeyEvent(event)) {
        final result = shortcutEvent.handler(editorState);
        if (result == KeyEventResult.handled) {
          AppFlowyEditorLog.keyboard.debug(
            'keyboard service - handled by command shortcut event: $shortcutEvent',
          );

          return KeyEventResult.handled;
        } else if (result == KeyEventResult.skipRemainingHandlers) {
          AppFlowyEditorLog.keyboard.debug(
            'keyboard service - skip by command shortcut event: $shortcutEvent',
          );

          return KeyEventResult.skipRemainingHandlers;
        }
        continue;
      }
    }

    return KeyEventResult.ignored;
  }

  /// Noted patch: puts what was typed just before the caret is taken elsewhere
  /// (a tap, an arrow key, the focus lost) where the caret was. As plain text: a
  /// shortcut in it is not run, but Enter makes a new line. With [taken], only
  /// what a tap took out ([_takePendingEdit]).
  void _applyPendingEdit({bool taken = false}) {
    if (!taken) {
      _takePendingEdit();
    }
    final pending = _pending;
    _pending = null;
    if (pending == null) {
      return;
    }
    final (:at, :edit) = pending;
    final same = at.isSingle &&
        editorState.getNodeAtPath(at.start.path)?.delta?.toPlainText() ==
            edit.line;
    final to = editorState.selection;
    final typed = editorState.putTyped(
      at,
      edit.inserted,
      // In a line that is another by now, what was typed goes in at the caret.
      range: same
          ? TextRange(start: edit.start, end: edit.end)
          : TextRange.collapsed(at.startIndex),
      other: to,
    );
    if (typed == null || to == null) {
      return;
    }

    previousSelection = to;
    if (to.normalized == at) {
      // Not as a tap's caret, which takes the focus.
      unawaited(
        editorState
            .updateSelectionWithReason(Selection.collapsed(typed.caret)),
      );
    } else {
      // The caret's new place moves along with the text before it.
      editorState.selection = typed.other;
    }
  }

  // The place of a tap is one in the text as it was, so what is taken as it
  // comes is applied once that place is known.
  void _takePendingEdit() {
    final at = previousSelection?.normalized;
    if (_pending != null || at == null) {
      return;
    }
    final edit = textInputService.takePendingEdit();
    if (edit != null) {
      _pending = (at: at, edit: edit);
    }
  }

  void _onSelectionChanged() {
    if (editorState.selection == null ||
        editorState.selectionUpdateReason == SelectionUpdateReason.uiEvent) {
      _applyPendingEdit();
    }

    final doNotAttach = editorState
        .selectionExtraInfo?[selectionExtraInfoDoNotAttachTextService];
    if (doNotAttach == true) {
      return;
    }

    // attach the delta text input service if needed
    final selection = editorState.selection;

    enableIMEShortcuts = true;

    if (selection == null) {
      textInputService.close();
    } else {
      // For the deletion, we should attach the text input service immediately.
      _attachTextInputService(selection);
      _updateCaretPosition(selection);

      if (editorState.selectionUpdateReason == SelectionUpdateReason.uiEvent) {
        focusNode.requestFocus();
        AppFlowyEditorLog.editor.debug('keyboard service - request focus');
      } else {
        AppFlowyEditorLog.editor.debug(
          'keyboard service - selection changed: $selection',
        );
      }
    }

    previousSelection = selection;
  }

  void _attachTextInputService(Selection selection) {
    final textEditingValue = _getCurrentTextEditingValue(selection);
    AppFlowyEditorLog.editor.debug(
      'keyboard service - attach text input service: $textEditingValue',
    );
    if (textEditingValue != null) {
      final configuration = TextInputConfiguration(
        viewId: View.of(context).viewId,
        inputType: TextInputType.multiline,
        textCapitalization: TextCapitalization.sentences,
        inputAction: TextInputAction.newline,
        keyboardAppearance: Theme.of(context).brightness,
        allowedMimeTypes:
            widget.contentInsertionConfiguration?.allowedMimeTypes ?? [],
      );
      textInputService.attach(
        textEditingValue,
        widget.textInputConfigurationBuilder?.call(configuration) ??
            configuration,
      );
      // disable shortcuts when the IME active
      enableIMEShortcuts = textEditingValue.composing == TextRange.empty;
    } else {
      enableIMEShortcuts = true;
    }
  }

  // This function is used to get the current text editing value of the editor
  // based on the given selection.
  TextEditingValue? _getCurrentTextEditingValue(Selection selection) {
    // Noted patch: of a selection made backwards the lines came in reverse.
    selection = selection.normalized;

    // Get all the editable nodes in the selection.
    final editableNodes = editorState
        .getNodesInSelection(selection)
        .where((element) => element.delta != null);

    // if the selection is inline and the selection is updated by ui event,
    // we should clear the composing range on Android.
    final shouldClearComposingRange =
        editorState.selectionType == SelectionType.inline &&
            editorState.selectionUpdateReason == SelectionUpdateReason.uiEvent;

    if (PlatformExtension.isAndroid && shouldClearComposingRange) {
      textInputService.clearComposingTextRange();
    }

    // Get the composing text range.
    final composingTextRange =
        textInputService.composingTextRange ?? TextRange.empty;
    if (editableNodes.isNotEmpty) {
      // Get the text by concatenating all the editable nodes in the selection.
      var text = editableNodes.fold<String>(
        '',
        (sum, editableNode) => '$sum${editableNode.delta!.toPlainText()}\n',
      );

      // Remove the last '\n'.
      text = text.substring(0, text.length - 1);

      // Noted patch: the end is one in the last line.
      final lastLine = text.length - editableNodes.last.delta!.length;

      return TextEditingValue(
        text: text,
        selection: TextSelection(
          // Noted patch: a block without text at the start or the end (a
          // divider) is not in the text, nor is its offset.
          baseOffset:
              editorState.getNodeAtPath(selection.start.path)?.delta == null
                  ? 0
                  : min(selection.startIndex, text.length),
          extentOffset: selection.isSingle
              ? selection.endIndex
              : editorState.getNodeAtPath(selection.end.path)?.delta == null
                  ? text.length
                  : min(lastLine + selection.endIndex, text.length),
        ),
        composing: composingTextRange,
      );
    }

    // Noted patch: on a block without text the input stays open with an empty
    // line, so what is typed arrives (see onInsert).
    if (editorState.getNodeAtPath(selection.start.path) != null) {
      return const TextEditingValue(
        selection: TextSelection.collapsed(offset: 0),
      );
    }

    return null;
  }

  void _onFocusChanged() {
    AppFlowyEditorLog.editor.debug(
      'keyboard service - focus changed: ${focusNode.hasFocus}}',
    );

    /// On web, we don't need to close the keyboard when the focus is lost.
    if (kIsWeb) {
      return;
    }

    // clear the selection when the focus is lost.
    if (!focusNode.hasFocus) {
      if (keepEditorFocusNotifier.shouldKeepFocus) {
        return;
      }

      final children =
          WidgetsBinding.instance.focusManager.primaryFocus?.children;
      if (children != null && !children.contains(focusNode)) {
        editorState.selection = null;
      }
      _applyPendingEdit();
      textInputService.close();
    }
  }

  void _onKeepEditorFocusChanged() {
    AppFlowyEditorLog.editor.debug(
      'keyboard service - on keep editor focus changed: ${keepEditorFocusNotifier.value}}',
    );

    if (!keepEditorFocusNotifier.shouldKeepFocus) {
      focusNode.requestFocus();
    }
  }

  // only verify on macOS.
  void _updateCaretPosition(Selection? selection) {
    if (selection == null || !selection.isCollapsed) {
      return;
    }
    final node = editorState.getNodeAtPath(selection.start.path);
    if (node == null) {
      return;
    }
    final renderBox = node.renderBox;
    final selectable = node.selectable;
    if (renderBox != null && selectable != null) {
      final size = renderBox.size;
      final transform = renderBox.getTransformTo(null);
      final rect = selectable.getCursorRectInPosition(
        selection.end,
        shiftWithBaseOffset: true,
      );
      if (rect != null) {
        textInputService.updateCaretPosition(size, transform, rect);
      }
    }
  }

  NonDeltaTextInputService buildTextInputService() {
    return NonDeltaTextInputService(
      onInsert: (insertion) async {
        for (final interceptor in interceptors) {
          final result = await interceptor.interceptInsert(
            insertion,
            editorState,
            widget.characterShortcutEvents,
          );
          if (result) {
            AppFlowyEditorLog.input.info(
              'keyboard service onInsert - intercepted by interceptor: $interceptor',
            );

            return false;
          }
        }

        await onInsert(
          insertion,
          editorState,
          widget.characterShortcutEvents,
        );

        return true;
      },
      onDelete: (deletion) async {
        for (final interceptor in interceptors) {
          final result = await interceptor.interceptDelete(
            deletion,
            editorState,
          );
          if (result) {
            AppFlowyEditorLog.input.info(
              'keyboard service onDelete - intercepted by interceptor: $interceptor',
            );

            return false;
          }
        }

        await onDelete(
          deletion,
          editorState,
        );

        return true;
      },
      onReplace: (replacement) async {
        for (final interceptor in interceptors) {
          final result = await interceptor.interceptReplace(
            replacement,
            editorState,
            widget.characterShortcutEvents,
          );
          if (result) {
            AppFlowyEditorLog.input.info(
              'keyboard service onReplace - intercepted by interceptor: $interceptor',
            );

            return false;
          }
        }

        await onReplace(
          replacement,
          editorState,
          widget.characterShortcutEvents,
        );

        return true;
      },
      onNonTextUpdate: (nonTextUpdate) async {
        for (final interceptor in interceptors) {
          final result = await interceptor.interceptNonTextUpdate(
            nonTextUpdate,
            editorState,
            widget.characterShortcutEvents,
          );
          if (result) {
            AppFlowyEditorLog.input.info(
              'keyboard service onNonTextUpdate - intercepted by interceptor: $interceptor',
            );

            return false;
          }
        }

        await onNonTextUpdate(
          nonTextUpdate,
          editorState,
          widget.characterShortcutEvents,
        );

        return true;
      },
      onPerformAction: (action) async {
        for (final interceptor in interceptors) {
          final result = await interceptor.interceptPerformAction(
            action,
            editorState,
          );
          if (result) {
            AppFlowyEditorLog.input.info(
              'keyboard service onPerformAction - intercepted by interceptor: $interceptor',
            );

            return;
          }
        }

        await onPerformAction(
          action,
          editorState,
        );
      },
      onFloatingCursor: (point) async {
        for (final interceptor in interceptors) {
          final result = await interceptor.interceptFloatingCursor(
            point,
            editorState,
          );
          if (result) {
            AppFlowyEditorLog.input.info(
              'keyboard service onFloatingCursor - intercepted by interceptor: $interceptor',
            );

            return;
          }
        }

        await onFloatingCursorUpdate(
          point,
          editorState,
        );
      },
      contentInsertionConfiguration: widget.contentInsertionConfiguration,
    );
  }
}
