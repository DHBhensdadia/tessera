"""Everything the inspector says about one block, read from one snapshot (5.2 D4, D5).

Here rather than in a router for the reason the grid is (#311): it is a reading of the domain
that a file export may want too, and `tessera.export` may not touch SQLAlchemy, so what the
database knows — names, which timetables place the session — is the route's to add.

**A block's cost is its exact marginal.** The penalty the validator files against a session is
a filing convention: three idle hours on a Tuesday are filed against the first session that
day. Measured on a solved department-sized term, that number agreed with what removing the
session would save for 12 sessions of 500; 168 that cost something would have read as free,
and 110 would have read as costing something when removing them makes the timetable *worse*
(plan 5.2 §1c). So the number shown is the timetable judged twice, with and without this
placement, and the difference is exact by construction. It is never a share — marginals do not
add up across blocks, and the panel labels it as what removing this block would change.

**Then every violation it is involved in**, at full cost, by `Violation.involved` rather than
by where the violation was filed. That is the list a person can act on: *"Group CE Y1 A has
three idle hours on Tuesday, shared by four sessions"*.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
from typing import TYPE_CHECKING

from tessera.domain.constraints import Constraint, ConstraintScope, TargetKind
from tessera.domain.validation import (
    Placement,
    Report,
    Snapshot,
    Violation,
    from_one_side,
    validate,
)

if TYPE_CHECKING:
    from collections.abc import Sequence

    from tessera.domain.ids import SessionId

__all__ = ["Applies", "Because", "Inspection", "applying", "inspect"]


class Because(StrEnum):
    """How a rule comes to apply to a session — the panel's grouping (5.2 D8).

    In this order, which is also how close the rule is to the block: a rule naming it is the
    person's own and is edited in the panel; one narrowed to something it involves is a rule
    about that thing; a term-wide one is about everyone.
    """

    NAMED = "named"
    COURSE = "course"
    INSTRUCTOR = "instructor"
    GROUP = "group"
    ROOM = "room"
    TERM = "term"


_NARROWED_BY: dict[TargetKind, Because] = {
    TargetKind.COURSE: Because.COURSE,
    TargetKind.INSTRUCTOR: Because.INSTRUCTOR,
    TargetKind.GROUP: Because.GROUP,
    TargetKind.ROOM: Because.ROOM,
}


@dataclass(frozen=True, slots=True)
class Applies:
    """One rule that applies to the session, and through what."""

    constraint: Constraint
    because: Because
    through: tuple[int, ...] = ()
    """The course, instructors, groups or room the rule names that this session involves.
    Empty for a rule naming the session itself and for a term-wide one."""


@dataclass(frozen=True, slots=True)
class Inspection:
    """What is true of one session in one timetable."""

    session_id: SessionId
    placement: Placement | None
    hard: tuple[Violation, ...]
    """Hard violations this session is involved in, each clash once and from this session's
    side, so *"already taken by MA101"* names the other block."""

    involved: tuple[Violation, ...]
    """Soft violations this session is involved in, at full cost. `is_shared` on each says
    whether it is this block's alone."""

    marginal: int | None
    """What removing this placement would save: the penalty with it, minus the penalty
    without it. Negative when the timetable would be *worse* without it. `None` when the
    session is not placed in this timetable, where there is nothing to remove."""

    penalty: int
    """The timetable's whole penalty, so the marginal can be read against it."""

    applies: tuple[Applies, ...]


def inspect(
    snapshot: Snapshot,
    session_id: SessionId,
    constraints: Sequence[Constraint],
    *,
    report: Report | None = None,
) -> Inspection:
    """Inspect one session of a timetable.

    `report` is the timetable's validation if the caller already has it, which saves one of
    the two validator passes this costs. `constraints` is the term's whole rulebook, disabled
    rules included: the snapshot holds only enabled ones, and a rule switched off that names
    this block is still the person's rule and is listed as off rather than vanishing.

    Raises `KeyError` for a session not in the term, which the route has already refused.
    """
    if session_id not in snapshot.sessions:
        raise KeyError(session_id)
    found = report if report is not None else validate(snapshot)
    placement = snapshot.placements.get(session_id)

    marginal = None
    if placement is not None:
        marginal = found.penalty - validate(snapshot.without(session_id)).penalty

    return Inspection(
        session_id=session_id,
        placement=placement,
        hard=from_one_side(session_id, (v for v in found.hard if session_id in v.involved)),
        involved=tuple(v for v in found.violations if not v.is_hard and session_id in v.involved),
        marginal=marginal,
        penalty=found.penalty,
        applies=applying(snapshot, session_id, constraints),
    )


def applying(
    snapshot: Snapshot, session_id: SessionId, constraints: Sequence[Constraint]
) -> tuple[Applies, ...]:
    """Every rule that applies to this session, grouped by how and closest first.

    The same reading the evaluators make of a rule's targets (`rules._per_subject`), and it
    has to be the same, or the panel would list a rule the validator never charges. A session
    target is the session; a rule with no targets is the whole term; a global rule narrowed
    to other people does not apply and is not listed. **A group target is matched by leaf**,
    because the validator and the solver both index groups that way: a rule narrowed to a
    parent group covers nothing there, and so it does not apply here either. Whether it
    should is BACKLOG's question (`objective.py` records it), not one for this panel to
    answer differently.
    """
    session = snapshot.sessions[session_id]
    placement = snapshot.placements.get(session_id)
    involves: dict[TargetKind, set[int]] = {
        TargetKind.COURSE: (
            {int(snapshot.course_of[session_id])} if session_id in snapshot.course_of else set()
        ),
        TargetKind.INSTRUCTOR: {int(i) for i in session.instructor_ids},
        TargetKind.GROUP: {int(g) for g in snapshot.leaves(session)},
        TargetKind.ROOM: {int(placement.room_id)} if placement is not None else set(),
    }

    found: list[Applies] = []
    for constraint in constraints:
        if session_id in constraint.target_ids:
            found.append(Applies(constraint, Because.NAMED))
            continue
        if not constraint.targets:
            if constraint.kind.scope is ConstraintScope.GLOBAL:
                found.append(Applies(constraint, Because.TERM))
            continue
        for kind, because in _NARROWED_BY.items():
            through = {t.id for t in constraint.targets if t.kind is kind} & involves[kind]
            if through:
                found.append(Applies(constraint, because, tuple(sorted(through))))
                break

    order = list(Because)
    return tuple(sorted(found, key=lambda a: (order.index(a.because), int(a.constraint.id or 0))))
