# DetailsPanel

What applies to the page, or to the box selected or being edited. Every control is a command. Desktop only.

- `details-width` (288px), `surface-panel`, left hairline `border`.
- Header: `details-header-height` (48px), bottom hairline, `box-title` on one line, a 36px Close button (`text-muted`).
- Body: padding `space-4`, scrolls. Section labels: `label`, uppercase, `text-muted`.
- Action buttons: 32px in a 36px row, `surface`, 1px `outline-control`, `body` semibold. Disabled: `border` and `text-disabled`.
- Page background: a dropdown, `accent-soft` with `accent` text, opening a Menu.
- Delete box: `error` text, no border.
- Hover, pressed: `surface-hover` on buttons; `surface` on Close and Delete box. Focus: 2px `accent`.

| State | Title | Content |
|---|---|---|
| Page | Page | page title (two lines) and binder; Page background; Page settings…, Fit all |
| One box | its type | Arrange (two buttons per row); Delete box |
| Several | N boxes selected | their types; Clear selection |
| Disallowed box | Box | Delete box |
| Read-only page | Page | title; a `conflict-soft` card (`radius-md`, padding `space-3`) with the reason; Find on page, Fit all |

While any box is being edited, Arrange and Delete box are disabled.

- Keyboard: Tab reaches every control. A pointer press takes no focus.
- From `details-breakpoint` (1120px) it is docked beside the canvas, shown until closed. Narrower, it overlays the canvas with `overlay-scrim`, takes the focus (Close first) and keeps Tab inside; Escape, the scrim or Close closes it and returns the focus.
- Hidden in Focus view.
