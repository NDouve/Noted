# PageBackground

The pattern a page draws on `bg-canvas`: Plain, Dots, Graph or Ruled, chosen per page and kept in templates.

- Plain: `bg-canvas` only (the default).
- Dots: 1.5px dots in `paper-dot` at `paper-pitch`.
- Graph (graph paper): a square grid of 1px `paper-line` lines at `paper-pitch`.
- Ruled: horizontal 1px `paper-line` rules at `paper-pitch`, plus a 1px `paper-margin` rule at page x = 64.
- Anchored to the page origin: pitch and margin position scale and pan with the page; line and dot sizes don't.
- Zoomed out, every 2nd, 4th, … line or dot is kept: lines at least 8px apart, dots 12px.
- Decoration only: it's left out of box snapshots, AI-facing output and the text snapshot. A framed box's `surface` fill covers it.
