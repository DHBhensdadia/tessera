"""What one change did to a timetable, read from its violations before and after.

Two callers in 5.2 ask the same question. An edit to a session asks it of every draft that
places the session, to say what the edit would break; a move asks it of one timetable, to
refuse a move that breaks something. Two answers would be two ideas of what counts as new.
"""

from __future__ import annotations

from collections import Counter
from typing import TYPE_CHECKING

from tessera.domain.constraints import INVARIANT_BY_KEY

if TYPE_CHECKING:
    from collections.abc import Iterable

    from tessera.domain.ids import SessionId
    from tessera.domain.validation.violation import Violation


def introduced(before: Iterable[Violation], after: Iterable[Violation]) -> tuple[Violation, ...]:
    """The hard violations `after` has that `before` did not already have.

    A violation is *not* new when `before` had the same rule broken about at least these
    sessions, at least this badly. "At least" matters for a rule about a day: taking one block
    out of a five-hour run leaves a four-hour run about fewer sessions, and reporting the
    improvement as damage would refuse the very move that helps.

    **An invariant must also say the same thing.** Two of them can be broken in different ways
    about the same sessions — swap one absent instructor for another and the rule and the
    session are unchanged, but the person who cannot come is somebody else. The sentence is
    what distinguishes them. Constraint rules are compared without it, because theirs counts
    hours and would differ for any change at all.
    """
    known = {v for v in before if v.is_hard}
    by_rule: dict[str, list[Violation]] = {}
    for violation in known:
        by_rule.setdefault(violation.rule, []).append(violation)

    return tuple(
        v
        for v in after
        if v.is_hard
        and v not in known
        and not any(_already_said(old, v) for old in by_rule.get(v.rule, ()))
    )


def _already_said(old: Violation, new: Violation) -> bool:
    if new.rule in INVARIANT_BY_KEY and old.message != new.message:
        return False
    return set(old.involved) >= set(new.involved) and old.units >= new.units


def from_one_side(session_id: SessionId, violations: Iterable[Violation]) -> tuple[Violation, ...]:
    """The same violations with each of this session's clashes said once, from its side.

    `validate` reports a clash from both sides on purpose, so a person selecting either block
    is told. Anything written about *one* block would then list each clash twice. The copy
    filed against the other block is dropped when this block's own copy names it back;
    everything else is kept, including a rule between named sessions filed against whichever
    has the lowest id.
    """
    listed = tuple(violations)
    answered = Counter(
        (v.rule, v.conflicting_session_id)
        for v in listed
        if v.session_id == session_id and v.conflicting_session_id is not None
    )
    kept: list[Violation] = []
    for violation in listed:
        key = (violation.rule, violation.session_id)
        if violation.conflicting_session_id == session_id and answered[key]:
            answered[key] -= 1
        else:
            kept.append(violation)
    return tuple(kept)
