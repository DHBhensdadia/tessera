"""What a change breaks that was not broken before — plan 5.2, D1 and D3."""

from __future__ import annotations

from dataclasses import replace

from hypothesis import given
from hypothesis import strategies as st

from tessera.domain.ids import SessionId
from tessera.domain.validation import Violation, from_one_side, introduced, validate
from tests.domain.validation.generated import Instance, instances
from tests.domain.validation.institution import HALL, LAB_A, LAB_B, LECTURE, Institution
from tests.domain.validation.test_properties import THOROUGH, snapshot_of


def broken(
    rule: str = "room_fits_group",
    message: str = "m",
    session: int = 1,
    other: int | None = None,
    also: tuple[int, ...] = (),
    units: int = 1,
) -> Violation:
    return Violation(
        rule=rule,
        message=message,
        session_id=SessionId(session),
        conflicting_session_id=SessionId(other) if other is not None else None,
        involved=tuple(SessionId(i) for i in also),
        units=units,
    )


class TestIntroduced:
    def test_what_was_already_there_is_not_news(self) -> None:
        old = broken()

        assert introduced([old], [old]) == ()

    def test_what_was_not_is(self) -> None:
        new = broken(session=2)

        assert introduced([broken()], [broken(), new]) == (new,)

    def test_a_preference_is_never_news(self) -> None:
        assert introduced([], [replace(broken(), is_hard=False, weight=5)]) == ()

    def test_an_invariant_broken_differently_is(self) -> None:
        """The same rule about the same session, and a different person cannot come."""
        new = broken("availability_respected", "Instructor 2 is unavailable")

        assert introduced([broken("availability_respected", "Instructor 1 is unavailable")], [new])

    def test_a_days_rule_broken_less_is_not(self) -> None:
        """Five hours in a row became four, about fewer sessions. The sentence changed, the
        sessions changed, and it got better."""
        before = broken("limit_consecutive_slots", "5 hours", 1, also=(1, 2, 3), units=2)
        after = broken("limit_consecutive_slots", "4 hours", 1, also=(1, 2), units=1)

        assert introduced([before], [after]) == ()

    def test_a_days_rule_broken_more_is(self) -> None:
        before = broken("limit_consecutive_slots", "4 hours", 1, also=(1, 2), units=1)
        worse = broken("limit_consecutive_slots", "5 hours", 1, also=(1, 2), units=2)
        wider = broken("limit_consecutive_slots", "4 hours", 1, also=(1, 2, 3), units=1)

        assert introduced([before], [worse]) == (worse,)
        assert introduced([before], [wider]) == (wider,)


class TestFromOneSide:
    def test_a_clash_is_said_once_and_names_the_other_block(self) -> None:
        clashing = validate(Institution().moved(LAB_B, at=2).snapshot()).hard
        assert len(clashing) == 2, "the validator tells both sides"

        (mine,) = from_one_side(LAB_A, clashing)
        (theirs,) = from_one_side(LAB_B, clashing)

        assert (mine.session_id, mine.conflicting_session_id) == (LAB_A, LAB_B)
        assert (theirs.session_id, theirs.conflicting_session_id) == (LAB_B, LAB_A)

    def test_two_clashes_with_one_block_are_two(self) -> None:
        """Two people both teaching both sessions: one clash each, in each direction."""
        both = [
            broken("instructor_not_double_booked", f"Instructor {who}", mine, other)
            for who in (1, 2)
            for mine, other in ((1, 2), (2, 1))
        ]

        assert [v.message for v in from_one_side(SessionId(1), both)] == [
            "Instructor 1",
            "Instructor 2",
        ]

    def test_something_only_said_from_the_other_side_is_kept(self) -> None:
        """A hard rule between named sessions is filed against the lowest id and has no
        mirror image to prefer."""
        rule = broken("not_overlap", session=1, other=2)

        assert from_one_side(SessionId(2), [rule]) == (rule,)


@given(instances(), st.data())
@THOROUGH
def test_the_same_term_with_another_timetable_in_it(
    instance: Instance, data: st.DataObject
) -> None:
    """`placing` and `without` rebuild only the occupancy indexes. Anything they forgot would
    be a validator quietly judging a different timetable, so they are compared with a
    snapshot built from nothing."""
    snapshot = snapshot_of(instance)
    if not instance.assignments:
        return
    gone = data.draw(st.sampled_from(instance.assignments))
    rest = [a for a in instance.assignments if a is not gone]

    assert snapshot.without(gone.session_id) == snapshot_of(replace(instance, assignments=rest))
    assert snapshot.placing(snapshot.placements.values()) == snapshot


@given(instances(), st.data())
@THOROUGH
def test_nothing_new_means_nothing_got_worse(instance: Instance, data: st.DataObject) -> None:
    """The claim both callers rely on: an edit or a move with nothing introduced cannot turn a
    valid timetable into an invalid one, and anything introduced is really there."""
    snapshot = snapshot_of(instance)
    if not instance.assignments:
        return
    target = data.draw(st.sampled_from(instance.assignments))
    moved = target.model_copy(
        update={"start_slot": data.draw(st.integers(0, instance.grid.slot_count - 1))}
    )
    after = snapshot_of(
        replace(
            instance,
            assignments=[moved if a is target else a for a in instance.assignments],
        )
    )
    was, now = validate(snapshot), validate(after)
    new = introduced(was.hard, now.hard)

    assert set(new) <= set(now.hard)
    if was.is_feasible:
        assert set(new) == set(now.hard)
    assert introduced(now.hard, now.hard) == ()


def test_a_good_week_stays_good() -> None:
    """The hand-built week moved legally, so the property above is not only about wreckage."""
    week = Institution()
    moved = week.moved(LECTURE, to=HALL, at=8)

    assert introduced(validate(week.snapshot()).hard, validate(moved.snapshot()).hard) == ()
