# The timetable grid

How one subject's week is drawn natively: a group's, an instructor's or a room's. The data
comes from `GET /timetables/{id}/grid`, built by the same projection the browser console
draws ([console](console.md)). This document covers the component that draws it, the colours
it uses, and the screen around it. The component lives in the design system and knows
nothing about the engine; the screen lives in the application and knows nothing about
drawing.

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
  the outline and glyph stay. VoiceOver adds *does not match the filter*, because what the
  eye is told the ear is told too.

## Zoom

Zoom changes row height only, in seven steps from 18 to 56 pt. Discrete, because a grid at
31.4 pt rows has fractional hairlines. `Zoom(rowHeight:)` snaps to the nearest step, so a
value remembered from an older step list still lands somewhere real. A pinch accumulates and
moves a whole step at a time. Column width follows the pane, so there is no horizontal
scroll and the clock column never leaves the screen.

**Zoom keeps your place.** From the keyboard, the row at the top of the view stays at the top;
from a pinch, the row under the pointer stays under the pointer. Zooming that scrolls you
somewhere else is the usual way this is got wrong. `ZoomAnchor` is the arithmetic, kept pure:
a slot and a depth in, a scroll offset out, clamped to what the scroll view can actually
reach. `WeekGrid` tracks where its content sits with `onGeometryChange` into a plain
reference rather than `@State`, so scrolling does not re-evaluate the body, and on a zoom
change it asks `ScrollViewProxy.scrollTo` for the unit point that puts the anchor back.

`aKeyboardZoomKeepsTheTopRow` proves it in a real `NSWindow`: scrolled to 168 pt at 56 pt
rows, zoomed to 32 pt, the clip view must read 96. The two wrong answers are easy to name:
116 if the header is forgotten, 0 if nothing anchors at all.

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

## The screen

`TimetableScreen` is the pane for the sidebar's *Timetables* destination: a header that says
how good the timetable is, then one subject's week. It is not an `EntityWorkspace`. The grid
is the widest thing in the application, and the candidates a list would hold are in the
sidebar with their scores, where P7 puts them.

### Which timetable

The sidebar's Timetables section lists the term's candidates, newest first, each with its
penalty and a warning when sessions are unplaced. The chosen one is remembered per project in
`@AppStorage("timetable:<path>")` beside the destination, which stays a plain enum. A stored
choice that no longer exists, because it was deleted or belongs to another term, falls back to
the newest. The screen is keyed on the timetable's id, so choosing another rebuilds the
store rather than showing one timetable's week under another's name. The score beside a timetable
the screen has read is the validator's, not the solver's
([session inspector](session-inspector.md), *Nothing on screen goes stale*).

### One request per pivot, none per subject

`TimetableStore` asks for a whole pivot at once: every group, every instructor, or every
room. Choosing a subject then reads a column already in memory. Opening costs three requests,
sent together: the term, its time grid, and the first pivot, which carries the validator's
report. A pivot costs one. `StubEngine`, a `URLProtocol` behind the real generated client, counts them,
because a count can fail at this size where a duration cannot.

What that costs, measured through the running engine:

| | subjects | payload | round trip, median of 5 |
|---|---|---|---|
| department (504 sessions) — group pivot | 56 | 325 KiB | 67 ms |
| department — instructor / room | 95 / 40 | 145 / 140 KiB | 68 / 66 ms |
| ceiling (5,040 sessions) — group pivot | 560 | 3.3 MiB | 879 ms |
| ceiling — instructor / room | 1,000 / 500 | 1.5 / 1.4 MiB | 864 / 808 ms |

At the ceiling almost all of that is the engine, which loads the term and runs the validator
to answer. The screen spends about 20–50 ms more decoding and laying it out. **Changing pivot
keeps the old grid on screen until the new one arrives.** A grid that emptied itself for most
of a second would read as a timetable that lost its contents. A pivot that fails leaves the
old grid in place, with a notice saying why.

Everything derived from the whole pivot is computed once when it arrives, not on every read:
the subject list, and the check described below. At the ceiling, reading them as computed
properties made two frames in six hundred late while cycling subjects, and computing them
once made it none. The week's blocks are rebuilt whenever the subject is *set*, not only
when its id changes, because group 12 and room 12 are different subjects.

### Which subject it opens on

The one last chosen in that pivot, if it still exists. Otherwise **the first with teaching
in it**, not the first by name, which opens on an empty week whenever the solver left
whatever sorts first unused. Each pivot remembers its own subject, so going from groups to
rooms and back returns to the group you were reading.

### What a block says

A block carries its course code, then as many details as fit. **The details leave out whose
week this is.** Every block on LH-101's week saying *LH-101* would spend a line on nothing.
The order is what the pivot is read to answer, because a short block drops lines from the end:

| pivot | details, in order |
|---|---|
| group | room, kind, instructors, other attendees |
| instructor | room, attendees, kind, other instructors |
| room | attendees, instructors, kind |

At the standard zoom a one-slot block has room for a single line, so it **folds its first
detail into the title**: `CS101 · LH-101` on a group's week. That was the decision part 2 left
for a department-sized term, and on one it was plainly right: without the fold, the default
zoom told you nothing but course codes.

Broken rules are named in words that say what is wrong: *room double-booked*, not the console's
*room not double booked*. The pivot's own double booking comes first, whatever order the
engine listed the rules in, so on LH-110's week a block that breaks three rules leads with the
one it is on that week for. Any rule without a phrase, such as soft kinds or one added later,
falls back to its key in sentence case, so it is shown rather than dropped.

### The header

Everything the console's timetable page shows, as #152 requires:

- **Penalty**, as the validator reads it now, with the solver's stored figure beside it
  (*"412 when solved"*) when the two differ. The breakdown underneath is the validator's, so
  the number above it has to be too, or the rows do not add up to the total. The console has
  exactly that mismatch, noted in [the console](console.md).
- **Placed**, and **unplaced** in the critical colour when there are any. A term with sessions
  that have nowhere to be does not get to look complete.
- **Hard violations**: the validator's count, from the report the grid carries, not the solver's claim.
- **Score breakdown**, by rule, highest cost first, behind a toggle.
- The **pivot** and the **subject picker**: searchable, defaulting to subjects with teaching
  in them, each row with its block count. Reachable with ⌘L, because the ceiling has 1,000
  instructors.
- **Filters**: conflicts only, pinned only, and one course. Each **dims** what it does not
  match and hides nothing, and the header says how many blocks are dimmed. A filter that hid
  a session would show free time that is not free.
- **Zoom**: ⌘−, ⌘0 (which shows the current percentage) and ⌘=. The sidebar toggle moved from
  ⌘0 to ⌃⌘S to make room, because ⌘0 means *actual size* in every zooming application on the Mac.

The header uses plain-button controls rather than `Picker` and `Menu`, because `ImageRenderer`
draws system controls as placeholders, and `--render` is how the screen is checked from a
script.

### Two things that would otherwise be invisible

A notice appears above the week if either is ever true:

- **A violation the validator reports that no block is drawn as breaking.** It should be
  impossible, because the grid route asks the same validator. The check exists because
  clause 4 of the exit test is a promise about what a person can *see*, and the cheapest
  way to keep that promise honest is to check it where it is shown.
- **A session starting outside the teaching week.** `WeekLayout.outside` reports such sessions
  rather than dropping them, and the screen names them.

### Selection

Selection is drawn here; what it opens is [the session inspector](session-inspector.md). Click a block, or move with the arrow keys in
reading order; Escape clears. A selection belongs to the week it was made in, so changing
subject or pivot clears it. Otherwise it would select a session that is not on screen, or a
different session with the same id.

### `--render timetables` and `--frames`

`--render timetables [--pivot room] [--subject <id>] [--inspect <session>]` draws the screen offscreen, with the
breakdown open and the week drawn whole, because `ImageRenderer` draws a `ScrollView` as
nothing.

`--frames [scroll,zoom,select,subject,browse | all] [--inspect]` measures the real window, with
the inspector open if asked. Measure with the screen unlocked: macOS slows an application
nobody can see. It resizes the window to
1280×800, attaches `NSView.displayLink(target:selector:)`, drives each verb one change per
frame for 600 frames (after discarding the first ten), and prints fps, p50, p99, the worst
interval, and the share of intervals later than 1.5× the shortest. It then times the three
pivots end to end and quits. The display link does not fire while the display is asleep; a run
then prints its header and nothing else.

```
TESSERA_ENGINE=… .build/release/Tessera --capture --open term.tessera --screen timetables --frames all
```

Measured on a 60 Hz display, release build:

| term | scroll | zoom | select | subject | pivots |
|---|---|---|---|---|---|
| department, 504 sessions, 56 groups | 60.0 fps, 0 late | 60.0, 0 | 60.0, 0 | 60.0, 0 | 80–140 ms |
| ceiling, 5,040 sessions, 560 groups | 60.0 fps, 0 late | 60.0, 0 | 60.0, 0 | 60.0, 0 | 780–900 ms |

**120 fps is not observable on this hardware.** NFR-5's target needs a ProMotion display, and
the measurement there is the same one command.

### The engine's timestamps were not RFC 3339

The first native call that returned a timetable failed to decode. The engine sent
`created_at` as `2026-12-05T13:06:29.165231`, which has no offset and has fractional seconds.
OpenAPI's `date-time` is RFC 3339, whose offset is mandatory, and the generated client
implements it. The defect had been there since 1.4. It went unnoticed because the console
renders Python objects rather than wire JSON, and no Swift code had asked for a timetable
before.

The fix is in the engine: `Timestamp` in `tessera/api/schemas/common.py` sends every
timestamp in UTC, in whole seconds, with a `Z`. `tests/api/test_timestamps.py` checks it,
including through the real route, and fails if a `date-time` field is added to the contract
without being covered. The client half: a `DecodingError` used to surface as *"The engine
stopped responding"*, sending anyone debugging it after a process that was fine. It is now
`EngineFailure.unreadable`, which says the answer could not be read and that the fault is
Tessera's.

## What the tests prove, and what they do not

| Proved | Not proved |
|---|---|
| Both sides of a clash are placed, and no two blocks ever overlap | That a person reads the week quickly |
| A session inside another's span is drawn, and the longer one keeps its length | That the hues are pleasant |
| Hit-testing lands on the drawn block at every zoom | Frame rate — that is measured in a window, not asserted |
| Selection and hover do not re-evaluate the blocks | VoiceOver's actual reading — the label is tested, the announcement is not |
| Every promised text clears 4.5:1 on every fill, in every colour-relevant appearance | |
| Every pair of edges clears the separation thresholds under three kinds of vision | |
| A keyboard zoom keeps the top row, in a real scroll view | That a pinch feels anchored — the arithmetic is tested, the gesture is not |
| Opening costs three requests, a pivot one, a subject none | |
| The screen opens on a subject with teaching, and each pivot remembers its own | |
| Filters dim and never remove; a failed pivot keeps the old grid | |
| VoiceOver is offered one element per block, labelled, and no block twice | How VoiceOver's speech sounds — the tree is tested, the voice is not |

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
| `client/Sources/DesignSystem/Components/ZoomAnchor.swift` | where a zoom puts the scroll position |
| `client/Sources/Tessera/Timetable/TimetableStore.swift` | the pivot, the subject, the filters, and wire to `WeekBlock` |
| `client/Sources/Tessera/Timetable/TimetableScreen.swift` | the pane, its notices, and selection |
| `client/Sources/Tessera/Timetable/GridHeader.swift` | figures, breakdown, pivot, subject picker, filters, zoom |
| `client/Sources/Tessera/Frames.swift` | `--frames` |
| `client/Tests/TesseraTests/TimetableStoreTests.swift` | requests counted, opening subject, details, filters, the wire's timestamps |
| `tests/api/test_timestamps.py` | every timestamp on the wire is RFC 3339 |

## See also

- [The browser console](console.md) — the same projection, drawn in HTML
- [The design system](design-system.md) — roles, the palette rule, and the gallery
