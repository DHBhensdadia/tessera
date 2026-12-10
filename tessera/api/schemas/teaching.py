"""Time grids, terms, offerings, session templates and sessions."""

from __future__ import annotations

from datetime import date
from typing import Any

from pydantic import ConfigDict, Field, model_validator

from tessera.api.schemas.common import Reference, Wire
from tessera.api.schemas.timetables import Violation
from tessera.domain.entities import (
    SESSION_IDENTITY,
    SessionKind,
    UnavailabilityKind,
    WeekPattern,
)


class TimeGridCreate(Wire):
    institution_id: int
    name: str = "Default"
    days: int = Field(ge=1, le=7)
    slots_per_day: int = Field(ge=1, le=96)
    slot_minutes: int = Field(
        ge=5, le=120, description="30 by default; 15 allows 45-minute periods."
    )
    day_start_minute: int = Field(ge=0, lt=1440)
    break_slots: list[int] = Field(
        default_factory=list,
        description="Slot-of-day indices that are protected, such as lunch. Recurs daily.",
    )


class TimeGridRead(Wire):
    id: int
    name: str
    days: int
    slots_per_day: int
    slot_minutes: int
    day_start_minute: int
    break_slots: list[int] = Field(default_factory=list)
    slot_count: int = Field(default=0, description="Total slots in the week, breaks included.")


class TermCreate(Wire):
    institution_id: int
    time_grid_id: int
    academic_year: str = Field(min_length=1, max_length=20)
    name: str = Field(min_length=1, max_length=100)
    starts_on: date | None = None
    ends_on: date | None = None


class TermUpdate(Wire):
    name: str | None = Field(default=None, min_length=1, max_length=100)
    starts_on: date | None = None
    ends_on: date | None = None


class TermRead(Wire):
    id: int
    academic_year: str
    name: str
    starts_on: date | None
    ends_on: date | None
    time_grid: Reference | None = None


class TermDuplicate(Wire):
    """What to carry forward when rolling a term into the next one.

    Everything structural defaults to true and the timetable defaults to false: the
    point of duplicating is that the second semester costs an hour rather than a day.
    """

    name: str = Field(min_length=1, max_length=100)
    academic_year: str = Field(min_length=1, max_length=20)
    copy_rooms: bool = True
    copy_instructors: bool = True
    copy_groups: bool = True
    copy_courses: bool = True
    copy_constraints: bool = True
    copy_offerings: bool = False
    copy_assignments: bool = False


class TermDuplicated(TermRead):
    """The new term, and what was actually carried into it.

    A receipt rather than an echo of the request. Four of `TermDuplicate`'s flags name
    things that live above a term — rooms, instructors, groups, courses — so they are
    available to the new term without being copied and cannot be withheld. Reporting the
    request back would describe an operation that did not run.

    **Extends `TermRead` rather than wrapping it.** The route was frozen in 1.4 answering
    with a term, so a client written against that must keep working; a superset is
    additive, where a body with the term nested one level down would silently break every
    reader of it.
    """

    carried: dict[str, str] = Field(
        default_factory=dict,
        description=(
            "Per item: 'copied', 'shared' (not term-scoped, so available anyway), or 'skipped'."
        ),
    )
    counts: dict[str, int] = Field(
        default_factory=dict, description="How many rows each copied item produced."
    )


class OfferingCreate(Wire):
    term_id: int
    course_id: int


class OfferingRead(Wire):
    id: int
    term_id: int
    course: Reference | None = None
    session_count: int = Field(default=0, description="Sessions this offering expands to.")


class SessionTemplateCreate(Wire):
    offering_id: int
    kind: SessionKind = SessionKind.LECTURE
    duration_slots: int = Field(ge=1)
    per_week: int = Field(ge=1)
    split_per_attendee: bool = Field(
        default=False,
        description="When true each attending group gets its own parallel sessions — "
        "how one lab becomes three.",
    )
    attendee_ids: list[int] = Field(min_length=1)
    instructor_ids: list[int] = Field(default_factory=list)
    required_feature_ids: list[int] = Field(default_factory=list)


class SessionTemplateUpdate(Wire):
    """What can change about a component after it has been created.

    **Multiplicity only.** ``kind``, ``duration_slots``, ``instructor_ids`` and
    ``required_feature_ids`` are absent deliberately: those are *copied* into each
    session so a session can diverge from its template, and there is no honest way to
    propagate a change to them. Overwriting would revert deliberate per-session edits;
    not overwriting would leave a template and its sessions silently disagreeing. To
    change the shape of a component, delete it and add it again.

    What is here is what reconciliation can act on: how many, and taught to whom.
    """

    per_week: int | None = Field(default=None, ge=1)
    split_per_attendee: bool | None = None
    attendee_ids: list[int] | None = Field(default=None, min_length=1)


class SessionTemplateRead(Wire):
    id: int
    offering_id: int
    kind: SessionKind
    duration_slots: int
    per_week: int
    split_per_attendee: bool
    attendees: list[Reference] = Field(default_factory=list)
    instructors: list[Reference] = Field(default_factory=list)
    required_features: list[Reference] = Field(default_factory=list)
    session_count: int = 0


class FeatureCount(Wire):
    """How many of one required feature a session needs, where the number matters.

    A list of these rather than a map, because JSON object keys are strings and a feature is
    an id: a map would arrive in Swift as `[String: Int]` and be parsed back by hand.
    """

    feature_id: int
    count: int = Field(ge=1, description="'This lab needs 30 workstations' is 30.")


class SessionUpdate(Wire):
    """The shape of one session, which may diverge from its pattern (5.2 D2).

    **Who attends is not here, and never will be.** It is the session's identity: expansion
    matches sessions to their pattern by who attends them, and a session edited to different
    attendees is mistaken for another — measured, the next expansion deleted the wrong one and
    left a placement on a stranger. Change the pattern instead. Sending an identity field is a
    422 with that sentence, and any other unknown field is a 422 too: a field the engine
    ignored is an edit the person believes happened.
    """

    model_config = ConfigDict(from_attributes=True, extra="forbid")

    kind: SessionKind | None = None
    duration_slots: int | None = Field(default=None, ge=1)
    instructor_ids: list[int] | None = None
    required_feature_ids: list[int] | None = None
    required_counts: list[FeatureCount] | None = Field(
        default=None,
        description="Replaces every count. Each must be for a feature in "
        "`required_feature_ids` as the edit leaves it.",
    )
    week_pattern: WeekPattern | None = None

    @model_validator(mode="before")
    @classmethod
    def _identity_is_not_editable_here(cls, data: Any) -> Any:
        if isinstance(data, dict):
            for field, reason in SESSION_IDENTITY.items():
                if field in data:
                    raise ValueError(f"{field}: {reason}")
        return data


class SessionRead(Wire):
    id: int
    offering_id: int
    template_id: int | None = Field(
        default=None,
        description="The pattern that generated this session. Never null through the API; "
        "nullable only as the backstop of a deleted pattern.",
    )
    course: Reference | None = None
    kind: SessionKind
    duration_slots: int
    occurrence: int
    attendees: list[Reference] = Field(default_factory=list)
    instructors: list[Reference] = Field(default_factory=list)
    required_features: list[Reference] = Field(default_factory=list)
    required_counts: list[FeatureCount] = Field(default_factory=list)
    week_pattern: WeekPattern = WeekPattern.EVERY_WEEK
    headcount: int = 0


class EditConsequence(Wire):
    """What a session edit does to one draft that places the session."""

    timetable: Reference
    added: list[Violation] = Field(
        default_factory=list,
        description="Hard violations the edit creates in this draft. Empty means it breaks "
        "nothing here — and the draft is still listed, because which drafts an edit reaches "
        "is itself what the person needs to know.",
    )


class SessionEditReport(Wire):
    """A session edit, previewed or made.

    The preview and the edit are one code path: `dry_run=true` makes the edit inside a
    savepoint, judges every draft, and rolls it back. A session is term data, so the edit
    reaches **every** draft that places it, and all of them are reported.
    """

    session: SessionRead
    consequences: list[EditConsequence] = Field(default_factory=list)
    committed: bool = Field(description="False for a dry run: nothing was written.")
    breaks_anything: bool = Field(
        default=False,
        description="Whether any draft gains a hard violation. False means the client can "
        "commit straight away with no question asked (5.2 D10).",
    )


class UnavailabilityCreate(Wire):
    kind: UnavailabilityKind
    subject_id: int = Field(description="Instructor or room id, per kind.")
    slots: list[int] = Field(min_length=1, description="Week-absolute slot indices.")
    reason: str = ""
    is_hard: bool = Field(
        default=True,
        description="False means 'would rather not' — a preference the solver may break.",
    )
    weight: int = Field(default=1, ge=1, description="Cost of ignoring it. Unused when hard.")


class UnavailabilityRead(Wire):
    kind: UnavailabilityKind
    subject_id: int
    slot: int
    reason: str
    is_hard: bool = True
    weight: int = 1
