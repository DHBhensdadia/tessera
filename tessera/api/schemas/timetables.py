"""Timetables, placements, validation, history and comparison.

The two validation shapes here carry the constraint from Phase 0.2: a request always
names the cells it cares about. There is no whole-grid variant, because an unscoped
check measured 43 ms at the NFR-9 ceiling against a 16 ms frame budget — it would have
passed every test at department scale and failed only for the largest institutions, in
production.
"""

from __future__ import annotations

from pydantic import Field

from tessera.api.schemas.common import Reference, Timestamp, Wire
from tessera.domain.timetable import CommandKind, TimetableStatus
from tessera.domain.validation import Violation as Found


class TimetableCreate(Wire):
    name: str = Field(default="Draft", min_length=1, max_length=100)
    parent_id: int | None = None


class TimetableUpdate(Wire):
    name: str | None = Field(default=None, min_length=1, max_length=100)
    status: TimetableStatus | None = None


class TimetableRead(Wire):
    id: int
    term_id: int
    name: str
    status: TimetableStatus
    parent_id: int | None
    penalty: int | None
    penalty_breakdown: dict[str, int] = Field(default_factory=dict)
    created_at: Timestamp | None
    published_at: Timestamp | None
    is_editable: bool = Field(
        default=True, description="Published and archived timetables fork on edit."
    )
    assignment_count: int = 0
    unplaced_count: int = Field(
        default=0,
        description="Sessions in the term with nowhere to be. **Not a violation** — a "
        "half-built timetable is the normal state while somebody is working on one — but a "
        "grid that omits them draws a complete-looking week for a term that is twenty sessions "
        "short, which is the one thing a reader cannot check by looking.",
    )


class AssignmentCreate(Wire):
    session_id: int
    start_slot: int = Field(ge=0)
    room_id: int
    is_pinned: bool = False


class AssignmentUpdate(Wire):
    start_slot: int | None = Field(default=None, ge=0)
    room_id: int | None = None
    is_pinned: bool | None = Field(
        default=None,
        description="Pinned placements are held fixed by any later solve.",
    )


class AssignmentRead(Wire):
    id: int
    session_id: int
    start_slot: int
    end_slot: int = Field(default=0, description="Exclusive: start + duration.")
    room: Reference | None = None
    is_pinned: bool
    course: Reference | None = None
    instructors: list[Reference] = Field(default_factory=list)
    attendees: list[Reference] = Field(default_factory=list)


# -- validation ---------------------------------------------------------------


class MoveCheck(Wire):
    """Can this one session sit in this one cell?

    POST rather than GET because the viewport variant below cannot fit in a query
    string, and the two are kept consistent so the client uses one calling convention.
    """

    session_id: int
    start_slot: int = Field(ge=0)
    room_id: int


class Violation(Wire):
    rule: str = Field(
        description=(
            "Which rule. An invariant key such as 'room_not_double_booked', or a constraint "
            "kind such as 'same_room'. Stable across releases: the interface looks the "
            "explanation up by it."
        )
    )
    message: str = Field(description="Plain language, shown directly to the user.")
    session_id: int | None = Field(
        default=None,
        description="Which placement is in trouble. Redundant where the request named a "
        "session — a move verdict is about the session that moved — and load-bearing in "
        "`ViolationReport`, which describes a whole timetable and until 4.8 sent a list "
        "nothing could attribute to a cell.",
    )
    conflicting_session_id: int | None = None
    conflicting_assignment_id: int | None = None
    involved: list[int] = Field(
        default_factory=list,
        description="Every session this is about, ascending, always including `session_id` "
        "and `conflicting_session_id`. `session_id` is where a violation is *filed*, and for "
        "anything about a whole day that is a convention — idle hours are filed against the "
        "first session that day — so a client asking what is wrong around a block asks this.",
    )
    is_hard: bool = Field(
        default=True, description="Hard makes a timetable invalid; soft makes it worse."
    )
    cost: int = Field(
        default=0,
        description="What this adds to the penalty: units times the rule's weight. Zero for a "
        "hard violation, which is refused rather than priced.",
    )

    @classmethod
    def of(cls, found: Found) -> Violation:
        """The validator's violation, as the wire carries it. One conversion for every route."""
        return cls(
            rule=found.rule,
            message=found.message,
            session_id=int(found.session_id),
            conflicting_session_id=(
                int(found.conflicting_session_id) if found.conflicting_session_id else None
            ),
            conflicting_assignment_id=(
                int(found.conflicting_assignment_id) if found.conflicting_assignment_id else None
            ),
            involved=[int(i) for i in found.involved],
            is_hard=found.is_hard,
            cost=found.cost,
        )


class MoveVerdict(Wire):
    legal: bool
    violations: list[Violation] = Field(default_factory=list)


class ViewportCheck(Wire):
    """Which of the visible cells could this session legally occupy?

    Answered once when a drag begins, so the interface renders green and red from the
    result and makes no further calls while the pointer moves. Around 600 times less
    transport than checking each cell as the cursor crosses it.
    """

    session_id: int
    room_ids: list[int] = Field(min_length=1, description="Rooms currently on screen.")
    period_from: int = Field(ge=0)
    period_to: int = Field(gt=0, description="Exclusive.")


class CellVerdict(Wire):
    start_slot: int
    room_id: int
    legal: bool
    violations: list[Violation] = Field(default_factory=list)


class ViewportVerdict(Wire):
    session_id: int
    cells: list[CellVerdict] = Field(default_factory=list)


class ViolationReport(Wire):
    """Everything currently wrong with a timetable."""

    timetable_id: int
    is_feasible: bool
    hard_violations: list[Violation] = Field(default_factory=list)
    penalty: int | None = None
    penalty_breakdown: dict[str, int] = Field(default_factory=dict)


# -- history ------------------------------------------------------------------


class CommandRead(Wire):
    id: int
    sequence: int
    kind: CommandKind
    summary: str
    created_at: Timestamp | None
    undone_at: Timestamp | None
    is_undone: bool = False


# -- comparison and views ------------------------------------------------------


class ComparisonMetric(Wire):
    name: str
    left: float
    right: float
    better: str = Field(default="", description="'left', 'right' or '' when equivalent.")


class ComparisonReport(Wire):
    """Two candidate timetables, side by side.

    ``interpretation`` matters more than the numbers: a committee cannot act on
    "1094 versus 1180", but can act on "this one favours staff, that one favours
    students".
    """

    left_id: int
    right_id: int
    metrics: list[ComparisonMetric] = Field(default_factory=list)
    interpretation: str = ""
    differing_session_ids: list[int] = Field(default_factory=list)


class GridCell(Wire):
    """One placed session, as it appears in somebody's week.

    Everything here is already on `tessera.export.grid.Block`; until 5.1 the route threw half
    of it away, so a native grid built on this contract would have shown strictly less than the
    browser console it replaces — which draws the instructors and names the rules a placement
    breaks. Carrying them costs 60 % of the payload, measured, and the payload is fetched once
    per pivot rather than once per subject.
    """

    start_slot: int
    duration_slots: int
    assignment_id: int
    session_id: int
    label: str
    kind: str = Field(default="", description="Lecture, lab, tutorial — it shapes the block.")
    room: Reference | None = None
    instructors: list[str] = Field(default_factory=list)
    attendees: list[str] = Field(
        default_factory=list,
        description="The groups the *session* names, not the leaf whose week this is: a block "
        "on Batch A's timetable saying 'Year 1' is what tells a reader it is a shared lecture.",
    )
    is_pinned: bool = False
    has_violation: bool = False
    broken_rules: list[str] = Field(
        default_factory=list,
        description="Which hard rules this placement breaks, by the stable key `Violation.rule` "
        "uses. Empty for anything a solve produced.",
    )
    tint_slot: int = Field(
        default=0,
        description="Which of the eight course colours to draw this in. Assigned by the engine "
        "so that two courses sharing somebody's week never share a colour while the palette "
        "holds, and so that one course is the same colour in all three pivots.",
    )


class GridColumn(Wire):
    """One pivot subject: a group, an instructor or a room."""

    subject: Reference
    cells: list[GridCell] = Field(default_factory=list)
    clashes: int = Field(
        default=0,
        description="Slots in this subject's week holding more than one session. A count "
        "rather than a flag, because a header says 'two clashes' and a flag makes somebody "
        "hunt for them.",
    )
    tint_repeats: int = Field(
        default=0,
        description="Courses in this week that share a colour with another course in it, and "
        "so could be mistaken for it. Eight colours cannot separate a week holding more than "
        "eight distinct courses; this says how far short the palette fell for the week being "
        "drawn, which is the only place somebody could notice.",
    )


class GridView(Wire):
    """A timetable pivoted for display.

    The same data read three ways — by group, by instructor, by room — because those are
    the three documents a timetabling committee actually produces.
    """

    timetable_id: int
    pivot: str
    days: int
    slots_per_day: int
    break_slots: list[int] = Field(default_factory=list)
    columns: list[GridColumn] = Field(default_factory=list)
    report: ViolationReport | None = Field(
        default=None,
        description="The validation the grid was drawn from — the same report "
        "`/violations` returns. The route runs the validator to mark broken blocks anyway, and "
        "returning it saves the screen a second request and the engine a second pass, which "
        "after an edit is most of the refresh at the ceiling (5.2 D9).",
    )
    tints_reused: int = Field(
        default=0,
        description="Courses in the whole term that had to take a colour already used by a "
        "course they share a week with. Not rare and not a fault: a week holding more than "
        "eight distinct courses cannot be eight-coloured by anything, and a department-sized "
        "term holds thirteen. Prefer `GridColumn.tint_repeats` for anything shown to a "
        "person — it is about the week in front of them.",
    )
