# The session inspector

Select a block in the week and read it: what it is, where it is, what is wrong with it, what it
costs, and which rules are behind that. Then change it, and see what the change would break
before making it.

The engine half answers one question, `GET /timetables/{id}/sessions/{id}`, and judges every
edit. The client half draws the answer. **The client holds no rule about what is legal.** A
check written in Swift would be a second validator, and two validators is the one thing this
project does not have ([constraints](constraints.md)).

## One question, one answer

The inspection route returns the session, how it differs from the pattern that made it, where
it is placed and in how many drafts, the hard rules it breaks, what it costs, and the rules
that apply to it grouped by how. One request, because the panel needs all of it at once and
every part comes from the same loaded term.

| | 504 sessions | 5,039 sessions |
|---|---|---|
| inspect one block | 47 ms | 599 ms |
| an edit, or its dry run | 57 ms | 709 ms |
| the grid, with its report | 45 ms | 617 ms |

Medians of ten, through a running engine.

## Three kinds of field

| | fields | in the panel |
|---|---|---|
| **identity** | course, pattern, occurrence, who attends | read, never edited |
| **shape** | kind, length, instructors, room needs, quantities, weeks | one edit each, previewed |
| **placement** | day, start, room, pin | a move, judged by the engine |

Identity is not editable because expansion finds a session *by* it. A session edited into
another group's is deleted by the next expansion ([teaching](teaching.md)). The panel links to
the pattern instead, which is where that change belongs.

`everyFieldOfTheSessionAndItsPlacementHasAHome` reads the property names out of the OpenAPI
document, and looks for each one in the panel's accessibility tree. A field added to the engine
and forgotten in the panel fails that test by name.

## An edit asks first, and only speaks up if it matters

Every shape edit is sent twice. The first time with `?dry_run=true`, which runs the real write
inside a transaction, reports what it would newly break **in every draft that places the
session**, and rolls back.

- **Nothing broken:** it is sent again for real. Nobody is asked anything.
- **Something broken:** the panel names each clash, under the field that caused it, with
  *Change anyway* and *Cancel*.

A dialog on every edit is one people learn to click through. One that appears only when the
edit breaks something gets read.

A move is different. It is refused rather than warned about, because `PATCH /assignments`
never saves a placement that breaks a hard rule. **Day, start and room are one move with one
button.** Committed field by field, going from Monday 9 to Tuesday 14 would stop at Tuesday 9
on the way, and be refused whenever something was there.

Moving a block this way is also required, not a convenience: a timetable that can only be
edited by dragging cannot be edited from a keyboard (WCAG 2.5.7).

## Nothing on screen goes stale

Moving one block can mend another's clash, change the penalty, and change what a third block
costs. So after any edit that landed, two requests go out together: the grid, which carries
the validator's report, and the inspection. The header, the red outlines, the panel and the
sidebar's score are all drawn from those two.

Three races are handled in `TimetableStore.read` and `SessionInspector.read`, each with a
test:

- a grid that was asked for *before* an edit and arrives after it is discarded and asked for
  again;
- a refresh does not drag back somebody who changed pivot while it was out;
- an inspection that arrives after the selection has moved on is dropped.

`/violations` is never asked for. The grid already ran the validator to mark its blocks, and
asking again would run it twice per edit. A test counts the requests, because a duration would
fail on a slow machine and prove nothing on a fast one.

**The sidebar's score.** A solve stores its penalty on the timetable, and nothing updates it
when a block is moved by hand. The header reads the validator's figure, so the two disagreed
on one screen. The sidebar now shows the validator's figure for any timetable the screen has
read, and the solver's for the rest.

## What a block costs

*"Removing this block would lower the penalty by 14."* That is the **marginal**: the penalty
with the block, minus the penalty without it. It can be negative, when the block is filling a
gap.

It is never called a share. Two blocks either side of the same gap each have a marginal, and
the two overlap, so adding up every block's does not give the total. Below it the panel lists
each broken preference the block is *involved in*, at full cost, and says when that cost is
shared with other sessions.

## Keeping out of the grid's way

The inspector is a store of its own (`SessionInspector`) rather than part of `TimetableStore`.
The grid's body reads `TimetableStore`, so anything kept there re-evaluates a hundred blocks
each time it changes. A panel filling in, a dry run going out and a refusal coming back all
change the panel and nothing in the week. `TimetableScreen.body` reads neither the selection
nor the inspector.

`nothingThePanelDoesRedrawsTheBlocks` counts. It selects, edits, is refused, cancels and
selects again in a real window, and asserts the block layer ran zero times.

A selection must rest for 80 ms before it is asked about. Somebody walking the week with the
arrow keys passes twenty blocks to reach one, and at the ceiling each of those would be 0.6 s
of engine nobody wanted.

After that, **one inspection is out at a time**, and whoever is last gets the next turn. The
client can stop waiting for an answer, but the engine finishes computing it. Asking again
without waiting therefore adds to the work instead of replacing it: at the ceiling, clicking
through thirty blocks left the next change of pivot waiting 39 seconds. Now it waits 0.7.

## Opening it

Selecting a block does **not** open the panel, because somebody clicking around is reading the
week, which should not narrow under them. Return, a double-click, ⌥⌘I or the toolbar opens it.
After that it follows the selection, and whether it is open is remembered per project. Escape
gives up the nearest thing first: an edit that is waiting, then the selection.

When an edit takes the block off the week being read, such as swapping out the instructor whose
week it is, the selection is dropped and a notice says where the block went.

## Testing a panel without a pointer

`HostedWindow` puts the real screen in a real `NSWindow`, reads its accessibility tree, and
presses what it finds there. That is what VoiceOver does, so one test covers two things: that
the edit works, and that somebody who cannot see the panel can make it.

Two things it taught:

- **An adjustable action is not a stepper.** `accessibilityAdjustableAction` on a plain element
  works, and the Mac announces the element as *unknown*. `StepField` gives VoiceOver a real
  `Stepper` through `accessibilityRepresentation`.
- **Do not send it mouse clicks.** A synthetic double-click on the timetable ends the test
  process **with status 0** and no summary. Clicks are checked in the running application
  instead, and `scripts/swift-test.sh` fails a run that started and never finished.
- **Do not wait for the panel to open.** It animates open, the display drives the animation,
  and with the display asleep it never finishes. Tests start with it open.

## Files

| | |
|---|---|
| `tessera/export/inspection.py` | the answer to the one question |
| `tessera/repository/placements.py` | the one write path for a placement |
| `tessera/domain/validation/change.py` | what counts as *newly* broken |
| `client/Sources/Tessera/Timetable/SessionInspector.swift` | reading, editing, and what came of it |
| `client/Sources/Tessera/Timetable/InspectorPanel.swift` | the panel |
| `client/Sources/Tessera/Timetable/PlacementFields.swift` | day, start, room and pin |
| `client/Sources/Tessera/Timetable/ShapeFields.swift` | kind, length, instructors, needs and weeks |
| `client/Sources/Tessera/Timetable/SessionRules.swift` | the rules that apply, and writing one |
| `client/Sources/Tessera/Timetable/PanelControls.swift` | the small controls those are made of |
| `client/Tests/TesseraTests/SessionInspectorTests.swift` | the store, against a stub engine |
| `client/Tests/TesseraTests/InspectorPanelTests.swift` | the panel, in a window |

## See also

- [The timetable grid](timetable-grid.md): the week the panel sits beside
- [Teaching](teaching.md): why identity is not editable, and what a published timetable refuses
- [Constraints](constraints.md): what a violation is about, and what happens to a rule whose target is deleted
