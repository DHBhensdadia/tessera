# The timetable grid

How one subject's week is drawn natively: a group's, an instructor's or a room's. The data
comes from `GET /timetables/{id}/grid`, built by the same projection the browser console
draws ([console](console.md)). This document covers the component that draws it and the
colours it uses. The component lives in the design system and knows nothing about the
engine.

## What is on screen, and what is not

One subject's week: days across, slots down, a block for every session. **Not** the wall,
meaning every room against every period. That is a different piece of software. At
department scale it has 2,000 cells against roughly 170. It was measured at 12.7 fps under
zoom, where one subject's week never leaves 60. And it wants horizontal virtualisation and
a different drag model. The component's geometry is written in unit coordinates, so a wall
would be a different data source and layout, not a different set of drawing code.

## Three layers

```
WeekGrid
├── header           day names — pinned while the week scrolls
├── clock column     slot start times
└── ZStack
    ├── WeekBackground   one Canvas: row and day rules, hatched breaks
    ├── BlockLayer       a view per block           (Equatable, never reads transient state)
    └── Surface          hover, selection, click, pinch, VoiceOver elements
```

**A view per block, over one drawn background.** Blocks are real views because they are what
a person points at, what VoiceOver reads, and what dragging (5.4) will move. The rules
behind them are one `Canvas`, because a view per empty cell would be a hundred and fifty
views whose only job is a hairline. Everything in one `Canvas` was also measured. It draws
nine times faster and scrolls with 7 % late frames, because AppKit scrolls by moving layers
and a canvas is re-rasterised as it moves. It also cannot be hit-tested, focused or read
aloud.

**Transient state lives above the blocks.** Hover and selection are drawn by `Surface`, and
`BlockLayer` is never given either. Measured on a wall-sized grid, selection read by every
cell made 77.6 % of frames late. One subject's week holds 60 fps either way, so nothing in
this size forces the rule. It is adopted now because dragging moves a block every frame and
live validation tints every visible cell, and retrofitting the arrangement then would be the
expensive version.

What enforces it is a count, not a frame rate. A frame rate could not fail at this size.
`Evaluations` counts how often each layer's body runs, in debug builds only.
`WeekGridIsolationTests` changes the selection five times and asserts the block layer ran
zero times, while the surface ran every time. That second half guards the guard: without
it, a grid that never updated at all would pass. A third test changes what is dimmed and
asserts the blocks *do* redraw.

Two things were found by breaking it:

- **`.equatable()` is not what does the work today.** Remove it and the count test still
  passes. SwiftUI already skips a view whose stored properties compare equal field by field,
  and the block layer has none that change with the selection. The explicit `==` is there
  for the first closure 5.4 hands the blocks, because a closure makes field-by-field
  comparison fail open.
- **The first update after mounting re-evaluates the blocks once, whatever changed.**
  Measured: one evaluation on the first of five selection changes and none on the next
  four. That is SwiftUI settling, not this grid. The tests warm up with one unrelated update
  before counting, because the regression they exist for costs one evaluation *per change*.

## Layout: overlap is side by side, never on top

`WeekLayout` decides where every block goes, once, as numbers in unit coordinates (a column
is a day, a row is a slot). It is pure, so every case is a test rather than a screenshot,
and zoom is a multiplication rather than a new layout.

A week holds two sessions at once in two situations: a clash, or a session that starts
inside a longer one's span. Phase 5.1 found that the projection behind the grid could draw
neither (see [console](console.md), *Reading a timetable*). The engine's fix was to
give a cell a list. The native grid goes further: it **positions** each block at its full
duration, and blocks that overlap share their day's column in lanes.

```
         Mon
09:00  ┌──────┬──────┐
       │CS110 │      │      a two-hour lab, and a tutorial starting
10:00  │ Lab  │MA102 │      inside it: both drawn, neither cut short
       └──────┴──────┘
```

- **Lanes belong to a cluster**, meaning a run of blocks linked by overlap, not to a day. A
  clash at 09:00 narrows 09:00 and leaves the afternoon at full width.
- Among blocks starting together, the **longest goes left**, then lower id. The same
  timetable always draws the same way.
- When several lanes are free, the **leftmost** is taken.
- A block running past the end of its day is cut at the day.
- A block starting outside the week is **reported in `outside`**, never dropped. A block that
  silently fails to appear is the defect this layout exists to make impossible.

`noArrangementEverCoversABlock` checks the central promise over 300 random weeks: no two
placed blocks ever share a point.

The same layout answers the pointer, the click, the keyboard and VoiceOver. `block(at:)`
does hit-testing for hover and click. `neighbour(of:offset:)` gives the arrow keys
reading order: day, then start, then lane. `spokenDescription(of:)` says everything the eye
gets except the colour. One function per question means the four cannot disagree about
which block is where.

## What a block shows

The course code always. Under it, as many of these as fit: the broken rules first, then
the details (kind, room, instructors, groups). Whatever runs out of room is dropped from
the end. At the standard 26 pt row a one-slot block shows only its code. That is what zoom
is for, and the inspector (5.2) shows everything regardless.

- **Pinned:** a pin glyph.
- **Broken:** a red outline, a warning glyph, and the rule names in words when there is room.
  Never colour alone (WCAG 1.4.1).
- **Dimmed** by a filter: a neutral fill and tertiary text, still in place. A timetable that
  hid a session would show free time that is not free. Dimming never quiets a violation:
  the outline and glyph stay.

## Zoom

Zoom changes row height only, in seven steps from 18 to 56 pt. Discrete, because a grid at
31.4 pt rows has fractional hairlines. `Zoom(rowHeight:)` snaps to the nearest step, so a
value remembered from an older step list still lands somewhere real. A pinch accumulates and
moves a whole step at a time. Column width follows the pane, so there is no horizontal
scroll and the clock column never leaves the screen.

## Course colour

P7 asks for colour by course, the same everywhere. The palette's own rule is that colour
must mean something. Those fit together: course identity *is* meaning. What a course colour
may not do is make block text harder to read, or look like the violation red. So a tint is
two colours:

| | job | constraint |
|---|---|---|
| **fill** | behind the text | low chroma (≤ 0.04 in OKLCH); primary, secondary and critical text ≥ 4.5:1 |
| **edge** | carries the identity, in a 3 pt bar | ≥ 3:1 against its fill and against the window; ≥ 15 ΔE from the critical red |

**Which course gets which colour is the engine's decision.** It is made once per term in
`tessera/export/grid.py`, by colouring the graph of courses that share a week. The console,
the route and the native grid therefore agree. `CourseTint(slot:)` only turns the slot into
colours. Out-of-range slots wrap rather than trap. `theEngineColoursIntoExactlyThisManySlots`
reads `TINT_SLOTS` out of the engine's source and fails if the two counts part.

**Telling them apart is arithmetic.** `Vision.swift` puts OKLab distance and the Machado
(2009) deuteranopia and protanopia simulations beside `Colour`'s contrast maths. It is the
same kind of code and also runs without a display. The thresholds come from the
data-visualisation method for categorical colour: ΔE ≥ 8 under both simulations and ≥ 15
for typical vision. They are checked over **every pair**, not neighbouring slots. A chart can
order its series; a timetable cannot, because any two courses can share a week.

That every-pair check is why the edges vary in lightness as well as hue. Red–green colour
blindness collapses hue onto one axis, and eight colours stay apart only on two. The
values were **found by search, not picked**:

1. Enumerate OKLCH candidates per hue that pass every single-colour check, in both schemes.
2. Anneal over eight hue families, at least 32° apart and shared by both schemes, to
   maximise the worst all-pairs separation.

The best of six runs clears the deuteranopia threshold by half a unit (8.5). Runs that
dropped the window-contrast and red-distance checks reached 9.5, which is roughly what those
two checks cost. A hue nudged by eye is likely to fail a test.

Nothing depends on telling two tints apart, though. A week can hold thirteen courses and
only eight colours exist. Every block carries its code in text, so a repeated colour costs a
glance and loses nothing.

## What the tests prove, and what they do not

| Proved | Not proved |
|---|---|
| Both sides of a clash are placed, and no two blocks ever overlap | That a person reads the week quickly |
| A session inside another's span is drawn, and the longer one keeps its length | That the hues are pleasant |
| Hit-testing lands on the drawn block at every zoom | Frame rate — that is measured in a window, not asserted |
| Selection and hover do not re-evaluate the blocks | VoiceOver's actual reading — the label is tested, the announcement is not |
| Every promised text clears 4.5:1 on every fill, in every colour-relevant appearance | |
| Every pair of edges clears the separation thresholds under three kinds of vision | |

The second column is judged by looking. `swift run --package-path client Gallery --entry
timetable` shows the specimen week live: click, hover, arrow keys, pinch, zoom buttons.
`swift run --package-path client Snapshot` writes `timetable-light.png` and
`timetable-dark.png` with the measured ratios printed on the swatches.

## Files

| | |
|---|---|
| `client/Sources/DesignSystem/TeachingWeek.swift` | `Week` — the shape of a week, shared with `AvailabilityGrid` |
| `client/Sources/DesignSystem/Components/WeekLayout.swift` | `WeekBlock`, and where every block goes |
| `client/Sources/DesignSystem/Components/WeekGrid.swift` | the three layers, zoom, and the evaluation counter |
| `client/Sources/DesignSystem/Components/WeekSpecimen.swift` | one week with every awkward case, for the gallery, snapshots and tests |
| `client/Sources/DesignSystem/Tokens/Vision.swift` | OKLab, colour-blindness simulation, the closest pair |
| `client/Sources/DesignSystem/Tokens/Roles.swift` | `CourseTint` and what it promises |
| `client/Sources/DesignSystem/Tokens/Palette.swift` | the sixteen course colours per scheme, and how they were found |
| `client/Tests/DesignSystemTests/WeekGridTests.swift` | layout, zoom, and isolation |
| `client/Tests/DesignSystemTests/CourseTintTests.swift` | contrast, separation, and the reference values behind them |

## See also

- [The browser console](console.md) — the same projection, drawn in HTML
- [The design system](design-system.md) — roles, the palette rule, and the gallery
