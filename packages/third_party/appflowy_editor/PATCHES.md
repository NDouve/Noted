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

## 3. appflowy's link menu can be redirected, and its click timer checks the editor

- Files: `lib/src/editor/toolbar/desktop/items/link/link_toolbar_item.dart`,
  `lib/src/editor/editor_component/style/default_text_span_decorator_for_attribute.dart`.
- What: a top-level `showLinkMenuOverride`. When it is set, `showLinkMenu`
  (the toolbar item, the default link span's click, `showLinkMenuCommand`)
  calls it instead of building the menu. Noted sets it (`installLinkGuard`) to
  open its own link dialog. The default link span's 200 ms timer, and the
  post-frame callback after it, do nothing on a disposed editor or an unmounted
  context.
- Why: the menu sits in the root overlay, shows the link's address (decrypted
  content in an encrypted box) after the box locks, and its field has keyboard
  learning on (invariant 3). Noted's own decorator (`linkTextSpanDecorator`)
  handles link clicks, so the default one is not used; the override keeps every
  other way in from opening appflowy's menu.

## 4. `AppFlowyClipboard.lastText` is never set

- File: `lib/src/infra/clipboard.dart`.
- What: `setData` no longer stores the text in the static `lastText` (a test
  hook; nothing in the package reads it).
- Why: the static kept the last text copied, for the app's life (invariant 3).

## 5. The text input service doesn't outlive its connection

- File: `lib/src/editor/editor_component/service/ime/non_delta_input_service.dart`.
- What: the service passes `TextInput.attach` a small forwarding client
  (`_ReleasableTextInputClient`) instead of itself, and `close()` empties it, so
  its target is null. Everything the service gets while attached is forwarded
  as before (editing values, actions, floating cursor, selectors, content).
  A reattach makes a new forwarder. `updateCaretPosition` also hands the
  connection a plain `Size`: in a debug build the editor's own size is a
  `_DebugSize` that points to its render box, and the connection keeps it.
- Why: Flutter's `TextInput` keeps its last connection, and with it the
  connection's client, after it closes. That client was the service, which holds
  the editor state: its document and undo history (invariant 3).
## 6. The image upload menu closes with its editor

- File: `lib/src/editor/block_component/image_block_component/image_upload_widget.dart`.
- What: `showImageMenu` (the slash menu's Image item) removes its overlay entry
  when its `EditorState` is disposed, and lets go of the editor state, the menu
  service and the insert callback when it closes, by any way. Its colours are
  read once from the menu service's style.
- Why: the entry sits in the root overlay and its closures held the editor
  state with its document and undo history, after a lock (invariant 3). The
  URL field's state outlives the menu in Flutter's last text input connection,
  and its closures with it, so they are emptied too.

## 7. Each transaction has its own compose map

- File: `lib/src/core/transform/transaction.dart`.
- What: `_composeMap`, the edits `insertText`, `deleteText` and the like collect
  until the transaction composes, is a field of `Transaction`, not a static of
  the `TextTransaction` extension.
- Why: the static was shared by every transaction in the app. The text of a
  transaction that was never applied stayed in it (plaintext after a lock, in
  an encrypted box), and another transaction composed it by mistake.

## 8. A disposed node lets go of its content

- File: `lib/src/core/document/node.dart`.
- What: `Node.dispose` also empties the node's children and attributes (its
  text), without notifying listeners. `Document.dispose` calls it on every node
  of the document, and `EditorState.dispose` calls that.
- Why: a backstop for invariant 3. If anything still holds a disposed editor
  state by mistake, the document it holds is empty. Nothing in Noted uses a
  document after its editor state is disposed.
