# SidebarRow

The page tree: group labels, binder headers, and page and divider rows. Spec: the sidebar redesign (2026-12-08). Width: `sidebar-width` 264, resizable from `sidebar-width-min` 240 to `sidebar-width-max` 320; a stored width outside the range is clamped.

- **Group labels** (Pages, Binders): 11/16 bold, uppercase, +0.7 tracking, `text-muted`, from x16. Pages is at least 24 high and keeps its action strip; Binders 22. A 1px rule (inset 8, 8 before, 7 after) separates them.
- **Binder header**: a band at least 30px high (radius 4, inset 8) tinted from the stored binder colour, joined to a 2px spine at x8 that runs to the bottom of the binder's last visible row. Chevron (14px, 24px target), binder icon in the accent, title 13/18 bold in the stored case, a slot for the steward's inbox badge, and the menu, shown at rest.
- **Page and divider rows**: at least 26px, 13/18 regular in the stored case, no idle fill and no page glyph. Top-level titles start at x44; each level adds 16. A divider has a disclosure in its own slot and a 1px guide under it down to its last child. Visual depth is capped at `max(0, floor((width - 192) / 16))` (3, 4, 8 at 240, 264, 320): rows below it keep their true depth in the tooltip path and the announced level, and draw no extra guide.
- **Menu slot**: 24px on every row, reserved when hidden. Binder menus show at rest; page menus on hover, keyboard focus or selection, and always on touch. Right-click, Shift+F10 and the Menu key open it regardless.
- **States**: selected = current-page fill, `text` at weight 600 and a 2px accent mark; hover = `surface-hover` (binder: hover band), never over the current-page fill; keyboard focus = 2px inset `accent` ring (the mark steps in 3px when also selected); a collapsed ancestor of the open page shows a 2×12px accent mark before its menu slot; a drop target fills `accent-soft`.
- **Colours** (`sidebar_palette.dart`): surface `bg-sidebar` (S), ink `text` (T), guide and rule `border`. For a binder colour B: band, hover band and current fill are `mix(S, B, 8|12|18)` (light) or `12|18|26` (dark); the accent is `mix(T, B, 68|80)`, with less B until it has 3:1 on the surface, hover band and current fill; the spine is `mix(S, accent, 72)`. A standalone page uses `accent` as B.
- **Keyboard**: the tree is one tab stop. Up and Down walk the visible rows, Home and End go to the first and last, Right opens a binder or divider or enters its first child, Left closes it or goes to the parent, Enter opens a page or toggles a binder. Moving never changes the open page. A focused row that gets hidden hands the focus to its collapsed ancestor.
- **Titles**: one line, ellipsized, the full title in a tooltip.
- **200% text**: rows and bands grow with the text.
- **Touch**: rows and menu targets are at least `touch-target`; the chevron target is 24 wide, `touch-target` high.
- **Narrow window**: the tree is a drawer, `sidebar-width` wide.
- Conflict: an 8px `conflict` dot before the menu slot, labelled "Has a conflict".
- An unavailable folder or binder ("On another device", "Binder file can't be read") has the earlier group header: `label` title, `small` status line, `text-disabled`. Its pages are greyed: those of a folder that is away don't open, those of an unreadable binder file open read-only.
- "Can't open" rows have the earlier look (`row` high, 40px on touch; `radius-md`; `body` in `text-disabled`) and don't open.
