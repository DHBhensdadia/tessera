"""One block, inspected: everything the inspector panel shows, in one response (5.2 D5).

In a module of its own because it is made of the other modules' shapes — a session from
`teaching`, a placement and violations from `timetables`, rules from `constraints` — and
`teaching` already imports `timetables`, so putting this in either would make a cycle.

**One route, not four.** Composed from existing routes it would be four requests and two
snapshot loads, and could not carry the cost at all: `/violations` sends only hard
violations, by the 1.4 design, so nothing a client could fetch would add up to a marginal.
"""

from __future__ import annotations

from pydantic import Field

from tessera.api.schemas.common import Reference, Wire
from tessera.api.schemas.constraints import ConstraintRead
from tessera.api.schemas.teaching import FeatureCount, SessionRead
from tessera.api.schemas.timetables import AssignmentRead, Violation
from tessera.domain.entities import SessionKind, WeekPattern
from tessera.domain.timetable import TimetableStatus
from tessera.export.inspection import Because


class PatternShape(Wire):
    """The shape the session was generated with, for the comparison the panel draws.

    Divergence is shown, never stored (5.2 D2): *"3 h (pattern: 2 h)"* is derived from this
    and the session side by side, so it needs no schema and cannot drift.
    """

    template_id: int
    kind: SessionKind
    duration_slots: int
    instructors: list[Reference] = Field(default_factory=list)
    required_features: list[Reference] = Field(default_factory=list)
    required_counts: list[FeatureCount] = Field(default_factory=list)
    week_pattern: WeekPattern = WeekPattern.EVERY_WEEK


class PlacedIn(Wire):
    """One timetable the session is placed in."""

    timetable: Reference
    status: TimetableStatus


class AppliedConstraint(Wire):
    """A rule that applies to this session, and why."""

    constraint: ConstraintRead
    because: Because = Field(
        description="'named' — the rule names this session, and is edited in the panel; "
        "'course', 'instructor', 'group' or 'room' — narrowed to something this session "
        "involves; 'term' — applies to everyone."
    )
    through: list[Reference] = Field(
        default_factory=list,
        description="Which course, instructors, groups or room the rule reaches this session "
        "through. Empty for 'named' and 'term'.",
    )


class SessionInspection(Wire):
    """Everything true of one session in one timetable."""

    timetable_id: int
    session: SessionRead
    pattern: PatternShape | None = Field(
        default=None, description="Null only if the pattern was deleted out from under it."
    )
    diverges_in: list[str] = Field(
        default_factory=list,
        description="The `SessionRead` fields whose value differs from the pattern's.",
    )
    placement: AssignmentRead | None = Field(
        default=None, description="Where it sits in this timetable; null when unplaced."
    )
    placed_in: list[PlacedIn] = Field(
        default_factory=list,
        description="Every timetable of the term that places this session. An edit to the "
        "session reaches all of them, so the panel says so before the edit, not after.",
    )
    editable: bool = Field(
        description="Whether the session's shape can be edited: no published or archived "
        "timetable places it."
    )
    not_editable_because: str | None = None
    hard_violations: list[Violation] = Field(
        default_factory=list,
        description="Hard violations this session is involved in, each clash once, from this "
        "session's side.",
    )
    marginal: int | None = Field(
        default=None,
        description="What removing this placement would save: the penalty with it minus the "
        "penalty without it. Negative when the timetable would be worse without it. Exact, and "
        "**not a share** — marginals do not add up across blocks. Null when unplaced.",
    )
    penalty: int = Field(default=0, description="The whole timetable's penalty.")
    involved_in: list[Violation] = Field(
        default_factory=list,
        description="Every soft violation this session is involved in, at full cost. One whose "
        "`involved` names more than this session is shared, and no one block is its cause.",
    )
    constraints: list[AppliedConstraint] = Field(
        default_factory=list,
        description="The rules that apply, closest first: named, then narrowed, then "
        "term-wide. Disabled rules naming this session are included and say so.",
    )
