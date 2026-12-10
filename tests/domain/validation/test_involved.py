"""Which sessions a violation is about — `Violation.involved`.

The property test in `test_properties.py` compares this field with an independently written
reading over thousands of generated timetables. These are the readable cases: the ones a person
would check by looking at a week.
"""

from __future__ import annotations

from tessera.domain.constraints import ConstraintKind, TargetKind
from tessera.domain.ids import SessionId
from tessera.domain.validation import Violation, validate
from tests.domain.validation.institution import (
    LAB_A,
    LAB_B,
    LECTURE,
    TUTORIAL,
    Institution,
)
from tests.domain.validation.test_rules import over, rule


def test_a_violation_is_always_about_the_session_it_is_filed_against() -> None:
    lone = Violation(rule="r", message="m", session_id=SessionId(5))

    assert lone.involved == (5,)
    assert not lone.is_shared


def test_both_sides_of_a_clash_are_involved_without_the_rule_saying_so() -> None:
    clash = Violation(
        rule="r", message="m", session_id=SessionId(5), conflicting_session_id=SessionId(2)
    )

    assert clash.involved == (2, 5)
    assert clash.is_shared


def test_idle_hours_are_about_the_whole_day_not_the_session_they_are_filed_against() -> None:
    """Batch B: the lecture 09:00 to 11:00, then the lab at 14:00 and the tutorial at 15:00.

    The two idle hours are filed against the lecture, because it is first. The lecture did not
    make them — the afternoon did. A panel reading `session_id` would blame the lecture and
    call the lab free, which is plan 5.2 §1c's measurement in one week.
    """
    report = validate(
        Institution().ruled(over(ConstraintKind.MINIMISE_GROUP_GAPS, TargetKind.GROUP)).snapshot()
    )
    (gap,) = [v for v in report.violations if v.rule == "minimise_group_gaps"]

    assert gap.session_id == LECTURE
    assert gap.involved == (LECTURE, LAB_B, TUTORIAL)
    assert LAB_A not in gap.involved, "Batch A's lab is not in Batch B's day"


def test_a_run_of_hours_is_about_the_sessions_inside_it() -> None:
    """Batch B's 14:00 to 16:00 run is the lab and the tutorial. The morning lecture is the same
    group on the same day and is not part of it, so it is not involved."""
    report = validate(
        Institution()
        .ruled(over(ConstraintKind.LIMIT_CONSECUTIVE_SLOTS, TargetKind.GROUP, slots=1))
        .snapshot()
    )
    afternoon = [v for v in report.violations if v.session_id == LAB_B]

    assert [v.involved for v in afternoon] == [(LAB_B, TUTORIAL)]


def test_a_rule_over_named_sessions_is_about_all_of_them() -> None:
    """Filed against the lowest id, about every placed session the rule names."""
    report = validate(
        Institution().ruled(rule(ConstraintKind.SAME_ROOM, LECTURE, LAB_A, LAB_B)).snapshot()
    )
    (apart,) = [v for v in report.violations if v.rule == "same_room"]

    assert apart.session_id == LECTURE
    assert apart.involved == (LECTURE, LAB_A, LAB_B)


def test_involvement_never_changes_what_anything_costs() -> None:
    """The field is about *who*, never *how much*: the solver-agreement suite relies on it."""
    week = Institution().ruled(
        over(ConstraintKind.MINIMISE_GROUP_GAPS, TargetKind.GROUP, weight=3),
        rule(ConstraintKind.SAME_ROOM, LECTURE, LAB_A, weight=5),
    )
    report = validate(week.snapshot())

    assert report.penalty == sum(v.units * v.weight for v in report.violations if not v.is_hard)
