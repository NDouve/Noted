# Patches to appflowy_editor

Vendored from https://github.com/AppFlowy-IO/appflowy-editor at commit
`01eccc6ee36bd07698bd80915289fe7070478cd2` (version 6.1.0), the commit Noted
pinned before. Licence: `LICENSE` (dual AGPL-3.0 / MPL-2.0; Noted uses it under
MPL-2.0). Only `lib`, `assets`, `LICENSE`, `pubspec.yaml`, `README.md` and
`CHANGELOG.md` are kept; upstream's example, test and documentation folders are
left out. Files are as upstream, including the absence of per-file headers.

Upstream main (checked 2026-12-08, `cabdd281`) still builds its own
`TextInputConfiguration` in the keyboard service, so there is nothing to move to.

## 1. Caller-set text input configuration

- Files: `lib/src/editor/editor_component/service/editor.dart`,
  `lib/src/editor/editor_component/service/keyboard_service_widget.dart`.
- What: new optional `textInputConfigurationBuilder`
  (`TextInputConfiguration Function(TextInputConfiguration base)?`) on
  `AppFlowyEditor`, passed to `KeyboardServiceWidget`, which applies it to the
  configuration it attaches the text input with. Null keeps the default.
- Why: the encrypted box must open its input with
  `enableIMEPersonalizedLearning`, `enableSuggestions` and `autocorrect` off
  (invariant 3, decisions 0247 and 0250); upstream gives no way to set them.

## 2. The slash menu lets go of the editor state

- Files: `lib/src/editor/selection_menu/selection_menu_service.dart`,
  `lib/src/editor/editor_component/service/shortcuts/character/slash_command.dart`.
- What: `SelectionMenu` takes an optional `onDismissed`. On dismiss, and when
  its `EditorState` is disposed while it is open (it listens to
  `EditorState.onDispose`), it clears `onSelected` on its items and calls
  `onDismissed`. The slash command uses that to null its global
  `_selectionMenuService`, and dismisses any menu still open
  before it opens a new one (a dismiss before the post-frame show cancels it). `debugSlashMenuService` (`@visibleForTesting`)
  exposes the global.
- Why: the global service and the `onSelected` closures set on shared menu
  items (such as `standardSelectionMenuItems`) kept the editor state, with its
  document and undo history, reachable after the menu closed or the editor
  was disposed. For an encrypted box that is decrypted content kept past lock
  (invariant 3, decision 0009).
