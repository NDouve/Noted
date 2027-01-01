import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/util/platform_extension.dart';
import 'package:flutter/material.dart';

/// End key event.
///
/// - support
///   - desktop
///   - web
///
final CommandShortcutEvent endCommand = CommandShortcutEvent(
  key: 'scroll to the bottom of the document',
  getDescription: () => AppFlowyEditorL10n.current.cmdScrollToBottom,
  command: 'ctrl+end',
  macOSCommand: 'end',
  handler: _endCommandHandler,
);

CommandShortcutEventHandler _endCommandHandler = (editorState) {
  // Noted patch: the caret goes along, as in any Windows or Linux editor; on
  // macOS the key only scrolls.
  if (!PlatformExtension.isMacOS) {
    return moveCursorBottomCommand.handler(editorState);
  }
  final scrollService = editorState.service.scrollService;
  if (scrollService == null) {
    return KeyEventResult.ignored;
  }
  // scroll the document to the bottom
  scrollService.scrollTo(
    scrollService.maxScrollExtent,
    duration: const Duration(milliseconds: 150),
  );

  return KeyEventResult.handled;
};
