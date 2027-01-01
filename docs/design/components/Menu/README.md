# Menu

Popup menus, the table row and column handle menu, toolbar dropdowns, context menus and the pick list. The note editor's / menu is the editor's own. Menu bar menus: MenuBar.

- Container: `surface`, 1px `border`, `radius-lg`, popover shadow, padding `space-1`, min width 220px.
- Item: at least `row` high (40px on touch), `radius-md`, padding `space-1` × 10px, `body` in `text`; hover or keyboard focus fills `surface-hover`. Optional icon or check mark before it; a shortcut right-aligned in `small` `text-muted`.
- Separator: 1px `border` with `space-1` margins. Heading: `small` `text-muted`.
- Disabled: `text-disabled`, no hover.
- Destructive (Delete page, Delete row): label in `error`.
- Pick list (boxes under a point): the same container, up to 360px wide, at the press point and inside the canvas. A row is `<Type> · <first words>` (up to 60 characters; an encrypted box shows its type only) with Bring to front, Send to back and More ("Actions for this box"), which opens that box's context menu; unavailable ones are `text-disabled`. The row under the pointer or keyboard fills `surface-hover` and the canvas highlights its box (BoxFrame).

## Context menu

Right click, Shift+F10 or the Menu key; on touch, a hold on a box opens the pick list, whose More opens this menu.

- 248px wide, `surface`, 1px `border`, `radius-lg`, `shadow-popover`, flipped left or up to stay 8px inside the canvas, scrolling when too tall. Rows show the label only.
- Hover or focus: `accent-soft` with bold `accent` text, plus a 2px `accent` outline from the keyboard.
- Keys: Up, Down, Home, End and Tab move, Enter or Space runs, Escape closes.
- Box: while it is edited or in Focus view, its type's own commands (Sheet, Plan); Bring to front, Bring forward, Send backward, Send to back; layout commands on a managed page; Pick overlapping box…; Focus view; the labels; the app's commands for that box (replacing text you wrote, Previous versions…); Delete box (`error`). A disallowed box: Delete box only.
- Canvas: Select and type, Pen, Eraser | Insert image, Insert file, Paste | Find on page, Fit all.
- Read-only page: Find on page and Fit all; on a box also Focus view and Previous versions….

## Radial context menu

Opt-in, mouse only: six slots clockwise from the top at `context-ring-radius` (118px) around a 68×36 Cancel button, which takes the first focus.

- Slot: 132×32 (40px target), `surface`, 1px `outline-control`, `radius-md`, `label` text left-aligned at 10px. One line: a long label, and large text, ends in an ellipsis.
- Box: Bring to front, Bring forward, Send backward, Send to back, Pick overlapping box…, More…. Canvas: Select and type, Pen, Insert image, Paste, Find on page, More…. More opens the list, the only place with Delete.
- Unavailable: dimmed in place; unregistered: blank. Hover or focus: `accent-soft` with `accent` text, plus a 2px `accent` outline from the keyboard.
- The list opens instead for a disallowed box, a read-only page, or a canvas too small for the 380×284 ring (8px margin).
- Fades and scales in over 120ms; not with reduced motion.
