# Button

Primary, secondary, ghost and destructive buttons for dialogs, the conflict view and covers.

- At least `control` high (36px; `touch-target` on touch), `radius-md`, padding 0 14px, `body` semibold. It grows with large text.
- Primary: `accent` fill, `on-accent` text. One per dialog, for the action that proceeds ("Keep this version", "Create"); Cancel is the filled button on a question that guards opening a file or link (0134, 0135).
- Secondary: `surface` fill, 1px `border`, `text`.
- Ghost: no fill or border. Toolbar text commands use this.
- Destructive: `error` text on a secondary button; confirm before acting.
- Hover, pressed: `surface-hover` (primary: `on-accent` at 12%).
- Focus: a 2px `accent` border.
- Disabled: `text-disabled`, no hover; a primary button's fill becomes `surface-hover`.
