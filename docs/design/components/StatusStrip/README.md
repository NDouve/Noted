# StatusStrip

The strip under the canvas: a save trouble, else why the page is read-only, else empty. There is no "saved" state.

- `status-height` (34px), `surface`, top hairline `border`, side padding `space-4`.
- One line of `small` `text-muted`, left-aligned, ellipsized: "Couldn't save this page", "Changes exist only on screen", "Kept changes haven't been saved to this page" or "Read-only: …".
- Not interactive: no hover, focus or keyboard.
- 200% text: the line fits; the strip stays 34px.
- Not shown on phones or tablets, in a window narrower than 720px (the bands above the page say the same) or in Focus view. The Details overlay leaves it uncovered.
