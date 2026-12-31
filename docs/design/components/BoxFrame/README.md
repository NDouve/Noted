# BoxFrame

The frame every box type draws on the canvas: idle, selected, conflicted and read-only.

- Idle: `surface` fill, 1px `border-box`, `radius-lg`, padding `space-4` × 14px, `shadow-box`.
- Selected: 2px `accent` border plus the 3px `shadow-selected` halo, over `shadow-box`. Resize handles are `handle` (8px) squares, `surface` fill with a 1px `accent` border, on the left, right and bottom edges and the bottom corners (same handles for every box type, 0039).
- Drawing box: no fill and no frame while idle. It never has a shadow. When selected it shows a 2px dashed `accent` outline (dash 6, gap 4) with the same handles.
- Conflict: 2px `conflict` border with a `! Conflict` chip (`radius-full`, `error` fill, `onError` text, `small` semibold) overlapping the top edge at the right.
- Landed: 3px `error` border with a `! Landed` chip, the same way (0120).
- Read-only (folder missing, damaged binder): a `conflict-soft` banner across the top inside the frame, `small` text, saying why and that edits are paused.
- Highlight (the pick list points at a box): everything outside the box dims with `bg-canvas` at 60% and the box gets a 2px `accent` outline on top, drawn above every other box so a buried box shows through.
- Covered selection: a selected box that another box overlaps keeps its `accent` outline drawn above the boxes on top of it, so the selection stays visible.
- Box headings use `box-title`; body text uses `body`.
