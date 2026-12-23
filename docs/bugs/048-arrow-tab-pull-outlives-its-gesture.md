# BUG-048: The arrow tab vanishes and leaves a sliver of the sidebar

Status: open

**Spec:** [inactive-tabs](../../openspec/changes/inactive-tabs/specs/inactive-tabs/spec.md) TAB-032, TAB-033
**Tests:** [test/site_sidebar_app_test.dart](../../test/site_sidebar_app_test.dart)
("a pull let go short of halfway", "a pull ends with the arrow tab",
"the first pull of the arrow tab ends when the finger lets go")

## Symptom

On an iPhone with the sidebar hidden, a small sideways move on the arrow tab
made the tab disappear until the app restarted. A few points of the sidebar
stayed drawn over the page's left edge, wider after each try.

Since then the same class: a pulled sidebar that vanished on let-go while a
second one grew from the edge (the sidebar "opening twice"), and a sidebar
left over the page with the page never resized, hit and miss with how far
the finger went or whether it was swiped in before.

## Root mechanism / invariant

`SiteNavigationFrame` keeps a pull's distance (`_pull`) and draws that much
of the sidebar while it is set. Only the arrow tab's own pan reports the pull
ending, so a pull outlives its gesture whenever the tab leaves the tree
mid-pull: nothing clears `_pull`, the sidebar sliver stays, and the tab stays
hidden (`opacity` 0 while pulled). Invariant: a pull, a move or a lift of the
tab ends no later than the tab does.

## Fix attempts

1. **2026-12-01, #1169 (`2eec023e`).** The frame stopped unmounting the tab
   when a pull began (`surfaces.arrowTab && _pull == null`); it stays mounted
   at opacity 0. Why: the tab removed its own gesture detector the moment the
   pull started, so `onPanEnd` never ran. Partial: covered the frame removing
   the tab; missed the surfaces removing it, as the drawer opening does on an
   iPhone (`arrowTab: !drawerShown`).
2. **2026-12-03.** `didUpdateWidget` clears `_pull`, `_moved` and `_lifted`
   whenever the surfaces show no arrow tab. Why: the frame owns the gesture
   state, and the surfaces are the one input that can take the tab away.
   Partial: the tab was still rebuilt under the finger by the frame's own
   stack, below.
3. **2026-12-04.** The arrow tab's `Positioned` in the frame's `Stack` is
   keyed. Why: a pull draws its panel as an unkeyed child inserted before the
   tab, so the stack's children were matched by position, the panel took the
   tab's element, and the tab was built anew: its pan recognizer was
   disposed with the gesture in hand, and neither `onPanEnd` nor
   `onPanCancel` ever ran. Every first pull stuck; the next one, with the
   panel already in the stack, ended. #1169's test passed because it checked
   only that a tab was found, not that it showed or that the panel had gone;
   it now checks both.
4. **2026-12-05.** In the legacy design a hidden sidebar keeps its arrow
   tab, as in the library, instead of becoming the old drawer (TAB-036);
   `sidebarReplacesDrawer` reads only whether the sidebar is in use, and the
   surfaces' `legacyDesign` field is gone. Why: once #1189 let a short pull
   end, a short pull on an iPhone settled hidden, and in the legacy design
   hidden swapped the arrow for the drawer button, with nothing in the app to
   bring the sidebar back. Partial: covers every path to hidden in the legacy
   design (a short pull, the rail's cross, the shortcut); the gesture state of
   attempts 1 to 3 is untouched.

5. **2026-12-09, #1214 (`59a8db01`).** A pull let go past halfway on a
   phone hands over to the drawer at the width the finger left. Why: the
   pull's panel vanished and the drawer slid in again from off screen.
   Partial: covered the drawer; a wide window, where the sidebar docks, was
   left to regrow from the edge.
6. **2026-12-23, #1293 (`e3ade051`).** The docked sidebar starts at the
   width the pull was let go at (`_handedOff`, `_dockFrom`). Why: on a wide
   iPad the pulled sidebar vanished and the docked one regrew from the edge.
   Partial: the page is given its room only when the dock's growth animation
   ends (`_landed`), and a pull let go at or past the sidebar's width leaves
   it nothing to grow, so no animation ended and the page was never resized.
7. **2026-12-23, #1295.** A hand-off at or past the full width lands at
   once; a swipe in moves only the sidebar, and the page takes the width
   once when it has gone, so no flag (`_pageGlides`) holds the page at full
   width waiting for an animation's end that may not come; a swipe the
   sidebar's content takes away springs back. Why: out, in, out left the
   sidebar over the page. Partial: each path is fixed and tested, but the
   state is still loose fields changed by gestures and by animation ends,
   so the next path can strand it the same way.

## Known open gaps

- **Backlog: a pure engine for the sidebar's motion.** The frame's own
  state (`_pull`, `_handedOff`, `_dockFrom`, `_dockSlides`, `_takeIn`,
  `_padding`, `_content`) becomes a sealed phase (settled, pulled, taken in,
  sliding) moved by events (pull, swipe, cancel, the target width, a slide's
  end), and one function gives the dock's width, the page's place and the
  content's alignment for the frame to draw. Checked over every event
  sequence up to a bound, as `navigation_surface_invariants_test.dart` is:
  never two sidebars drawn, the page's room equal to the docked width once
  the gestures stop, one page resize per open or close; each attempt above
  a planted mistake it catches.

- Any other child inserted before the tab in the frame's stack is matched
  by key now, but nothing fails if a later change drops the key: the tests
  above catch it by behaviour, not by structure.

- The invariant is held at the frame (rung 2 would be an assert that `_pull`
  is null while `surfaces.arrowTab` is false; the clear makes it hold by
  construction). A widget test drives it; no test runs on an iPhone's own
  gesture arena.
