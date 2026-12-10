"""Moving a placed session: the one write path — plan 5.2 D3."""

from __future__ import annotations

import pytest
from sqlalchemy.orm import Session as DbSession

from tessera.domain.constraints import ConstraintKind, ConstraintTarget, TargetKind
from tessera.domain.timetable import TimetableStatus
from tessera.repository import constraints as constraints_repo
from tessera.repository import placements as repo
from tessera.repository import structure as structure_repo
from tessera.repository import timetables as timetables_repo
from tessera.repository.errors import (
    ConflictError,
    IllegalMoveError,
    InvalidReferenceError,
    NotFoundError,
)
from tests.repository.authored import Term, a_draft, hard_now

# The grid is sixteen half-hour slots a day with lunch at 8 and 9; a lecture is two slots.
TUESDAY = 16
WEDNESDAY = 32


def placed(db: DbSession, timetable_id: int) -> list[int]:
    return [int(a.id or 0) for a in timetables_repo.assignments_of(db, timetable_id)]


class TestALegalMove:
    def test_to_another_time(self, db: DbSession, autumn: Term) -> None:
        draft = a_draft(db, autumn, 0, TUESDAY)
        first, _ = placed(db, draft)

        moved = repo.move(db, first, start_slot=WEDNESDAY)

        assert moved.start_slot == WEDNESDAY
        assert moved.room_id == autumn.room_ids[0], "the room was not asked about"
        assert repo.get(db, first) == moved

    def test_to_another_room(self, db: DbSession, autumn: Term) -> None:
        draft = a_draft(db, autumn, 0)
        (only,) = placed(db, draft)

        moved = repo.move(db, only, room_id=autumn.room_ids[1])

        assert (moved.start_slot, moved.room_id) == (0, autumn.room_ids[1])

    def test_out_of_a_clash(self, db: DbSession, autumn: Term) -> None:
        draft = a_draft(db, autumn, 0, 0)
        assert hard_now(db, autumn, draft)

        repo.move(db, placed(db, draft)[1], start_slot=TUESDAY)

        assert hard_now(db, autumn, draft) == []

    def test_it_stays_pinned(self, db: DbSession, autumn: Term) -> None:
        draft = a_draft(db, autumn, 0)
        (only,) = placed(db, draft)
        repo.pin(db, only, pinned=True)

        assert repo.move(db, only, start_slot=TUESDAY).is_pinned


class TestAMoveTheValidatorRefuses:
    def test_onto_something_else(self, db: DbSession, autumn: Term) -> None:
        draft = a_draft(db, autumn, 0, TUESDAY)
        first, _ = placed(db, draft)

        with pytest.raises(IllegalMoveError) as refused:
            repo.move(db, first, start_slot=TUESDAY)

        assert {v.rule for v in refused.value.violations} == {
            "room_not_double_booked",
            "instructor_not_double_booked",
            "group_not_double_booked",
        }
        assert refused.value.message == refused.value.violations[0].message
        assert repo.get(db, first).start_slot == 0, "and nothing was written"

    @pytest.mark.parametrize(
        ("start", "why"), [(7, "break"), (15, "end of day"), (500, "outside a week")]
    )
    def test_to_where_the_day_will_not_hold_it(
        self,
        db: DbSession,
        autumn: Term,
        start: int,
        why: str,
    ) -> None:
        (only,) = placed(db, a_draft(db, autumn, 0))

        with pytest.raises(IllegalMoveError, match=why):
            repo.move(db, only, start_slot=start)

    def test_into_a_room_too_small(
        self,
        db: DbSession,
        autumn: Term,
    ) -> None:
        cupboard = structure_repo.create_room(db, name="Cupboard", capacity=5)
        (only,) = placed(db, a_draft(db, autumn, 0))

        with pytest.raises(IllegalMoveError, match="Cupboard seats 5"):
            repo.move(db, only, room_id=int(cupboard.id or 0))

    def test_past_a_hard_rule_about_a_person(
        self,
        db: DbSession,
        autumn: Term,
    ) -> None:
        """*Prof. Sharma, at most three slots in a row* — hard, and narrowed to one person.

        `validate_move` leaves these out so that a drag stays cheap, and alone it let this
        move be **saved**: the timetable was then one the validator called invalid.
        """
        constraints_repo.create_constraint(
            db,
            autumn.term_id,
            kind=ConstraintKind.LIMIT_CONSECUTIVE_SLOTS,
            is_hard=True,
            targets=[ConstraintTarget(kind=TargetKind.INSTRUCTOR, id=autumn.instructor_id)],
            params={"slots": 3},
        )
        draft = a_draft(db, autumn, 0, TUESDAY)

        with pytest.raises(IllegalMoveError, match="4 hours in a row"):
            repo.move(db, placed(db, draft)[1], start_slot=2)

        assert hard_now(db, autumn, draft) == []

    def test_but_not_one_that_makes_a_broken_rule_better(
        self,
        db: DbSession,
        autumn: Term,
    ) -> None:
        """Six in a row, and at most three allowed. Taking one lecture away leaves four, which
        is still too many — and refusing it would leave no way out but one perfect move."""
        constraints_repo.create_constraint(
            db,
            autumn.term_id,
            kind=ConstraintKind.LIMIT_CONSECUTIVE_SLOTS,
            is_hard=True,
            targets=[ConstraintTarget(kind=TargetKind.INSTRUCTOR, id=autumn.instructor_id)],
            params={"slots": 3},
        )
        draft = a_draft(db, autumn, 0, 2, 4)

        assert repo.move(db, placed(db, draft)[2], start_slot=TUESDAY).start_slot == TUESDAY
        assert len(hard_now(db, autumn, draft)) == 1, "still broken, by two fewer"

    def test_to_where_it_already_is_is_not_a_move(
        self,
        db: DbSession,
        autumn: Term,
    ) -> None:
        """Pressing Return on an unchanged field, on a block that is already in trouble."""
        draft = a_draft(db, autumn, 0, 0)
        first, _ = placed(db, draft)

        assert repo.move(db, first, start_slot=0).start_slot == 0


class TestRooms:
    def test_one_that_does_not_exist(self, db: DbSession, autumn: Term) -> None:
        (only,) = placed(db, a_draft(db, autumn, 0))

        with pytest.raises(InvalidReferenceError):
            repo.move(db, only, room_id=999)

    def test_one_belonging_to_another_institution(
        self,
        db: DbSession,
        autumn: Term,
    ) -> None:
        """The foreign key is satisfied and the validator was never given the room, so
        nothing else would notice."""
        other = structure_repo.create_institution(db, name="Elsewhere")
        building = structure_repo.create_building(
            db, institution_id=int(other.id or 0), name="Their building"
        )
        theirs = structure_repo.create_room(
            db, building_id=int(building.id or 0), name="Their hall", capacity=500
        )
        (only,) = placed(db, a_draft(db, autumn, 0))

        with pytest.raises(InvalidReferenceError):
            repo.move(db, only, room_id=int(theirs.id or 0))


class TestPinning:
    def test_held_and_released(self, db: DbSession, autumn: Term) -> None:
        (only,) = placed(db, a_draft(db, autumn, 0))

        assert repo.pin(db, only, pinned=True).is_pinned
        assert not repo.pin(db, only, pinned=False).is_pinned

    def test_a_block_in_trouble_can_be_pinned(
        self,
        db: DbSession,
        autumn: Term,
    ) -> None:
        """*"This one stays; move the others."*"""
        first, _ = placed(db, a_draft(db, autumn, 0, 0))

        assert repo.pin(db, first, pinned=True).is_pinned


class TestOnlyInADraft:
    @pytest.mark.parametrize("status", [TimetableStatus.PUBLISHED, TimetableStatus.ARCHIVED])
    def test_neither_moved_nor_pinned(
        self,
        db: DbSession,
        autumn: Term,
        status: TimetableStatus,
    ) -> None:
        draft = a_draft(db, autumn, 0, name="Final")
        (only,) = placed(db, draft)
        timetables_repo.update_timetable(db, draft, changes={"status": status})

        with pytest.raises(ConflictError, match=f"'Final' is {status.value}"):
            repo.move(db, only, start_slot=TUESDAY)
        with pytest.raises(ConflictError, match=f"'Final' is {status.value}"):
            repo.pin(db, only, pinned=True)

    def test_a_placement_that_is_not_there(self, db: DbSession) -> None:
        with pytest.raises(NotFoundError):
            repo.move(db, 999, start_slot=0)
        with pytest.raises(NotFoundError):
            repo.pin(db, 999, pinned=True)
        with pytest.raises(NotFoundError):
            repo.get(db, 999)
