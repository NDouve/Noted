# Noted

Noted's look is **quiet chrome, content first**. The canvas belongs to the user's notes, ink and tables; everything around it (sidebar, toolbar, menus, box frames) stays neutral and recedes.

## Principles

1. **Neutral first, one accent.** The chrome is neutral, with a slight blue-green tint. `accent` is the only brand hue, and it means one thing: *this is selected or active* (the active tool, the active page, a selected box, a focus ring, a link).
2. **Colour only for meaning.** `conflict` (amber) is for sync conflicts and for read-only and recovery banners. `error` (red) is for errors and for the sync-issue chips and icon (0120). `success` (green) marks what finished well. Binder colours identify binders. Ink colours are the user's. Nothing is coloured for decoration.
3. **Borders lead.** Boxes sit on the canvas with a hairline (`border-box`) and `radius-lg`; a quiet shadow (`shadow-box`) lifts an idle box, and drawings and pictures have none. Selection adds a 2px `accent` border plus `shadow-selected`. `shadow-popover` is for things that float (menus, dialogs, tooltips).
4. **Both themes are first-class.** The dark theme is named Precision (its id stays `dark`). Every token has a light and a dark value, and every pairing in this book passes WCAG AA in both. Default ink (`ink-default`) flips with the theme; picked ink colours (`ink-*`) never do. Binder colours keep their stored value and show a lifted shade in dark.
5. **Dense but touchable.** Desktop controls are `control` (36px); on touch devices every control grows to `touch-target` (44px), tree rows too; menu rows to 40px.

## Colour roles

| Role | Token | Use |
|---|---|---|
| Chrome | `bg-app`, `bg-sidebar` | Title and menu bars, window behind sidebar and toolbar |
| Canvas | `bg-canvas` | The page; page backgrounds draw on it |
| Surfaces | `surface`, `surface-hover`, `surface-panel` | Boxes, toolbar, menus, dialogs; hover fills (on `bg-app`, `surface`); the Details panel |
| Lines | `border`, `border-box`, `outline-control` | Hairlines; `border-box` is the idle box frame; `outline-control` (3:1) bounds a control that identifies itself |
| Overlay and brand | `overlay-scrim`, `brand-blue-start`, `brand-blue-end`, `menu-shadow-color` | Scrim behind the Details overlay; the N mark gradient (decorative); the popover shadow colour |
| Text | `text`, `text-muted`, `text-disabled` | Primary, secondary, inactive only |
| Selection | `accent`, `accent-soft`, `on-accent` | Active/selected states, focus, links |
| Conflict | `conflict`, `conflict-soft`, `on-conflict` | Sync conflicts, read-only and recovery banners |
| Error | `error` | Formula errors, failed saves, destructive actions |
| Success | `success` | A done flow item |
| Ink | `ink-default`, `ink-blue`, `ink-orange`, `ink-green`, `ink-purple` | Pen swatches |
| Binders | `binder-green`, `binder-orange`, `binder-blue`, `binder-purple`, `binder-teal` | Binder band, spine and icon |
| Paper | `paper-line`, `paper-line-strong`, `paper-dot`, `paper-margin` | Page backgrounds (decoration, below text contrast on purpose); `paper-line-strong` is unused |

Do: put `accent` text on `accent-soft` for the active row. Don't: use `accent` for headings or decoration, or `conflict` for other warnings.

## Typography

One family, **Inter**, falling back to Segoe UI and the system sans. Equations render in KaTeX's own fonts (`math`). Use the styles, not ad-hoc sizes: `page-title` 26/32 bold, `box-title` 16/22 semibold, `body` 14/22, `body-strong`, `small` 12/16, `label` 12/16 semibold, `numeric` 13/18 with tabular figures for table cells and the zoom readout.

Inter is bundled under the SIL Open Font License 1.1, with its licence file (`app/assets/fonts/Inter/OFL.txt`; 0072).

## Spacing, radius, size

A 4px base: `space-1` 4, `space-2` 8, `space-3` 12, `space-4` 16, `space-6` 24, `space-8` 32. Radii: `radius-sm` 4 (cells, chips), `radius-md` 6 (buttons, rows, menu items), `radius-lg` 8 (boxes, menus, dialogs), `radius-full` (badges, swatches). Sizes: `toolbar-height` 52, `control` 36, `touch-target` 44, `focus-ring` 2, `row` 32, `icon` 18, `handle` 8, `sidebar-width` 264 (resizable `sidebar-width-min` 240 to `sidebar-width-max` 320), `paper-pitch` 20, `title-bar-height` 40, `menu-bar-height` 36, `details-width` 288, `details-header-height` 48, `details-breakpoint` 1120, `context-ring-radius` 118, `status-height` 34.

## Iconography

Line icons, 2px stroke, rounded caps and joins, drawn at `icon` (18px) inside a `control` (36px) button, coloured `text` (or `accent` when active). Use the rounded set of Flutter's Material icons (`Icons.*_rounded`). Every icon-only button has a tooltip showing its label and shortcut, for example "Pen (P)".

## Page backgrounds

Each page draws one background on `bg-canvas`: Plain (default), Dots, Graph or Ruled. See PageBackground.

## Mapping to Flutter

Build one `ThemeData` per theme from these tokens. `ColorScheme`: `primary` = `accent`, `onPrimary` = `on-accent`, `primaryContainer` = `accent-soft`, `onPrimaryContainer` = `accent`, `surface` = `surface`, `onSurface` = `text`, `onSurfaceVariant` = `text-muted`, `outline` = `border`, `outlineVariant` = `border-box`, `error` = `error`, `surfaceContainerLowest` = `bg-canvas`, `surfaceContainerLow` = `bg-app`, `surfaceContainerHighest` = `surface-hover`. Put the tokens with no Material slot (`bg-sidebar`, `surface-hover`, `outline-control`, `overlay-scrim`, `brand-blue-*`, `menu-shadow-color`, `surface-panel`, `success`, `conflict*`, `ink-*`, `binder-*`, `paper-*`, `text-disabled`) in a `ThemeExtension` called `NotedColors`. Spacing, radius and size tokens go in a `NotedMetrics` extension. The snackbar is inverted: background = `text` (`inverseSurface`), message and close icon = `surface`, and the action label (`actionTextColor`) = the `accent` of the other theme (dark's accent in light, light's in dark), because this theme's own accent fails 4.5:1 on that background. Widgets read tokens only, never hex values. An export is drawn in the paper theme (`notedPaperThemeData`): light, with its main grounds white (the page, boxes, menus, dialogs, buttons). The secondary fills keep their light colours, because they show structure: `surface-hover` (a flow timeline's axis, a sheet's header row), `bg-app` (a sheet's row and column headings and tabs) and the soft fills (`accent-soft`, `conflict-soft`).

## Components

TitleBar, MenuBar, Toolbar, SidebarRow, BoxFrame, DetailsPanel, StatusStrip, Menu, Button and PageBackground: each has guidelines and a live preview in this system.

### Folder wait note

A small note centred at the top of the window, over the page (nothing moves), with a spinner and "Waiting for the folder…". Shown only while New page, Undo or a move has waited more than 3 seconds for a stalled folder, and gone when the wait ends. It is not a snackbar, takes no input and has no live preview. Tokens: `surface` fill, `border` hairline, `radius-md`, `small` text in `text-muted`, `space-3` by `space-1` padding.
