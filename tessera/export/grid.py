"""A timetable pivoted for reading: by group, by instructor, or by room.

The three documents a timetabling committee actually produces (R1 §5), from one set of
placements. Three things want this projection and they are two stages apart, so it is written
once here rather than three times where each of them lives:

* the browser console's timetable page, which is its first consumer,
* `GET /timetables/{id}/grid`, whose `GridView` was frozen in the 1.4 contract,
* and the static HTML export (P5 6.2 — *"reuses the 2.5 renderer"*, and Decision #21).

**It lives in `tessera.export` because of where it is allowed to be imported from.**
`pyproject.toml` forbids this package `fastapi`, `starlette` and `sqlalchemy`, so the export
cannot reach a projection kept in `tessera.api` or in `tessera.repository` — which is where it
would naturally have gone, and where it would have had to be moved once 6.2 arrived. Nothing
here touches a database or a request: it takes a `Snapshot`, which the repository has known how
to build since 4.7, and the names, which the caller resolves.

**Names are supplied rather than looked up.** A timetable stores ids; *"CS301 Operating
Systems"* needs four tables. `api/targets.py` already resolves exactly these four in one query
set per request (#168), and a second resolver here would be the fifth instance of the drift
that decision was written about.

**A cell holds every block that starts in it, not one.** Until 5.1 it held one, keyed by start
slot, so the second of two placements at one time silently replaced the first — a group with
two lectures at 09:00 drew one block while the validator reported two violations, in the view
whose stated reason for existing is that *"a grid that could not show a clash would be the
wrong tool for looking at one"*. `span` and `covered` are now table geometry rather than the
truth about the timetable: a block spans only rows that nothing else starts in, because a table
cell cannot be both spanned through and started in, and showing both blocks at nominal height
beats showing one of them at the right height. Every block carries its own `duration_slots`, so
a renderer that positions rather than spans — the native grid does — can draw the overlap.
"""

from __future__ import annotations

from collections import Counter
from dataclasses import dataclass, field
from enum import StrEnum
from typing import TYPE_CHECKING

from tessera.domain.ids import SessionId
from tessera.domain.validation import Placement, Report, Snapshot, validate

if TYPE_CHECKING:
    from collections.abc import Iterable, Mapping, Sequence

__all__ = [
    "DAY_NAMES",
    "TINT_SLOTS",
    "Block",
    "Cell",
    "Labels",
    "Pivot",
    "Row",
    "Subject",
    "Tints",
    "Week",
    "broken_by_session",
    "occupied",
    "placements_of",
    "subjects",
    "tints",
    "week",
    "weeks",
]

DAY_NAMES = ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

#: How many course colours the palette has. Eight rather than one per course: no palette has
#: sixty distinguishable hues, and `tints` spends these eight where they are actually read.
TINT_SLOTS = 8

#: Hard rules a placement breaks, by session. Empty for a solved timetable, which is what a
#: valid one is — but a timetable is also something a person edits, and a grid that could not
#: show a clash would be the wrong tool for looking at one.
type Broken = Mapping[SessionId, tuple[str, ...]]


class Pivot(StrEnum):
    """Whose week this is."""

    GROUP = "group"
    INSTRUCTOR = "instructor"
    ROOM = "room"


@dataclass(frozen=True, slots=True)
class Labels:
    """What the ids in a timetable are called.

    Four mappings rather than one, because an id is only unique within its kind: room 3 and
    course 3 are different things and a single dict would silently answer for either.
    """

    rooms: Mapping[int, str]
    instructors: Mapping[int, str]
    groups: Mapping[int, str]
    courses: Mapping[int, str]

    @classmethod
    def unresolved(cls) -> Labels:
        """Ids only, rendered as *room 3*. For a caller with no database behind it — the
        agreement test, and 6.2's fixtures before there is a project behind them."""
        return cls(rooms={}, instructors={}, groups={}, courses={})


@dataclass(frozen=True, slots=True)
class Tints:
    """Which of the eight colours each course is drawn in.

    P7 Act 7 asks for colour by course, *"consistent everywhere, so patterns are visible at a
    glance"*, and the palette it has to live in reserves colour for meaning — a violation, a
    pin — rather than spending it on chrome. So the colour has to be quiet, and it has to be
    the same colour for the same course in all three pivots, which rules out assigning hues in
    the order a week happens to mention them.

    Assigned here rather than in a renderer for the reason the whole module exists: the
    console page, the grid route and 6.2's export would otherwise each decide, and three
    readings of *what colour is CS301* is the drift #311 was written about.
    """

    of_course: Mapping[int, int]
    reused: int = 0
    """Courses that had to take a colour already next to them, because every one of the eight
    was in use by a course sharing a week.

    **Not a fault, and not rare.** A week holding more than eight distinct courses cannot be
    eight-coloured by anything, and a generated department holds thirteen — so this is 82 of
    166 courses at `dept(500,40)`. What it bounds is the ambition: the colouring spends the
    palette where courses are read together and admits where it ran out. `Week.tint_repeats`
    is the number worth showing somebody, because it is about the week they are looking at."""

    def slot(self, course_id: int | None) -> int:
        """A course with no colour of its own gets the first one, which is also what a session
        with no course gets. Both are ordinary — `course_of` is supplied rather than derived."""
        return 0 if course_id is None else self.of_course.get(int(course_id), 0)

    @classmethod
    def none(cls) -> Tints:
        """Everything in the first colour. For a caller that does not want them computed."""
        return cls(of_course={})


@dataclass(frozen=True, slots=True)
class Subject:
    """One thing a week can be read for: a group, an instructor or a room."""

    kind: Pivot
    id: int
    name: str


@dataclass(frozen=True, slots=True)
class Block:
    """One placed session, as it appears in somebody's week."""

    session_id: int
    assignment_id: int | None
    start_slot: int
    duration_slots: int
    course: str
    kind: str
    room_id: int
    room: str
    instructors: tuple[str, ...]
    attendees: tuple[str, ...]
    is_pinned: bool
    broken_rules: tuple[str, ...] = ()
    tint_slot: int = 0

    @property
    def is_broken(self) -> bool:
        return bool(self.broken_rules)


@dataclass(frozen=True, slots=True)
class Cell:
    """One position in the rendered week.

    `blocks` is every placement that *starts* in this slot. More than one is a clash, and
    drawing it is the point: the validator can report two sessions in one place and this is
    where somebody sees them.

    `span` and `covered` are the two halves of drawing a two-hour lab as one block: the cell it
    starts in spans two rows, and the slot beneath it is not drawn at all. They are **table
    geometry**, not facts about the timetable — a block spans only rows nothing else starts in,
    so a covered cell is never one with blocks in it, and a renderer that positions blocks
    instead of spanning rows should read `Block.duration_slots` and ignore both.
    """

    slot: int
    is_break: bool
    blocks: tuple[Block, ...] = ()
    span: int = 1
    covered: bool = False

    @property
    def is_clash(self) -> bool:
        """Two things starting in one slot of one subject's week."""
        return len(self.blocks) > 1


@dataclass(frozen=True, slots=True)
class Row:
    """One clock time, across every day of the week."""

    clock: str
    is_break: bool
    cells: tuple[Cell, ...]


@dataclass(frozen=True, slots=True)
class Week:
    """One subject's timetable, ready to render."""

    subject: Subject
    days: tuple[str, ...]
    rows: tuple[Row, ...]
    blocks: int
    clashes: int = field(default=0)
    """Slots holding more than one block. A count rather than a flag because a header says
    *"two clashes"* and a flag would make somebody hunt for them."""

    tint_repeats: int = field(default=0)
    """Courses in *this* week that could be mistaken for another, because they share a colour.

    Measured rather than assumed, and the measurement corrected the plan: a generated
    department puts **thirteen distinct courses in one week**, which eight colours cannot
    separate however they are assigned, so `Tints.reused` is routinely non-zero at department
    scale and a term-level warning built on it would fire always and mean nothing. This is the
    number somebody can check against the week in front of them."""

    @property
    def is_empty(self) -> bool:
        return self.blocks == 0


def subjects(snapshot: Snapshot, labels: Labels, by: Pivot) -> tuple[Subject, ...]:
    """Everything this timetable can be read for, in the order a menu should offer them.

    **Rooms come from the term; groups and instructors come from the teaching.** A room with
    nothing in it is worth looking at — an empty week answers *"is this lab free?"* — whereas
    an instructor who teaches nothing this term has no timetable rather than an empty one, and
    offering a thousand of those would bury the dozen that matter.

    Groups are the **leaf** groups, which is the reading the clash rule already uses: a leaf
    is the set of students who share a week, so a lecture to *Sem 5* appears in the week of
    *Sem 5 Batch A* and of *Batch B* alike. Pivoting on the parent would produce a document no
    student is handed. `sessions_of_group` is keyed that way already — `Snapshot._index` folds
    every session through `leaves`, so resolving them again here would be a line that cannot
    be seen to fail, which is how it was found.
    """
    if by is Pivot.ROOM:
        found = [int(room_id) for room_id in snapshot.rooms]
    elif by is Pivot.INSTRUCTOR:
        found = [int(instructor_id) for instructor_id in snapshot.sessions_of_instructor]
    else:
        found = sorted(int(leaf) for leaf in snapshot.sessions_of_group)

    named = [Subject(kind=by, id=one, name=_name(labels, by, one)) for one in dict.fromkeys(found)]
    return tuple(sorted(named, key=lambda subject: (subject.name, subject.id)))


def tints(snapshot: Snapshot) -> Tints:
    """A colour per course, spent where two courses are actually read side by side.

    Two courses collide visibly only when they appear in **one subject's week** — a group's, an
    instructor's or a room's. So that is the graph: an edge between two courses that share a
    week, and a greedy colouring of it. Courses that never share a week share a colour and
    nobody can tell.

    The obvious alternative is a hash of the course id, and it collides at exactly the scale
    that matters: a group takes five to eight courses a week, and the chance that two of them
    land on the same one of eight hues is 0.79 at five and 0.99 at eight. Assigning per
    rendered week instead would never collide and would give one course three colours across
    the three pivots, which is the half of P7's requirement that says *consistent everywhere*.

    Greedy in ascending course id, so the answer is stable: adding a course appends rather than
    repainting. Past eight mutually overlapping courses the palette runs out and the colour
    reused is the one fewest neighbours already use — `reused` says how often, because a
    silently repeated colour is worse than an admitted one, and nothing is ever distinguished
    by colour alone anyway.
    """
    courses_of_subject: dict[tuple[str, int], set[int]] = {}
    for placement in snapshot.placements.values():
        taught = snapshot.course_of.get(placement.session_id)
        if taught is None:
            continue
        for by in Pivot:
            for subject_id in _subject_ids(snapshot, placement, by):
                courses_of_subject.setdefault((by.value, subject_id), set()).add(int(taught))

    neighbours: dict[int, set[int]] = {}
    for shared in courses_of_subject.values():
        for one in shared:
            neighbours.setdefault(one, set()).update(shared - {one})

    chosen: dict[int, int] = {}
    reused = 0
    for course_id in sorted(neighbours):
        beside = {chosen[other] for other in neighbours[course_id] if other in chosen}
        free = [slot for slot in range(TINT_SLOTS) if slot not in beside]
        if free:
            chosen[course_id] = free[0]
            continue
        crowding = Counter(chosen[other] for other in neighbours[course_id] if other in chosen)
        chosen[course_id] = min(range(TINT_SLOTS), key=lambda slot: (crowding[slot], slot))
        reused += 1

    return Tints(of_course=chosen, reused=reused)


def placements_of(snapshot: Snapshot, subject: Subject) -> tuple[Placement, ...]:
    """The placements on one subject's week, in session order.

    Public because `GET /timetables/{id}/assignments` filters by the same question the grid
    draws from, and answering it with a `WHERE group_id = ?` would miss what `Snapshot.leaves`
    resolves: a lecture to an intake is on every batch's week. Two readings of *whose week is
    this* is what this module exists to prevent.
    """
    return tuple(
        sorted(
            (one for one in snapshot.placements.values() if _belongs(snapshot, one, subject)),
            key=lambda one: int(one.session_id),
        )
    )


def week(
    snapshot: Snapshot,
    labels: Labels,
    subject: Subject,
    broken: Broken | None = None,
    palette: Tints | None = None,
) -> Week:
    """One subject's week.

    Built for a single subject rather than for all of them because the payload is the
    constraint and not the arithmetic: rendering every room of a 500-room institution at once
    measured 1.7 MiB of HTML in 9 ms — fine at department scale, wrong only for the largest
    institutions, which is the failure ADR-0012 exists to refuse. One at a time is also what
    P7 Act 7 draws.
    """
    return _drawn(snapshot, labels, subject, placements_of(snapshot, subject), broken, palette)


def weeks(
    snapshot: Snapshot,
    labels: Labels,
    by: Pivot,
    broken: Broken | None = None,
    palette: Tints | None = None,
) -> tuple[Week, ...]:
    """Every subject's week. What the static export writes and what the route serves.

    **One pass over the placements, not one per subject.** `week` asks each placement whether
    it belongs to one subject, which is right for one week and quadratic for all of them:
    `dept(5000,500)` by group took **719 ms** that way against 145 ms by room, the difference
    being that a lecture to a parent group lands on every leaf under it. Inverting the loop —
    ask each placement which subjects it belongs to, once — is what makes 5.1's one request per
    pivot affordable, and it is the same `_subject_ids` the single-subject form uses.
    """
    held: dict[int, list[Placement]] = {}
    for placement in snapshot.placements.values():
        for subject_id in _subject_ids(snapshot, placement, by):
            held.setdefault(subject_id, []).append(placement)
    for mine in held.values():
        mine.sort(key=lambda one: int(one.session_id))

    return tuple(
        _drawn(snapshot, labels, subject, held.get(subject.id, ()), broken, palette)
        for subject in subjects(snapshot, labels, by)
    )


def occupied(snapshot: Snapshot, by: Pivot) -> set[int]:
    """The subjects this timetable actually places anything in.

    A page opening on an empty week reads as a broken grid rather than as a free room, and a
    room estate that sorts `LH-1` first will do exactly that whenever the solver used `LH-2`.
    Cheap enough to compute for every subject at once: it walks the placements, not the cells.
    """
    found: set[int] = set()
    for placement in snapshot.placements.values():
        found.update(_subject_ids(snapshot, placement, by))
    return found


def broken_by_session(
    snapshot: Snapshot, report: Report | None = None
) -> dict[SessionId, tuple[str, ...]]:
    """Which hard rules each placement breaks, so a cell can be marked.

    Empty for anything a solve produced — that is what makes a solved timetable valid. A
    timetable is also something a person edits, and a grid that could not show a clash would
    be the wrong tool for looking at one.

    Here rather than beside either renderer because both want it and a second fold over the
    validator's report is a second chance to disagree about what counts as broken.
    """
    found: dict[SessionId, tuple[str, ...]] = {}
    # `report` is the caller's own validation of this snapshot, when it has one: the grid
    # route returns it too (5.2 D9), and running the validator twice to draw one screen is
    # the cost that change exists to remove.
    for violation in (report if report is not None else validate(snapshot)).hard:
        found[violation.session_id] = (*found.get(violation.session_id, ()), violation.rule)
    return found


def _drawn(
    snapshot: Snapshot,
    labels: Labels,
    subject: Subject,
    held: Sequence[Placement],
    broken: Broken | None,
    palette: Tints | None,
) -> Week:
    """One subject's week, from the placements already known to be on it."""
    grid = snapshot.grid
    starts: dict[int, tuple[Block, ...]] = {}
    for placement in held:
        block = _block(snapshot, labels, placement, broken or {}, palette or Tints.none())
        starts[block.start_slot] = (*starts.get(block.start_slot, ()), block)

    spans, covered = _geometry(grid.slots_per_day, starts)

    rows = [
        Row(
            clock=grid.clock(slot_of_day),
            is_break=slot_of_day in grid.break_slots,
            cells=tuple(
                Cell(
                    slot=(slot := grid.slots_per_day * day + slot_of_day),
                    is_break=grid.is_break(slot),
                    blocks=starts.get(slot, ()),
                    span=spans.get(slot, 1),
                    covered=slot in covered,
                )
                for day in range(grid.days)
            ),
        )
        for slot_of_day in range(grid.slots_per_day)
    ]

    courses_by_tint: dict[int, set[str]] = {}
    for here in starts.values():
        for block in here:
            courses_by_tint.setdefault(block.tint_slot, set()).add(block.course)

    return Week(
        subject=subject,
        days=DAY_NAMES[: grid.days],
        rows=tuple(rows),
        blocks=len(held),
        clashes=sum(1 for here in starts.values() if len(here) > 1),
        tint_repeats=sum(len(shared) - 1 for shared in courses_by_tint.values() if len(shared) > 1),
    )


def _geometry(
    slots_per_day: int, starts: Mapping[int, tuple[Block, ...]]
) -> tuple[dict[int, int], set[int]]:
    """How many rows each occupied cell may take, and which cells those rows swallow.

    A block spans only rows that nothing else starts in. Two placements at one slot take one
    row between them: a table cell cannot be both spanned through and started in, so the
    choice is between drawing both blocks at nominal height and drawing one of them at the
    right height, and a clash is something somebody is looking at in order to fix it.
    """
    spans: dict[int, int] = {}
    covered: set[int] = set()

    by_day: dict[int, list[int]] = {}
    for slot in starts:
        by_day.setdefault(slot // slots_per_day, []).append(slot)

    for day_slots in by_day.values():
        day_slots.sort()
        for index, slot in enumerate(day_slots):
            here = starts[slot]
            room_left = slots_per_day - slot % slots_per_day
            if index + 1 < len(day_slots):
                room_left = min(room_left, day_slots[index + 1] - slot)
            span = min(here[0].duration_slots, room_left) if len(here) == 1 else 1
            spans[slot] = max(1, span)
            covered.update(range(slot + 1, slot + spans[slot]))

    return spans, covered


def _subject_ids(snapshot: Snapshot, placement: Placement, by: Pivot) -> Iterable[int]:
    """Whose weeks this placement appears on, under one pivot.

    The single reading of that question. `_belongs`, `weeks`, `occupied` and `tints` all go
    through it rather than each walking the session their own way, which is how `occupied`
    and the drawn week came to be asserted equal by a test instead of by construction.
    """
    if by is Pivot.ROOM:
        return (int(placement.room_id),)
    # Indexed rather than guarded: `Snapshot.of` drops any assignment whose session it does
    # not hold, so a placement here always has one. A `None` branch would be a line no input
    # can reach, and `_block` indexes the same dict directly.
    session = snapshot.sessions[placement.session_id]
    if by is Pivot.INSTRUCTOR:
        return tuple(int(one) for one in session.instructor_ids)
    # `Snapshot.leaves` rather than a second walk of the tree: a lecture to an intake belongs
    # on every batch's week, and that resolution is the domain's to make once.
    return tuple(int(leaf) for leaf in snapshot.leaves(session))


def _belongs(snapshot: Snapshot, placement: Placement, subject: Subject) -> bool:
    return subject.id in set(_subject_ids(snapshot, placement, subject.kind))


def _block(
    snapshot: Snapshot,
    labels: Labels,
    placement: Placement,
    broken: Broken,
    palette: Tints,
) -> Block:
    session = snapshot.sessions[placement.session_id]
    course_id = snapshot.course_of.get(placement.session_id)
    start = int(placement.start_slot)

    return Block(
        session_id=int(placement.session_id),
        assignment_id=int(placement.assignment_id) if placement.assignment_id else None,
        start_slot=start,
        duration_slots=_drawable(snapshot, start, session.duration_slots),
        course=_course(labels, course_id, placement.session_id),
        kind=session.kind.value,
        room_id=int(placement.room_id),
        room=_named(labels.rooms, int(placement.room_id), "room"),
        instructors=tuple(
            sorted(
                _named(labels.instructors, int(one), "instructor") for one in session.instructor_ids
            )
        ),
        attendees=tuple(
            sorted(_named(labels.groups, int(one), "group") for one in session.attendee_ids)
        ),
        is_pinned=placement.is_pinned,
        broken_rules=tuple(broken.get(placement.session_id, ())),
        tint_slot=palette.slot(course_id),
    )


def _drawable(snapshot: Snapshot, start: int, duration: int) -> int:
    """How many rows this block may occupy without running off its day.

    A solver never produces a placement `TimeGrid.span` would refuse, but a person will:
    `Assignment` accepts any non-negative slot and 5.4 lets one be dragged. Drawing one row
    for a placement the grid rejects shows the fault where it is, which is more use than a
    renderer that raises and shows nothing at all.
    """
    return duration if snapshot.grid.can_hold(start, duration) else 1


def _course(labels: Labels, course_id: int | None, session_id: SessionId) -> str:
    if course_id is None:
        return f"session {int(session_id)}"
    return labels.courses.get(int(course_id), f"course {int(course_id)}")


def _named(names: Mapping[int, str], subject_id: int, kind: str) -> str:
    return names.get(subject_id, f"{kind} {subject_id}")


def _name(labels: Labels, by: Pivot, subject_id: int) -> str:
    if by is Pivot.ROOM:
        return _named(labels.rooms, subject_id, "room")
    if by is Pivot.INSTRUCTOR:
        return _named(labels.instructors, subject_id, "instructor")
    return _named(labels.groups, subject_id, "group")
