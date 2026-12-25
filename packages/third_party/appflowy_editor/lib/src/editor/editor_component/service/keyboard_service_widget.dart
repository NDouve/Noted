import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/delta_input_on_floating_cursor_update.dart';
import 'package:appflowy_editor/src/editor/util/platform_extension.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'ime/delta_input_impl.dart';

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

  // Noted patch: the line a waiting Enter was put in as a tap came, until the
  // next frame: the place of the tap is still one in the line as it was.
  ({Path path, int start, int end, int added, int last})? _split;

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
        _applyPendingEdit();
        focusNode.requestFocus();
        textInputService.close();

        return true;
      },
    );
    editorState.service.selectionService
        .registerGestureInterceptor(interceptor);

    textInputService = buildTextInputService();

    focusNode = widget.focusNode ?? FocusNode(debugLabel: 'keyboard service');
    focusNode.addListener(_onFocusChanged);

    keepEditorFocusNotifier.addListener(_onKeepEditorFocusChanged);
  }

  @override
  void dispose() {
    textInputService.close();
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
  /// shortcut in it is not run, but Enter makes a new line.
  void _applyPendingEdit() {
    final at = previousSelection?.normalized;
    final edit = at == null ? null : textInputService.takePendingEdit();
    if (edit == null) {
      return;
    }
    final node = editorState.getNodeAtPath(at!.start.path);
    final delta = node?.delta;
    if (node == null || delta == null) {
      return;
    }
    if (edit.inserted.contains('\n') &&
        node.parent?.type != TableCellBlockKeys.type) {
      final same = at.isSingle && delta.toPlainText() == edit.line;
      final start = same ? edit.start : min(at.startIndex, delta.length);
      _applyPendingLines(
        node,
        start,
        same ? edit.end : start,
        edit.inserted.split('\n'),
      );

      return;
    }
    final transaction = editorState.transaction;
    var start = edit.start;
    if (at.isSingle && delta.toPlainText() == edit.line) {
      if (edit.end > start) {
        transaction.deleteText(node, start, edit.end - start);
      }
    } else {
      start = min(at.startIndex, delta.length);
    }
    if (edit.inserted.isNotEmpty) {
      transaction.insertText(node, start, edit.inserted);
    }
    editorState.apply(transaction, withUpdateSelection: false);

    // The caret's new place moves along with the text before it.
    final to = editorState.selection;
    if (to != null &&
        to.isCollapsed &&
        to != previousSelection &&
        to.start.path.equals(node.path)) {
      final length = node.delta?.length ?? 0;
      final offset = to.startIndex < at.endIndex
          ? to.startIndex
          : to.startIndex + length - delta.length;
      previousSelection = to;
      editorState.selection = Selection.collapsed(
        Position(path: node.path, offset: offset.clamp(0, length)),
      );
    }
  }

  /// Noted patch: the text of [node] from [start] to [end] becomes [lines], as
  /// Enter between them makes them.
  void _applyPendingLines(Node node, int start, int end, List<String> lines) {
    const lists = {
      BulletedListBlockKeys.type,
      NumberedListBlockKeys.type,
      TodoListBlockKeys.type,
    };
    final delta = node.delta!;
    final path = node.path;
    final children = node.children.map((n) => n.deepCopy()).toList();
    // Enter in an empty list item ends the list.
    final ends = lists.contains(node.type) &&
        delta.isEmpty &&
        lines.length == 2 &&
        lines.first.isEmpty;
    final direction = node.attributes[blockComponentTextDirection];
    final nodes = [
      for (final (i, text) in lines.indexed.skip(1))
        Node(
          type: lists.contains(node.type) && !ends
              ? node.type
              : ParagraphBlockKeys.type,
          attributes: {
            if (direction != null) blockComponentTextDirection: direction,
            if (node.type == TodoListBlockKeys.type && !ends)
              TodoListBlockKeys.checked: false,
            blockComponentDelta: (i < lines.length - 1
                    ? (Delta()..insert(text))
                    : Delta(
                        operations: [
                          if (text.isNotEmpty) TextInsert(text),
                          ...delta.slice(end),
                        ],
                      ))
                .toJson(),
          },
          children: i < lines.length - 1 ? const [] : children,
        ),
    ];
    final transaction = editorState.transaction;
    if (ends) {
      transaction
        ..insertNodes(path, nodes)
        ..deleteNode(node);
    } else {
      transaction.deleteText(node, start, delta.length - start);
      if (lines.first.isNotEmpty) {
        transaction.insertText(node, start, lines.first);
      }
      if (children.isNotEmpty) {
        transaction.deleteNodes(node.children);
      }
      transaction.insertNodes(path.next, nodes);
    }
    final to = editorState.selection;
    editorState.apply(transaction, withUpdateSelection: false);
    if (to == null || ends) {
      return;
    }
    final added = lines.length - 1;
    if (to == previousSelection) {
      _split = (
        path: path,
        start: start,
        end: end,
        added: added,
        last: lines.last.length,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) => _split = null);

      return;
    }

    // The caret's new place moves along with the lines before it.
    Position moved(Position p) {
      final depth = path.length - 1;
      if (p.path.length < path.length ||
          !p.path.sublist(0, depth).equals(path.sublist(0, depth)) ||
          p.path[depth] < path[depth]) {
        return p;
      }
      final own = p.path.equals(path);
      if (own && p.offset <= start) {
        return p;
      }

      return Position(
        path: [...p.path]..[depth] += added,
        offset: own
            ? lines.last.length + max(0, p.offset - end)
            : p.offset,
      );
    }

    previousSelection = to;
    editorState.selection = Selection(
      start: moved(to.start),
      end: moved(to.end),
    );
  }

  void _onSelectionChanged() {
    final split = _split;
    _split = null;
    final tapped = editorState.selection;
    if (split != null &&
        tapped != null &&
        tapped.isCollapsed &&
        editorState.selectionUpdateReason == SelectionUpdateReason.uiEvent &&
        tapped.start.path.equals(split.path) &&
        tapped.start.offset > split.start) {
      editorState.selection = Selection.collapsed(
        Position(
          path: [...split.path]..last += split.added,
          offset: split.last + max(0, tapped.start.offset - split.end),
        ),
      );

      return;
    }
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
