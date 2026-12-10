"""One block, inspected — plan 5.2, D4 and D5."""

from __future__ import annotations

from dataclasses import replace

import pytest
from hypothesis import given
from hypothesis import strategies as st

from tessera.domain.constraints import Constraint, ConstraintKind, TargetKind
from tessera.domain.ids import ConstraintId, SessionId
from tessera.domain.validation import validate
from tessera.export.inspection import Applies, Because, inspect
from tests.domain.validation.generated import Instance, instances
from tests.domain.validation.institution import (
    BATCH_A,
    BATCH_B,
    COMPUTING,
    LAB_A,
    LAB_B,
    LECTURE,
    TUTORIAL,
    YEAR_1,
    Institution,
)
from tests.domain.validation.test_properties import INVARIANT_KEYS, THOROUGH, snapshot_of
from tests.domain.validation.test_rules import over, rule


def numbered(*constraints: Constraint) -> tuple[Constraint, ...]:
    return tuple(
        c.model_copy(update={"id": ConstraintId(n)}) for n, c in enumerate(constraints, start=1)
    )


class TestTheMarginal:
    def test_the_block_that_makes_the_gap_and_the_one_it_is_filed_against(self) -> None:
        """Batch B: a lecture at nine, then a lab at two and a tutorial at three.

        Two idle hours, filed against the lecture. Remove the lecture and the gap is gone, so
        it costs what it is charged. Remove the *lab* and the gap gets longer: a lab that
        looks free by the filing is worth keeping, and only the marginal says so.
        """
        week = Institution().ruled(
            over(ConstraintKind.MINIMISE_GROUP_GAPS, TargetKind.GROUP, weight=8)
        )
        marginal = {s: inspect(week.snapshot(), s, ()).marginal for s in (LECTURE, LAB_B)}

        assert marginal[LECTURE] == 16
        assert marginal[LAB_B] == -8

    def test_a_block_that_is_not_placed_has_nothing_to_remove(self) -> None:
        week = Institution()
        unplaced = replace(
            week, assignments=tuple(a for a in week.assignments if a.session_id != LAB_A)
        )

        seen = inspect(unplaced.snapshot(), LAB_A, ())

        assert seen.placement is None
        assert seen.marginal is None

    def test_a_report_the_caller_has_is_believed(self) -> None:
        snapshot = Institution().snapshot()

        assert inspect(snapshot, LAB_A, (), report=validate(snapshot)) == inspect(
            snapshot, LAB_A, ()
        )

    def test_a_session_of_another_term(self) -> None:
        with pytest.raises(KeyError):
            inspect(Institution().snapshot(), SessionId(999), ())


class TestWhatIsWrong:
    def test_the_other_side_of_a_clash_and_once(self) -> None:
        clashing = Institution().moved(LAB_B, at=2).snapshot()

        (seen,) = inspect(clashing, LAB_A, ()).hard

        assert seen.conflicting_session_id == LAB_B

    def test_somebody_elses_clash_is_not_this_blocks(self) -> None:
        clashing = Institution().moved(LAB_B, at=2).snapshot()

        assert inspect(clashing, LECTURE, ()).hard == ()

    def test_a_days_cost_shows_on_every_block_in_it(self) -> None:
        """The lab that a panel reading `session_id` would call free."""
        week = (
            Institution()
            .ruled(over(ConstraintKind.MINIMISE_GROUP_GAPS, TargetKind.GROUP, weight=8))
            .snapshot()
        )

        (seen,) = inspect(week, LAB_B, ()).involved

        assert seen.session_id == LECTURE, "filed against the first block of the day"
        assert seen.cost == 16, "and shown whole, not divided"
        assert seen.is_shared


class TestWhatApplies:
    def test_closest_first(self) -> None:
        """Named, then through what the block involves, then everybody."""
        everyone, course, person, batch, named = numbered(
            over(ConstraintKind.MINIMISE_GROUP_GAPS, TargetKind.GROUP),
            over(ConstraintKind.PREFER_ROOM_STABILITY, TargetKind.COURSE, COMPUTING),
            over(ConstraintKind.MINIMISE_INSTRUCTOR_GAPS, TargetKind.INSTRUCTOR, 3),
            over(ConstraintKind.BALANCE_DAILY_LOAD, TargetKind.GROUP, BATCH_B),
            rule(ConstraintKind.SAME_DAY, LAB_A, LAB_B),
        )

        seen = inspect(Institution().snapshot(), LAB_B, (everyone, course, person, batch, named))

        assert seen.applies == (
            Applies(named, Because.NAMED),
            Applies(course, Because.COURSE, (COMPUTING,)),
            Applies(person, Because.INSTRUCTOR, (3,)),
            Applies(batch, Because.GROUP, (BATCH_B,)),
            Applies(everyone, Because.TERM),
        )

    def test_a_rule_about_other_things_is_not_listed(self) -> None:
        others = numbered(
            over(ConstraintKind.MINIMISE_INSTRUCTOR_GAPS, TargetKind.INSTRUCTOR, 1),
            over(ConstraintKind.BALANCE_DAILY_LOAD, TargetKind.GROUP, BATCH_A),
            rule(ConstraintKind.SAME_DAY, LECTURE, TUTORIAL),
        )

        assert inspect(Institution().snapshot(), LAB_B, others).applies == ()

    def test_a_lecture_to_the_year_is_reached_through_both_its_batches(self) -> None:
        (batch,) = numbered(over(ConstraintKind.BALANCE_DAILY_LOAD, TargetKind.GROUP, BATCH_A))

        (seen,) = inspect(Institution().snapshot(), LECTURE, (batch,)).applies

        assert seen.through == (BATCH_A,)

    def test_a_rule_about_a_parent_group_is_read_the_way_the_validator_reads_it(self) -> None:
        """A rule narrowed to *Year 1* covers nothing today, because the validator and the
        solver both index groups by leaf. Listing it would show a rule that never costs
        anything, so the panel agrees with them rather than with what one would hope."""
        (year,) = numbered(
            over(ConstraintKind.MINIMISE_GROUP_GAPS, TargetKind.GROUP, YEAR_1, weight=8)
        )
        week = Institution().ruled(year).snapshot()

        assert validate(week).penalty == 0
        assert inspect(week, LECTURE, (year,)).applies == ()

    def test_a_rule_switched_off_is_still_the_persons_rule(self) -> None:
        (off,) = numbered(rule(ConstraintKind.SAME_DAY, LAB_A, LAB_B))
        off = off.model_copy(update={"enabled": False})

        (seen,) = inspect(Institution().ruled(off).snapshot(), LAB_A, (off,)).applies

        assert not seen.constraint.enabled


@given(instances(), st.data())
@THOROUGH
def test_the_marginal_is_exact(instance: Instance, data: st.DataObject) -> None:
    """Exit test clause 6: the penalty, minus the penalty of a timetable built from nothing
    without this block. The other side is a fresh snapshot rather than `Snapshot.without`,
    which is what the code under test uses."""
    if not instance.assignments:
        return
    block = data.draw(st.sampled_from(instance.assignments))
    rest = [a for a in instance.assignments if a is not block]

    seen = inspect(snapshot_of(instance), block.session_id, instance.constraints)

    whole = validate(snapshot_of(instance)).penalty
    without = validate(snapshot_of(replace(instance, assignments=rest))).penalty
    assert (seen.penalty, seen.marginal) == (whole, whole - without)


@given(instances(), st.data())
@THOROUGH
def test_every_rule_that_costs_this_block_something_is_listed(
    instance: Instance, data: st.DataObject
) -> None:
    """The panel shows a cost and the rules that apply, side by side. A cost whose rule is
    missing from the list is a number nobody can act on — so whatever the validator charges
    this block with must be there, for every kind of rule and every way of targeting one."""
    session = data.draw(st.sampled_from(instance.sessions))
    assert session.id is not None

    seen = inspect(snapshot_of(instance), session.id, instance.constraints)

    listed = {a.constraint.kind.value for a in seen.applies}
    charged = {v.rule for v in (*seen.hard, *seen.involved)} - INVARIANT_KEYS
    assert charged <= listed


@given(instances())
@THOROUGH
def test_a_rule_that_says_it_does_nothing_does_nothing(instance: Instance) -> None:
    """`Constraint.inert` tells a person a rule can never fire. It had better not."""
    inert = {c.kind.value for c in instance.constraints if c.inert is not None}
    fired = {v.rule for v in validate(snapshot_of(instance)).violations}

    assert not inert & fired
