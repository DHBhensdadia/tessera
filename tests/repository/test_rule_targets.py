"""A rule's targets follow what they name — plan 5.2 §1d, decision D6.

`constraint_target.target_id` has no foreign key, so the database could not do this on its own
before 5.2, and nothing else did either. Measured: a rule naming two labs survived their
deletion and applied to two *new* labs that were handed the same ids.

Everything here runs against the schema `create_all` builds; `test_migrations.py` proves the
migration builds the same triggers and the same `AUTOINCREMENT`.
"""

from __future__ import annotations

from sqlalchemy import Engine, select, text
from sqlalchemy.orm import Session as DbSession

from tessera.domain.constraints import ConstraintKind, ConstraintTarget, TargetKind
from tessera.repository import constraints as rules
from tessera.repository import create_all, expansion, mappers, people
from tessera.repository import models as m
from tessera.repository import sessions as sessions_repo
from tests.repository.test_expansion import labs


def _sessions_of(db: DbSession, offering_id: int) -> list[int]:
    return sorted(db.scalars(select(m.Session.id).where(m.Session.offering_id == offering_id)))


def _term_of(db: DbSession, session_id: int) -> int:
    row = db.get(m.Session, session_id)
    assert row is not None
    return row.term_id


def _rule_ids(db: DbSession) -> list[int]:
    return sorted(db.scalars(select(m.Constraint.id)))


def _not_overlap(db: DbSession, term_id: int, *session_ids: int) -> int:
    created = rules.create_constraint(
        db,
        term_id,
        kind=ConstraintKind.NOT_OVERLAP,
        targets=[ConstraintTarget(kind=TargetKind.SESSION, id=i) for i in session_ids],
    )
    return int(created.id or 0)


def test_a_rebuilt_component_does_not_inherit_the_rules_of_the_one_it_replaced(
    db: DbSession, offering_id: int, batches: list[int]
) -> None:
    """§1d's probe, turned round to assert what should happen.

    Before 5.2: the rule's targets stayed [2, 3], and the rebuilt component's sessions were
    handed ids 1, 2 and 3 again — so the rule applied to two labs nobody had pointed at.
    """
    template = labs(db, offering_id, batches)
    expansion.expand(db, offering_id)
    old = _sessions_of(db, offering_id)
    rule = _not_overlap(db, _term_of(db, old[0]), *old[-2:])

    sessions_repo.delete_template(db, template)
    labs(db, offering_id, batches)
    expansion.expand(db, offering_id)
    new = _sessions_of(db, offering_id)

    assert set(new).isdisjoint(old), "a deleted session's id was handed to a new one"
    assert rule not in _rule_ids(db), "the rule was about nothing that exists any more"
    assert db.scalar(select(m.ConstraintTarget.id)) is None


def test_a_rule_loses_one_session_and_keeps_the_rest(
    db: DbSession, offering_id: int, batches: list[int]
) -> None:
    labs(db, offering_id, batches)
    expansion.expand(db, offering_id)
    first, second, third = _sessions_of(db, offering_id)
    rule = _not_overlap(db, _term_of(db, first), first, second, third)

    db.execute(text("DELETE FROM session WHERE id = :id"), {"id": third})

    assert rules.get_constraint(db, rule).target_ids == {first, second}


def test_a_rule_left_naming_one_session_is_kept_and_inert(
    db: DbSession, offering_id: int, batches: list[int]
) -> None:
    """Deleted would lose somebody's rule because a pattern changed. It names one session now,
    and a *not overlap* of one session can never fire — so it is kept, and says nothing."""
    labs(db, offering_id, batches)
    expansion.expand(db, offering_id)
    first, second, _ = _sessions_of(db, offering_id)
    rule = _not_overlap(db, _term_of(db, first), first, second)

    db.execute(text("DELETE FROM session WHERE id = :id"), {"id": second})

    assert rules.get_constraint(db, rule).target_ids == {first}


def test_a_cascade_takes_the_targets_too(
    db: DbSession, offering_id: int, batches: list[int]
) -> None:
    """Sessions also go when their offering or term does, by foreign-key cascade, which runs
    no Python. That is why this is a trigger rather than a line in the repository."""
    labs(db, offering_id, batches)
    expansion.expand(db, offering_id)
    ids = _sessions_of(db, offering_id)
    term_id = _term_of(db, ids[0])
    rule = _not_overlap(db, term_id, *ids)
    db.flush()

    db.execute(text("DELETE FROM offering WHERE id = :id"), {"id": offering_id})

    assert _sessions_of(db, offering_id) == []
    assert db.scalar(select(m.ConstraintTarget.id)) is None
    assert rule not in _rule_ids(db)


def test_a_rule_narrowed_to_a_deleted_instructor_is_not_widened_to_everyone(
    db: DbSession, offering_id: int
) -> None:
    """The worst version. *Prof. Shah: at most 3 hours in a row* with Shah's target gone has no
    targets, and a preference with no targets applies to **every** instructor. It goes with the
    one person it was about."""
    shah = people.create_instructor(db, name="Prof. Shah")
    other = people.create_instructor(db, name="Dr. Rao")
    term_id = db.scalar(select(m.Offering.term_id).where(m.Offering.id == offering_id))
    assert term_id is not None
    about_shah = rules.create_constraint(
        db,
        term_id,
        kind=ConstraintKind.LIMIT_CONSECUTIVE_SLOTS,
        targets=[ConstraintTarget(kind=TargetKind.INSTRUCTOR, id=int(shah.id or 0))],
        params={"slots": 3},
    )
    about_both = rules.create_constraint(
        db,
        term_id,
        kind=ConstraintKind.LIMIT_CONSECUTIVE_SLOTS,
        targets=[
            ConstraintTarget(kind=TargetKind.INSTRUCTOR, id=int(shah.id or 0)),
            ConstraintTarget(kind=TargetKind.INSTRUCTOR, id=int(other.id or 0)),
        ],
        params={"slots": 4},
    )

    people.delete_instructor(db, int(shah.id or 0))

    assert int(about_shah.id or 0) not in _rule_ids(db)
    assert rules.get_constraint(db, int(about_both.id or 0)).targets == {
        ConstraintTarget(kind=TargetKind.INSTRUCTOR, id=int(other.id or 0))
    }


def test_every_target_kind_has_a_trigger_on_the_table_it_names() -> None:
    """Three statements of one fact — the domain's kinds, the mapper's models, the trigger's
    tables — and a kind added to one and not the others would dangle again."""
    assert set(m.TARGET_TABLES) == {kind.value for kind in TargetKind}
    for kind, model in mappers.TARGET_MODELS.items():
        assert m.TARGET_TABLES[kind.value] == model.__tablename__


def test_making_the_schema_twice_is_harmless(engine: Engine) -> None:
    """Every table checks first and the triggers did not, so the second `create_all` — which
    had always been a no-op — failed."""
    create_all(engine)
