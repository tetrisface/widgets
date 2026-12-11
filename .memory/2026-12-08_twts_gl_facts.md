# Time Weighted Team Stats: GL rewrite facts

- Why: RmlUi is disabled in BAR for now (performance), so TWTS draws with plain GL display lists. Layers A
  (stats engine) and B (data collection) are unchanged; only the UI layer was replaced.
- Features are deliberately unchanged (user: "carefully crafted"); only the look and the controls changed.
  Config keys, saved position and size, and the widget name are the same, so it replaces the RmlUi version.
- Controls: hover dropdowns replaced the cycling title-bar buttons (user found cycling opaque). Each
  option has a one-line hint. Window sizes that leave fewer than two windows are not offered.
- Look chosen 2026-12-08 from browser mockups: B's glass panel with C's colours. Team-colour wash
  behind each row, aqua `#4df0c8` for everything active, dropdowns on the header row, edge to edge, no
  separator lines in the graph, text outline like BAR's own, slight corners, no value bar in the sorted
  column, bands lighter at their top edge, and no bottom strip (the resize grip sits over the last row).
- Narrow panels: when the dropdowns do not fit, they fold into a sliders button whose menu shows
  every dropdown as a row of chips (short labels, hint as a BAR tooltip). Table toggle is a grid icon.
- Curves dropdown: Sharp (straight), Curved (default), Smooth and Smoother (binomial average over 3
  and 5 windows before the curve). Linear, so stacks still sum; the tooltip keeps raw window values.
- Scale: design pixels at a 1440 px tall view times `ui_scale`, times each area's Ctrl+wheel font scale.
- Code: `BAR-Widgets/Widgets/community/gui_time_weighted_team_stats/` (moved out of the community-widgets
  submodule so hub updates need no approval of the other widgets) with `include/` modules theme,
  controls, layout, graph_model (pure, tested in `tests/gui_time_weighted_team_stats_test.lua`), paint,
  render (GL). `make links` links hub widgets whose manifest author is tetrisface into `Widgets/`.
- Draw order: BAR draws lower layers last (on top). TWTS is layer 200, so guishader's screen-blur pass
  (layer -990000) runs after it and blurs any registered screen rect over the panel.
- Performance: panel, graph, menu and tooltip are display lists rebuilt only on change. A mock-Spring
  harness measured 0 kB/frame idle, on a row, on the graph and with a menu open.
- Preview without BAR: run the widget against a recording mock of `gl` and font objects, then replay the
  calls on a canvas with BAR's fonts (glyph widths measured in headless Chrome). It caught a real
  usability bug (the menu closed when the cursor moved diagonally towards a far option).
