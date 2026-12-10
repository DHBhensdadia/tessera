"""Changing where one session sits: the one write path every way of moving a block uses.

5.2 un-pends `PATCH /assignments` so the inspector can move a block without dragging it; 5.4's
drop calls the same route, and 5.6 wraps these functions in commands. Keeping every write to a
placement here is what lets 5.6 do that by wrapping two functions rather than by finding writes
scattered through routers (plan 5.2 D3).

**A move the validator refuses is refused.** The client has no legality code (#5); it asks,
and this is where the answer is enforced rather than advised. That differs on purpose from a
session *edit*, which may create violations (`sessions.update_session`): an edit records that
the world changed — the instructor really did change — and a move is a choice made inside the
timetable, which the timetable may decline.

In its own module rather than `timetables.py`, which the plan named: judging a move needs the
term loaded, `snapshot` imports `timetables` to read placements, and the write path importing
its own reader's dependency back would be a cycle.

**There is no undo yet.** 5.6 records commands; until then a move is reversed by moving it back.
"""

from __future__ import annotations

from sqlalchemy.orm import Session as DbSession

from tessera.domain.ids import RoomId, SessionId
from tessera.domain.timetable import Assignment, TimetableStatus
from tessera.domain.validation import (
    Placement,
    Snapshot,
    Violation,
    introduced,
    validate,
    validate_move,
)
from tessera.repository import mappers
from tessera.repository import models as m
from tessera.repository import snapshot as snapshot_repo
from tessera.repository.errors import ConflictError, IllegalMoveError, InvalidReferenceError
from tessera.repository.structure import _get_or_404

__all__ = ["get", "move", "pin"]


def get(session: DbSession, assignment_id: int) -> Assignment:
    """One placement, or `NotFoundError`."""
    return mappers.assignment_to_domain(_get_or_404(session, m.Assignment, assignment_id))


def _editable(timetable: m.Timetable) -> None:
    """Refuse to change a placement in anything but a draft."""
    if timetable.status != TimetableStatus.DRAFT.value:
        raise ConflictError(
            f"'{timetable.name}' is {timetable.status}, and a timetable people have been "
            "given does not change underneath them",
            blockers={timetable.status: 1},
        )


def move(
    session: DbSession,
    assignment_id: int,
    *,
    start_slot: int | None = None,
    room_id: int | None = None,
) -> Assignment:
    """Put one placed session at another time, in another room, or both.

    Refused for anything that would make the timetable invalid (`_refusals`). A move to where
    the session already is changes nothing and is not judged: a block already in trouble can
    still be pinned where it is, and pressing Return on an unchanged field is not an error.

    Raises `IllegalMoveError` with the validator's hard violations, `ConflictError` outside a
    draft, and `InvalidReferenceError` for a room the term cannot use.
    """
    row = _get_or_404(session, m.Assignment, assignment_id)
    timetable = _get_or_404(session, m.Timetable, row.timetable_id)
    _editable(timetable)

    start = row.start_slot if start_slot is None else start_slot
    room = row.room_id if room_id is None else room_id
    if (start, room) == (row.start_slot, row.room_id):
        return mappers.assignment_to_domain(row)

    term = snapshot_repo.load(session, row.term_id, seed_timetable_id=row.timetable_id)
    if RoomId(room) not in term.rooms:
        # Another institution's room, or none at all. The foreign key catches the second and
        # nothing catches the first, and the validator cannot judge a room it was not given.
        raise InvalidReferenceError("room_id", [room])

    refused = _refusals(term, SessionId(row.session_id), start, RoomId(room))
    if refused:
        raise IllegalMoveError(refused[0].message, violations=refused)

    row.start_slot = start
    row.room_id = room
    session.flush()
    return mappers.assignment_to_domain(row)


def _refusals(
    term: Snapshot, session_id: SessionId, start: int, room: RoomId
) -> tuple[Violation, ...]:
    """Every hard reason this move may not be made. Empty when it may.

    `validate_move` first, which is the drag's question and answers almost everything. It
    leaves one thing out on purpose: a hard rule narrowed to a person or a group — *Prof. Shah,
    at most three hours in a row* — is about a whole day, and checking those for every cell
    under a pointer would cost the flatness a drag depends on. **A write is made once**, so here
    the whole timetable is judged as the move would leave it, and a move that breaks such a
    rule, or breaks one further, is refused. Without this a person could save a timetable the
    validator calls invalid, from a screen that never lets them.
    """
    refused = tuple(v for v in validate_move(term, session_id, start, room).violations if v.is_hard)
    if refused:
        return refused
    moved = {**term.placements, session_id: Placement(session_id, start, room)}
    return introduced(validate(term).hard, validate(term.placing(moved.values())).hard)


def pin(session: DbSession, assignment_id: int, *, pinned: bool) -> Assignment:
    """Hold a placement where it is for any later solve, or release it.

    Not judged: pinning moves nothing, and a pin on a block that breaks a rule is how a
    person says *"this stays; move the others"* — which is 5.7's re-optimisation to honour,
    not this function's to refuse.
    """
    row = _get_or_404(session, m.Assignment, assignment_id)
    _editable(_get_or_404(session, m.Timetable, row.timetable_id))
    row.is_pinned = pinned
    session.flush()
    return mappers.assignment_to_domain(row)
