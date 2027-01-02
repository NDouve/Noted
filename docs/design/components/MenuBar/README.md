# MenuBar

File, Edit, View and Help, built from the commands (0067), with the Details toggle at the right. Desktop only.

- At least `menu-bar-height` (36px), `bg-app`, bottom hairline `border`.
- Starts with the N mark and "Noted"; on Windows the TitleBar has them.
- Menu names: ghost buttons, `body`, at least 28px high, padding `space-2`, `radius-md`. Hover, focus or press: `surface`. With a menu open, pointing at another name opens it.
- Details: `surface`, or `accent-soft` while Details is open; 1px `outline-control`; hover `surface-hover`; `space-4` from the right.
- Menus: as Menu, with submenus and a check column; shortcuts in `small` `text-muted`, `text-disabled` when unavailable, `error` for destructive items.
- Keyboard focus: a 2px `accent` outline inside the control. F10 or a lone Alt enters the bar, Alt+F, E, V or H opens a menu (not on macOS). Left and Right move between menus, Down and Up open one, Escape closes one level and then returns to where the focus was.
- A pointer press takes no focus, so a note keeps its caret.
- 200% text: the bar grows with its text (52px).
- Narrow window: below 600px only the mark, and no Details toggle (View > Details).
- Touch: menu items are 40px high.
