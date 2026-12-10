"""Editing a session that is already placed — plan 5.2, D1 and D2.

Until 5.2 any edit to a placed session was refused (#56), so that a published timetable could
not become quietly invalid. That reason still holds for a published or archived timetable and
the refusal is kept there. In a draft the edit is allowed and is never quiet: it says what it
breaks, in every draft that places the session, before it is made.
"""

from __future__ import annotations

from typing import Any

import pytest
from sqlalchemy.orm import Session as DbSession

from tessera.domain import entities as d
from tessera.domain.timetable import TimetableStatus
from tessera.repository import models as m
from tessera.repository import people as people_repo
from tessera.repository import sessions as repo
from tessera.repository import timetables as timetables_repo
from tessera.repository.errors import ConflictError, InvalidReferenceError, RuleViolationError
from tests.repository.authored import Term, a_draft, hard_now


def a_teacher(db: DbSession, name: str = "Dr. Rao") -> int:
    made = people_repo.create_instructor(db, name=name)
    assert made.id is not None
    return int(made.id)


class TestInADraft:
    def test_an_edit_that_breaks_nothing_is_made_and_the_draft_is_still_named(
        self, db: DbSession, autumn: Term
    ) -> None:
        """Which drafts an edit reaches is itself what the person is told."""
        a_draft(db, autumn, 0, 16, 32, name="Monday-heavy")

        edit = repo.update_session(
            db, autumn.session_ids[0], changes={"instructor_ids": [a_teacher(db)]}
        )

        assert edit.committed
        assert not edit.breaks_anything
        assert [(c.timetable_name, c.added) for c in edit.consequences] == [("Monday-heavy", ())]

    def test_an_edit_that_breaks_something_says_what_and_where(
        self, db: DbSession, autumn: Term
    ) -> None:
        """Two drafts; the longer lecture runs into the next one in only the first."""
        tight = a_draft(db, autumn, 0, 2, 32, name="Tight")
        loose = a_draft(db, autumn, 0, 16, 32, name="Loose")
        first, second = autumn.session_ids[:2]

        edit = repo.update_session(db, first, changes={"duration_slots": 4})

        added = {c.timetable_name: c.added for c in edit.consequences}
        assert added["Loose"] == ()
        assert {v.rule for v in added["Tight"]} == {
            "room_not_double_booked",
            "instructor_not_double_booked",
            "group_not_double_booked",
        }
        assert {v.conflicting_session_id for v in added["Tight"]} == {second}
        assert hard_now(db, autumn, tight), "committed: the validator agrees it is broken"
        assert hard_now(db, autumn, loose) == []

    def test_each_clash_is_said_once_from_the_edited_sessions_side(
        self, db: DbSession, autumn: Term
    ) -> None:
        """The validator reports both sides of a clash. Asking somebody to confirm the same
        clash twice, worded in two directions, reads as two problems."""
        a_draft(db, autumn, 0, 2)
        first = autumn.session_ids[0]

        (draft,) = repo.update_session(db, first, changes={"duration_slots": 4}).consequences

        assert [v.session_id for v in draft.added] == [first] * 3

    def test_a_clash_that_was_already_there_is_not_news(self, db: DbSession, autumn: Term) -> None:
        a_draft(db, autumn, 0, 0)

        edit = repo.update_session(
            db, autumn.session_ids[0], changes={"kind": d.SessionKind.TUTORIAL}
        )

        assert not edit.breaks_anything

    def test_the_same_rule_broken_by_somebody_else_is_news(
        self, db: DbSession, autumn: Term
    ) -> None:
        """Both lecturers are away at nine. Swapping one for the other breaks the same rule
        about the same session, and is still a new problem — with a different person."""
        other = a_teacher(db)
        for instructor in (autumn.instructor_id, other):
            db.add(m.Unavailability(term_id=autumn.term_id, instructor_id=instructor, slot=0))
        db.flush()
        a_draft(db, autumn, 0)

        edit = repo.update_session(db, autumn.session_ids[0], changes={"instructor_ids": [other]})

        (draft,) = edit.consequences
        assert [v.rule for v in draft.added] == ["availability_respected"]
        assert str(other) in draft.added[0].message


class TestWhatPeopleHaveBeenGiven:
    @pytest.mark.parametrize("status", [TimetableStatus.PUBLISHED, TimetableStatus.ARCHIVED])
    def test_it_does_not_change_underneath_them(
        self, db: DbSession, autumn: Term, status: TimetableStatus
    ) -> None:
        final = a_draft(db, autumn, 0, 16, 32, name="Final")
        timetables_repo.update_timetable(db, final, changes={"status": status})

        with pytest.raises(ConflictError, match=f"'Final' is {status.value}") as refused:
            repo.update_session(db, autumn.session_ids[0], changes={"duration_slots": 4})

        assert "Duplicate the term" in refused.value.message
        assert refused.value.blockers == {status.value: 1}
        assert repo.get_session(db, autumn.session_ids[0]).duration_slots == 2

    def test_one_published_timetable_is_enough_among_drafts(
        self, db: DbSession, autumn: Term
    ) -> None:
        a_draft(db, autumn, 0, 16, 32)
        final = a_draft(db, autumn, 0, 16, 32, name="Final")
        timetables_repo.update_timetable(db, final, changes={"status": TimetableStatus.PUBLISHED})

        with pytest.raises(ConflictError, match="'Final' is published"):
            repo.update_session(db, autumn.session_ids[0], changes={"duration_slots": 4})

    def test_a_published_timetable_that_does_not_place_it_does_not_matter(
        self, db: DbSession, autumn: Term
    ) -> None:
        final = a_draft(db, autumn, 0, name="Final")
        timetables_repo.update_timetable(db, final, changes={"status": TimetableStatus.PUBLISHED})

        assert repo.update_session(
            db, autumn.session_ids[1], changes={"duration_slots": 4}
        ).committed

    def test_the_reason_is_available_before_anybody_tries(
        self, db: DbSession, autumn: Term
    ) -> None:
        """The inspector greys the fields out and says why, in the refusal's own words."""
        draft = a_draft(db, autumn, 0)
        placing = repo.placed_in(db, autumn.session_ids[0])
        assert [t.id for t in placing] == [draft]
        assert repo.edit_refusal(placing) is None

        timetables_repo.update_timetable(db, draft, changes={"status": TimetableStatus.PUBLISHED})

        reason = repo.edit_refusal(repo.placed_in(db, autumn.session_ids[0]))
        with pytest.raises(ConflictError) as refused:
            repo.update_session(db, autumn.session_ids[0], changes={"duration_slots": 4})
        assert reason == refused.value.message


class TestADryRun:
    def test_it_says_exactly_what_the_edit_will_and_changes_nothing(
        self, db: DbSession, autumn: Term
    ) -> None:
        a_draft(db, autumn, 0, 2)
        db.commit()
        before = repo.get_session(db, autumn.session_ids[0])
        changes: dict[str, Any] = {"duration_slots": 4, "instructor_ids": [a_teacher(db)]}
        db.commit()

        preview = repo.update_session(db, autumn.session_ids[0], changes=changes, dry_run=True)

        assert not preview.committed
        assert preview.session.duration_slots == 4, "it shows how the session would read"
        db.expire_all()
        assert repo.get_session(db, autumn.session_ids[0]) == before

        real = repo.update_session(db, autumn.session_ids[0], changes=changes)
        assert (real.session, real.consequences) == (preview.session, preview.consequences)

    def test_an_edit_refused_halfway_is_not_left_half_made(
        self, db: DbSession, autumn: Term
    ) -> None:
        """The instructor is real and the feature is not, so by the time it is refused the
        instructor has already been written."""
        before = repo.get_session(db, autumn.session_ids[0])

        with pytest.raises(InvalidReferenceError):
            repo.update_session(
                db,
                autumn.session_ids[0],
                changes={"instructor_ids": [a_teacher(db)], "required_feature_ids": [999]},
            )

        assert repo.get_session(db, autumn.session_ids[0]) == before
        assert repo.update_session(
            db, autumn.session_ids[0], changes={"duration_slots": 3}
        ).committed


class TestWhatCanBeEdited:
    @pytest.mark.parametrize("field", sorted(d.SESSION_IDENTITY))
    def test_identity_is_refused_with_the_reason(
        self, db: DbSession, autumn: Term, field: str
    ) -> None:
        with pytest.raises(RuleViolationError) as refused:
            repo.update_session(db, autumn.session_ids[0], changes={field: [1]})

        assert refused.value.field == field
        assert refused.value.message == d.SESSION_IDENTITY[field]

    def test_a_field_it_does_not_know_is_not_ignored(self, db: DbSession, autumn: Term) -> None:
        with pytest.raises(RuleViolationError, match="no editable field 'colour'"):
            repo.update_session(db, autumn.session_ids[0], changes={"colour": "red"})

    def test_every_shape_field_edits_and_reads_back(
        self, db: DbSession, autumn: Term, features: dict[str, m.Feature]
    ) -> None:
        """Exit test clause 2. Counts and week pattern had no way in before this."""
        computers = features["computers"].id
        teacher = a_teacher(db)

        repo.update_session(
            db,
            autumn.session_ids[0],
            changes={
                "kind": d.SessionKind.LAB,
                "duration_slots": 3,
                "instructor_ids": [teacher],
                "required_feature_ids": [computers],
                "required_counts": {computers: 30},
                "week_pattern": d.WeekPattern.ODD_WEEKS,
            },
        )
        db.commit()
        db.expire_all()

        block = repo.get_session(db, autumn.session_ids[0])
        read = {field: getattr(block, field) for field in d.SESSION_SHAPE}
        assert read == {
            "kind": d.SessionKind.LAB,
            "duration_slots": 3,
            "instructor_ids": {teacher},
            "required_features": {computers},
            "required_counts": {computers: 30},
            "week_pattern": d.WeekPattern.ODD_WEEKS,
        }

    def test_a_field_sent_as_nothing_is_not_changed(self, db: DbSession, autumn: Term) -> None:
        """`{"duration_slots": null}` reached `int(None)` and was a 500."""
        before = repo.get_session(db, autumn.session_ids[0])

        edit = repo.update_session(db, autumn.session_ids[0], changes=dict.fromkeys(repo.EDITABLE))

        assert edit.session == before

    def test_everybody_can_be_taken_off_it(self, db: DbSession, autumn: Term) -> None:
        """Empty is a value and `None` is an absence, and the two must not be confused."""
        edit = repo.update_session(db, autumn.session_ids[0], changes={"instructor_ids": []})

        assert edit.session.instructor_ids == frozenset()

    def test_a_count_for_a_feature_it_does_not_need_is_refused(
        self, db: DbSession, autumn: Term, features: dict[str, m.Feature]
    ) -> None:
        # The whole sentence: a person is shown this, and it once came wrapped in Pydantic's
        # own report, with the input and a link to its documentation.
        with pytest.raises(
            ConflictError, match=r"^counts given for features not required: \[\d+\]$"
        ):
            repo.update_session(
                db,
                autumn.session_ids[0],
                changes={"required_counts": {features["computers"].id: 30}},
            )

    def test_dropping_a_feature_takes_its_count_with_it(
        self, db: DbSession, autumn: Term, features: dict[str, m.Feature]
    ) -> None:
        """Otherwise dropping it fails on a count the person never mentioned."""
        projector, computers = features["projector"].id, features["computers"].id
        repo.update_session(
            db,
            autumn.session_ids[0],
            changes={
                "required_feature_ids": [projector, computers],
                "required_counts": {projector: 1, computers: 30},
            },
        )

        edit = repo.update_session(
            db, autumn.session_ids[0], changes={"required_feature_ids": [projector]}
        )

        assert edit.session.required_counts == {projector: 1}


def test_every_field_of_a_session_has_been_decided_about() -> None:
    """Exit test clause 1, the engine's half: a field added to `Session` is either what the
    session is or what it is like, and nobody can add one without saying which."""
    identity, shape = set(d.SESSION_IDENTITY), set(d.SESSION_SHAPE)

    assert identity | shape == set(d.Session.model_fields)
    assert not identity & shape
