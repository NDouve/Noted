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

## 10. Keys on their way when the editor changes the line are kept

- Files: `lib/src/editor/editor_component/service/ime/non_delta_input_service.dart`,
  `delta_input_on_non_text_update_impl.dart`, `delta_input_on_insert_impl.dart`,
  `lib/src/editor/util/platform_extension.dart`,
  `lib/src/editor/editor_component/service/ime/engine_edit.dart` (new),
  `text_diff.dart`, `text_input_service.dart` (`takePendingEdit`),
  `keyboard_service_widget.dart` (`_applyPendingEdit`).
- What: the space the editor puts before the line for the engine is another
  kind of space for each line the engine may hold (an ordinary one, a tab, the
  other Unicode spaces). It comes back in what the engine makes of that line,
  so the input service knows which line was edited. If that is not the line as
  it is now, the same edit is done to the line at its caret
  (`rebaseEngineEdit`) and the result is sent back. On a phone the values of
  10 ms are still put together, but a finished keystroke is kept apart from the
  next, and an edit by the editor no longer drops them; when the caret goes
  elsewhere or the input closes first, they are put where the caret was, as
  plain text. In a run of equal characters the diff follows the caret.
  The space is taken out wherever it is in what the engine sends (the engine's
  caret can get before it), and only that one: a space that was typed stays,
  and so does one pasted over the keyboard's Select all, which selects the
  editor's space too. The line is then sent again, so Copy can't take it. A
  selection the engine still has but the editor no longer does counts as
  replaced: what is typed goes in at the caret, a Backspace takes one character.
  A selection over more lines, or made backwards, is sent as it is in the text.
  A phone's Enter is kept apart from the end of a composition, and one that
  waits as the caret goes elsewhere makes a new line (not in a table cell). A
  phone's new composition starts with its own range. A caret the engine moves
  ends any selection, on the line it is in (`_positionAt`), and the shortcuts
  are back right after a composition. On Windows a composition that begins with
  the selected letter ends the selection too. `PlatformExtension.debugPlatform` stands in
  for the platform in tests, for all of the editor.
- Why: a list shortcut, Enter, a paste or an undo replaces the engine's text.
  Keys it had already taken arrive as edits of the old text. Upstream compared
  them with the new text, and the next value then deleted them again: "- order"
  typed fast was saved as "rder". Guessing the edited line from the texts alone
  lost letters in ordinary typing: "letter" with the second "t" deleted and
  typed again looked like a moved caret in the old line. Text typed before the
  space saved it in the note, and a letter equal to the selected one was lost.
- Tests: `packages/boxes/note/test/note_late_keys_test.dart` and
  `note_typing_fuzz_test.dart` (random typing against a model of the engine).

## 11. Clicks, typing and pastes on a block without text lose nothing

- Files: `table_block_component.dart`, `image_block_component.dart`,
  `desktop_selection_service.dart`, `selection_commands.dart`
  (`insertLineAfterSelectedBlock`, `insertLineAtCaretIfNone`,
  `deleteSelection`), `delta_input_on_insert_impl.dart`,
  `copy_paste_extension.dart`, `keyboard_service_widget.dart`.
- What: a click on a table's padding goes to the nearest cell. Text typed or
  pasted while only a table, divider, equation or image is selected goes on a
  new line below it, and the block stays; Delete and Backspace still remove it.
  A deletion that starts at such a block keeps the unselected end of the last
  line, and typing or pasting over it gets a line to go into. A selected table
  or image is highlighted.
- Why: a click beside a table's cells selected the whole table without showing
  it. A paste then deleted the table, and typing was thrown away.

## 12. A line's stored text holds only inserts

- Files: `selection_menu_widget.dart` (`SelectionMenuItem.insertAtCaret`,
  `_deleteSlash`), `lib/src/core/transform/transaction.dart` (`compose`),
  `lib/src/core/document/node.dart` (`delta`).
- What: a slash-menu item deletes nothing when the line has no `/`, and
  `insertAtCaret` runs it for a command, where no `/` was typed. A transaction
  stores only the inserts of a line's text. `Node.delta` skips a delete or a
  retain that is stored already; the attribute stays as it is until the line is
  edited.
- Why: Insert > Table deleted from index -1 on a line without a `/`. The range
  checks are asserts, so the release build saved `{"delete":1}`; on a line
  with a `/` it deleted the words after it.

## 13. Home and End stay in the line

- Files: `lib/src/editor/command/selection_commands.dart` (`moveCursor`).
- What: a move by line goes to the start or end of the caret's block, whatever
  is selected, and never to a neighbour.
- Why: at the end of a line End went to the start of the next one, as the right
  arrow does, and Home to the end of the line before: what was typed next
  landed there.

## 14. Pasted text: Windows line breaks, and no phone links

- Files: `paste_command.dart`.
- What: pasted plain text is split at `\r\n`, `\r` or `\n`. A web address in it
  still becomes a link; a line of digits no longer becomes a `tel:` link.
- Why: upstream threw away the result of the call that was to drop the `\r`, so
  each line kept one, unseen, in the saved text. Its phone rule made links of
  years, prices and order numbers.

## 15. Nothing pasted into a table cell is hidden

- Files: `copy_paste_extension.dart` (`pasteMultiLineNodes`),
  `table_cell_block_component.dart`, `table_node.dart`, `table_col.dart`.
- What: lines pasted into a cell go in its one block of text, with line breaks
  as Shift+Enter makes them; blocks that are no text go below the table. A cell
  that holds several blocks already shows all of them, and the row's height
  counts them (`_measuredHeight`, used by the measuring
  of 22 too).
- Why: each pasted line became a block of the cell, and a cell showed and
  measured only its first block.

## 16. A right-click on an editor nobody is in goes to the canvas

- Files: `selection_gesture.dart` (`takesSecondaryTap`),
  `desktop_selection_service.dart`.
- What: the editor takes a secondary press only while it has a selection or a
  context menu of its own.
- Why: a note the light view can't draw (a nested list, a table that was
  edited) stays an editor while it is idle. Its right-click put a hidden caret
  in the note, and the box menu never opened (decisions 0168, 0173).

## 17. Ctrl+Home and Ctrl+End move the caret

- Files: `home_command.dart`, `end_command.dart`, `arrow_up_command.dart`,
  `arrow_down_command.dart`, `editor_scroll_controller.dart`.
- What: outside macOS Ctrl+Home and Ctrl+End do what Ctrl+Up and Ctrl+Down do:
  the caret goes to the start or end of the document (into the first cell of a
  table), and with Shift the selection is extended to there. Where the editor
  does not scroll itself (a note on the canvas) the jump to the top or bottom
  does nothing, as `jumpTo` already did.
- Why: they only scrolled, so what was typed next landed at the old place, and
  Ctrl+Up and Ctrl+Down threw in a note.

## 18. The plain paste can be called from outside

- File: `paste_command.dart`.
- What: the extension with `pastePlainText` has a name, `EditorPasteText`.
- Why: the note has its own paste (blocks copied in Noted, HTML, cells) and
  falls back to this one for plain text, with one Undo for either.

## 19. Deleting a selection over the end of a table clears its cells

- File: `selection_commands.dart`.
- What: a cell between the first and the last line of the selection loses all of
  its text.
- Why: it lost as many letters as are selected of the last line, or the deletion
  threw and nothing was deleted or pasted.

## 20. A caret set without a tap doesn't wait forever

- Files: `lib/src/editor_state.dart` (`updateSelectionWithReason`),
  `lib/src/editor/editor_component/service/ime/delta_input_on_non_text_update_impl.dart`.
- What: the future of `updateSelectionWithReason` completes at once for each
  reason but `uiEvent`, which still waits for the next frame. A caret an Android
  keyboard moves isn't waited for.
- Why: for those reasons it never completed, so nothing ran after a caret the
  engine moved on Linux and macOS, and the line wasn't sent back to the engine.
- Tests: `packages/boxes/note/test/note_late_keys_test.dart` and
  `note_typing_fuzz_test.dart` (seed 3459).

## 21. Scrolling to the caret can't go on for ever

- File: `lib/src/flutter/scrollable_helpers.dart` (`EdgeDraggingAutoScroller`).
- What: a scroll without a duration ends when it would turn around.
- Why: the target is 220 pixels high. In a lower box whose text is longer it was
  over both ends, so the view went up and down by turns with no frame between:
  the app froze (on phones, 250 ms after the caret moved).
- Test: `packages/boxes/note/test/auto_scroll_test.dart`.

## 22. The work of a table grows with its cells

- Files: `lib/src/core/document/node.dart` and, in
  `lib/src/editor/block_component/table_block_component/`, `util.dart`,
  `table_node.dart`, `table_col.dart`, `table_block_component.dart`,
  `table_action_handler.dart` and `table_cell_block_component.dart`.
- What: `TableNode` and the builder's `validate` find the cells in one pass
  (`cellNodesByPosition`), and `getCellNode` looks where the cell is stored
  before it searches. A node remembers its place among its siblings, so `path`
  doesn't search either. `TableNode.measureRows` measures the rows that wait
  for it once a frame, in one transaction, where each cell measured its row in
  a transaction of its own. `TableActionHandler.transform` is a function,
  called only while the handle is seen.
- Why: each cell searched all cells (when the table was checked, built,
  measured and asked for its path) and each row that was measured committed
  the whole document. Adding an imported table of 100 by 20 cells took seconds.

## 23. Lines pasted into a list item

- File: `lib/src/editor/editor_component/service/shortcuts/command/copy_paste_extension.dart`
  (`pasteMultiLineNodes`).
- What: the line's sub-items are copied under the last pasted line, and the
  caret is after what was pasted. The first line pasted into a line with text
  keeps what that line is (a bullet, a ticked box, a heading).
- Why: they were moved out of the line before its deletion was recorded, so Undo
  brought the line back without them: the text was gone. The caret went into the
  last sub-item.
- Test: `packages/boxes/note/test/note_paste_test.dart`.

## 24. The caret's place is told to the platform on request

- Files: `lib/src/editor/editor_component/service/keyboard_service.dart` and
  `keyboard_service_widget.dart` (`updateCaretPosition`).
- What: the keyboard service can be asked to send the caret's place again.
- Why: it is sent when the selection changes. Noted's page then pans to show the
  caret, and the window of an input method stayed where the line had been.
- Test: `packages/boxes/note/test/note_page_follow_test.dart`.

## 25. An editor that goes tells its `/` menu nothing

- Files: `desktop_selection_service.dart`, `mobile_selection_service.dart`
  (`dispose`).
- What: the selection service clears what it drew without changing
  `currentSelection`, which is disposed there anyway.
- Why: an open `/` menu listens to it and asked the services of the editor that
  was going: a type error when an encrypted box locked under the menu.
- Test: "released after lock all: slash menu open" in
  `packages/boxes/encrypted/test/editor_released_test.dart`, now that an unlocked
  box has its caret.

## 26. Ctrl+Shift+Left selects the word, not the space before the caret

- File: `lib/src/editor/editor_component/service/shortcuts/command/arrow_left_command.dart`.
- What: it passes the spaces before the caret and goes to the start of the word,
  as Ctrl+Left and Ctrl+Backspace do.
- Why: the text's word boundaries make a space a word of its own, so every second
  press took only the space.
- Test: `packages/boxes/note/test/note_word_keys_test.dart`.

## 27. Two leftovers of typing over a selection

- Files, in `lib/src/editor/editor_component/service/ime/`:
  `non_delta_input_service.dart` (`_overMark`) and
  `delta_input_on_non_text_update_impl.dart`.
- What: a paste over the keyboard's Select all that begins with all of the line
  is a paste. On iOS a selected letter that is typed again ends the selection.
- Why: the tab at the start of the paste was taken for the marker of the line
  and went; the letter typed next replaced the selected one again.
- Test: `packages/boxes/note/test/note_late_keys_test.dart`.

## 28. After a deletion the caret is in a line of text

- Files: `lib/src/editor/command/selection_commands.dart` (`deleteSelection`,
  `_deleteFromBlock`) and, in `lib/src/editor/editor_component/service/`,
  `keyboard_service_widget.dart` (`_getCurrentTextEditingValue`),
  `shortcuts/character/insert_newline.dart` and `slash_command.dart`; and
  `lib/src/service/internal_key_event_handlers/copy_paste_handler.dart` (Cut).
- What: a selection that starts at a block without text (a divider, equation,
  image or table) leaves the caret at the start of the first line that is left
  of it, else of the line that comes in its place, else of an empty line, added
  in the same undo step. Table cells stay, each with a line. What the selection
  leaves out stays too: a table it ends in, and the rest of a line; and what it
  holds goes, also when it ends at such a block. The platform is told where it
  starts and ends in the text, and Enter and `/` go where the caret is.
- Why: the offset in the divider was used in the text ("X" typed over the
  divider and "hello " of "hello world" gave "wXorld"); into or out of a cell
  the deletion threw and nothing happened; and with no line left what was typed
  next was lost or went below an image.
- Tests: `note_block_selected_test.dart` and `note_delete_selection_test.dart`
  in `packages/boxes/note/test/`.

## 29. Nested lines after the selection stay

- File: `lib/src/editor/command/selection_commands.dart` (`deleteSelection`).
- What: when the last line of a selection is merged into the first, or the
  selection ends at a nested block without text, the nested lines after the
  selection go under the line that is left, in their order and with their own
  nesting: those of the last line, as before, and now also those after it and
  after the lines it is in. They are copies. Under a block that takes no nested
  lines (a heading) they come after it, unless it holds the last line itself.
- Why: list `a`, and `b` with `c` and `d` nested; from the middle of `a` to the
  middle of `c`, Delete took `d` too, which nobody selected.
- Tests: `note_delete_selection_test.dart` in `packages/boxes/note/test/`.

## 30. A `/` in an address is text

- File: `lib/src/editor/editor_component/service/shortcuts/character/slash_command.dart`.
- What: the `/` menu doesn't open in an address (after `:`, or later in it) or in
  the target of a typed link (after `](`). Everywhere else it does, as before.
- Why: `http://` opened it. The open menu types the keys that come next into the
  note itself: before letters still on their way through the platform's text
  input ("link qicuk brown"), and without the shortcuts, so a typed
  `[text](url)` wasn't made a link.
- Left: typed very fast, what follows a `/` that does open the menu (also in
  "and/or") can still be swapped.
- Test: `note_slash_in_text_test.dart` in `packages/boxes/note/test/`.

## 31. Typed text that waits for the debounce can be applied or dropped

- Files: `lib/src/editor/editor_component/service/ime/non_delta_input_service.dart`,
  `lib/src/editor/editor_component/service/ime/text_input_service.dart`,
  `lib/src/editor/editor_component/service/keyboard_service.dart`,
  `lib/src/editor/editor_component/service/keyboard_service_widget.dart`.
- What: on iOS and Android typed text waits 10 ms in the queue of 10.
  `AppFlowyKeyboardService.applyWaitingInput` applies it before it
  returns (character shortcuts and interceptors don't run on it), as patch 32
  puts it in. An update back to the text the editor has
  drops what waits; so do `EditorState.dispose` and the keyboard widget's
  `dispose`, which also takes its listener off the editor state. Dropped while
  the keyboard is attached, the line is sent to it again.
  `AppFlowyKeyboardService.dropInput` drops it and closes the connection to the
  keyboard while the editor is still in the tree. Each service has its own timer
  (upstream's static one let one editor cancel another's text). A test's
  `debugDefaultTargetPlatformOverride` turns the wait on.
- Why: an encrypted box that closes within those 10 ms must seal the text while
  it still has its key, and nothing may hold it afterwards (invariant 3,
  decisions 0295 and 0322).

## 32. Typed text that waits goes in where typing would put it

- Files: `lib/src/editor/editor_component/service/ime/typed_text.dart` (new),
  `lib/src/editor/editor_component/service/keyboard_service_widget.dart`,
  `lib/src/editor/command/selection_commands.dart`.
- What: `EditorState.putTyped` puts text in at the selection it was typed at and
  has changed the document when it returns: over all of a selection of several
  blocks, on a new line below a selected block without text, Enter as a new line
  (not in a table cell). `_applyPendingEdit` (the caret goes elsewhere, patch
  10) and `applyWaitingInput` (an editor that closes, patch 31) both use it. A
  tap's selection is one in the text as it was, so it is known before the text
  goes in, and moves along with it. The transactions of `deleteSelection`,
  `insertLineAfterSelectedBlock` and `insertLineAtCaretIfNone` are made by
  functions that take the selection, which `putTyped` uses too.
- Why: the two had paths of their own. What was typed over several blocks and
  then left went in at the selection's start and deleted nothing, what was typed
  on a selected block without text was lost, and an Enter sealed as a line break
  inside a paragraph.
- Tests: `packages/boxes/note/test/note_late_keys_test.dart`,
  `packages/boxes/encrypted/test/focus_hidden_test.dart`.

## 33. A cut deletes only what the clipboard took

- Files: `lib/src/infra/clipboard.dart`,
  `lib/src/service/internal_key_event_handlers/copy_paste_handler.dart`.
- What: `AppFlowyClipboard.put` says whether the clipboard has the text whole
  (`holdsWhole`). `handleCut` waits for it, and deletes only if the selection and
  its text are still the same. A selection with a block without text in it is
  refused; a caret's cut copies the blocks inside its block too.
- Why: an image alone, nested list items, and a selection cut while another
  program held the clipboard were deleted without being copied.
- Tests: `packages/boxes/note/test/note_copy_paste_test.dart`.
