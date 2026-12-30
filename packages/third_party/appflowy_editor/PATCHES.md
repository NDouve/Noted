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
- Also: the URL field's text is cleared when the menu goes, for the same
  reason, and the keyboard doesn't learn it; a file picked after the menu closed
  is dropped (`setState` on a disposed state threw). `uploadImagePickerForTest`
  is the picker of a test.
- Noted: an encrypted box's slash menu has no Image item (the field is not
  private input and has no secure copy), so the menu is only reached from
  other notes; the patch stays as the backstop for the editor it is given.

## 7. Each transaction has its own compose map

- File: `lib/src/core/transform/transaction.dart`.
- What: `_composeMap`, the edits `insertText`, `deleteText` and the like collect
  until the transaction composes, is a field of `Transaction`, not a static of
  the `TextTransaction` extension.
- Why: the static was shared by every transaction in the app. The text of a
  transaction that was never applied stayed in it (plaintext after a lock, in
  an encrypted box), and another transaction composed it by mistake.

## 8. A pending paste holds the editor weakly; a disposed editor is empty

- Files: `lib/src/editor/editor_component/service/shortcuts/command/paste_command.dart`,
  `lib/src/service/internal_key_event_handlers/copy_paste_handler.dart`,
  `lib/src/editor_state.dart`, `lib/src/core/document/document.dart`,
  `lib/src/core/document/node.dart`,
  `lib/src/editor/block_component/table_block_component/table_col.dart`.
- What: the paste handlers hold the `EditorState` as a `WeakReference` across
  the `await` on the clipboard, and drop the paste if it is gone or disposed.
  `EditorState.dispose` clears the undo and redo stacks, and `Document.dispose`
  empties every node (children, attributes, parent) through
  `Node.releaseContent`. The table's post-frame row-height callback returns
  when the editor is disposed or the column unmounted (emptying the document
  once broke it, so it was undone before; now nothing reads the document after
  dispose).
- Why: a paste suspended on a slow clipboard kept the editor state strongly
  reachable after the box locked, and disposal left its document and history in
  it (invariant 3).

## 9. The image block can draw its image with a caller-set builder

- Files: `lib/src/editor/block_component/image_block_component/image_block_component.dart`.
- What: `ImageBlockComponentBuilder` and `ImageBlockComponentWidget` take an
  optional `imageBuilder` (`ImageBlockComponentImageBuilder`: context, src,
  width, height, alignment) that draws the image in place of `ResizableImage`.
  Null keeps the default.
- Why: `ResizableImage` decodes through `Image.memory`/`Image.network`, which
  put the image bytes (as a `MemoryImage` key) in the shared `ImageCache` and
  fetch a URL on their own. An encrypted box must show an existing image
  without either (invariant 3, decisions 0009 and 0267).

## 10. Typed text that waits for the debounce can be applied or dropped

- Files: `lib/src/editor/editor_component/service/ime/non_delta_input_service.dart`,
  `lib/src/editor/editor_component/service/ime/text_input_service.dart`,
  `lib/src/editor/editor_component/service/keyboard_service.dart`,
  `lib/src/editor/editor_component/service/keyboard_service_widget.dart`.
- What: on iOS and Android `updateEditingValue` applies typed text from a 10 ms
  timer. That text is a field of the service, no longer captured by the timer's
  closure. `AppFlowyKeyboardService.applyWaitingInput` applies it before it
  returns (character shortcuts and interceptors don't run on it). It applies the
  delta as the whole change to the text: an insertion goes at its own offset and
  deletes no selection, and over a selection of several blocks what stands at the
  platform's selection replaces them. An update back to the text the editor has
  drops what waits; so do `EditorState.dispose` and the keyboard widget's
  `dispose`, which also takes its listener off the editor state.
  `AppFlowyKeyboardService.dropInput` drops it and closes the connection to the
  keyboard while the editor is still in the tree. Each service has
  its own debounce key; the static one let one editor cancel another's text. A
  test's platform override turns the debounce on.
- Why: an encrypted box that closes within those 10 ms must seal the text while
  it still has its key, and nothing may hold it afterwards (invariant 3,
  decisions 0295 and 0322).
