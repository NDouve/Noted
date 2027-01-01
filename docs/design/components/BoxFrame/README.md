# BoxFrame

The frame the canvas draws around every box. A box type chooses framed (the default) or frameless until selected (drawings, pictures). Padding inside is the box type's own.

- Idle: `surface` fill, 1px `border-box`, `radius-lg`, `shadow-box`.
- Selected or editing: 2px `accent` border, `shadow-selected` over `shadow-box`, and resize handles: `handle` (8px) squares, `surface` with a 1px `accent` border, on the left, right and bottom edges and the bottom corners. A member of a multi-selection has no handles.
- Grip: a 24×4 pill in the 14px strip above the box, on hover (`text-muted`), selection or editing (`accent`). Drag it to move.
- Keyboard: the strip above a box takes focus (2px `accent` outline, `radius-sm`); Ctrl+Shift+Space (Cmd+Shift on macOS) adds the box to the selection or removes it.
- Frameless: no fill, border or shadow while idle; selected, a 2px dashed `accent` outline (dash 6, gap 4) with the same handles.
- Conflict: 2px `conflict` border and a `! Conflict` chip.
- Landed (on top of another box): 3px `error` border and a `! Landed` chip.
- Keyboard focus on a chip or on the page's issue icon: a `focus-ring` gap in `surface`, then a `focus-ring` wide `accent` ring, outside the red. It takes no room.
- Chip: `error` fill, `onError` (`on-accent`) text, `radius-full`, padding `space-2` at the sides, `small` semibold, 20px high, centred on the top edge, `space-2` from the right. It opens that box's issue. None on a read-only page.
- Label tag: DIGEST, SOURCE or SNAPSHOT; a sealed box without a label shows SNAPSHOT; " · changed after sealing" is added when it was. `surface`, 1px `border-box`, `radius-sm`, padding `space-1` at the sides, `small` semibold `text-muted`, 20px high, on the chip's line, `space-2` from the left. It takes no pointer.
- 200% text: chip and tag text and height grow (at most 2×), centred on the same line.
- Find on page: `accent` frame, 3px on the box with the current match, 1.5px at 55% on the others.
- Highlight (the pick list points at a box): the rest of the canvas dims with `bg-canvas` at 60% and the box gets a 2px `accent` outline above everything.
- Covered selection: a selected box that another box overlaps keeps an `accent` outline drawn on top (1px; 2px for a multi-selection member).
- Read-only page: no grip or handles. A banner across the top of the canvas, not in the box, says why: `conflict-soft`, lock icon, `small` text, "Edits are paused." in semibold.
- Focus view: the box fills the area with no grip, handles, border or shadow (conflict and landed frames stay); chip and tag sit in a 48px band above the content.
- Touch: the same frame; a hold on a box opens the pick list (Menu).
