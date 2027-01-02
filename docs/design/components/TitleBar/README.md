# TitleBar

Noted's own Windows title bar, in place of the system one: the N mark, "Noted" and the caption buttons.

- Height `title-bar-height` (40px), `bg-app`, bottom hairline `border`.
- Mark at x16; "Noted" at x38, Segoe UI (else Inter) 14/20 semibold, `text`.
- Minimise, Maximise or Restore, Close: 46×40, a 10px Windows glyph in `text`.
- Inactive window: word and glyphs `text-muted`, mark at 60%.
- Hover: `text` at 8%; pressed: 12%. Close: Windows' own red with a white glyph.
- No focus state and no keyboard stops: Alt+F4 and Alt+Space are Windows'. Drag, double-click and the window menu are Windows' too.
- 200% text: the word and glyphs grow (at most 2×); the bar stays 40px.
- Dialogs and the drawer lay out below it. A press on it closes menus, the drawer and the Details overlay; dialogs stay.
- Windows only; the same at every window width.
