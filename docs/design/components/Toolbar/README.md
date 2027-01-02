# Toolbar

The fixed bar above the canvas (on desktop, above Details too), built only from registry commands.

- Height `toolbar-height` (52px), `surface`, bottom hairline `border`, side padding `space-4`, gap `space-1`.
- Command buttons are `control` (36px) squares, `radius-md`, `icon` (18px) in `text`. Hover fills `surface-hover`. A checked command (the current tool) fills `accent-soft` with `accent`, and is announced as toggled.
- Groups are separated by a 1×24px `border` rule with `space-2` either side.
- Ink swatches are 28px discs; the selected one has a 2px `accent` ring. They are always enabled; choosing one selects the Pen (0075).
- Commands with a text (Table, Code block, Fit all) are ghost buttons with a `body` label. A command with choices (page background) opens a dropdown.
- The zoom readout is an outlined `numeric` button that resets to 100%.
- Disabled: `text-disabled`.
- Every button has a tooltip: label plus shortcut ("Pen (P)").
- The bar never takes keyboard focus, so the editor keeps its caret.
- Commands that don't fit go, by group, into a More menu at the end.
- Touch: buttons grow to `touch-target` and the bar wraps; a narrow window overflows into More instead.
- Read-only page: only the commands that work there.

## Layouts

Two built-in layouts, chosen in Settings → Toolbar.

- **Tabs:** a row of tabs (`control` + `space-1`, 40px) above the 52px bar. Tabs are ghost buttons with a `body` label; the chosen tab has `bodyStrong` in `accent` with a 2px `accent` underline. Undo and Redo sit left of the tabs, Search at the right end of the row. The bar shows the chosen tab's commands.
- **Contextual:** one 52px bar. The left and right ends are fixed; between them a section filled with `surface-hover` (`radius-md`) swaps with the context: ink colours and widths, text, sheet, plan or insert tools.
- Commands that don't exist yet show as disabled placeholders whose tooltip ends in "(coming later)".

## Compact bar (narrower than 800px)

The bar's own width counts (`compactToolbarWidth`), so the fixed ends aren't shrunk below legible size.

- **Tabs:** the tabs take the whole row, with `space-2` side padding in place of `space-3`. Undo, Redo and Search join the commands of the bar below, around the chosen tab's.
- **Contextual:** one row that overflows into More: left end, section, right end. The section keeps its `surface-hover` fill.
