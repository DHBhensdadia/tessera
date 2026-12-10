"""Fixtures several repository suites share: one offering to expand, one term to place."""

from __future__ import annotations

import pytest
from sqlalchemy.orm import Session as DbSession

from tessera.repository import calendar as calendar_repo
from tessera.repository import groups as groups_repo
from tessera.repository import models as m
from tessera.repository import teaching as teaching_repo
from tests.repository.authored import Term, term_with_sessions


@pytest.fixture
def offering_id(db: DbSession, institution: m.Institution, grid: m.TimeGrid) -> int:
    term = calendar_repo.create_term(
        db,
        institution_id=institution.id,
        time_grid_id=grid.id,
        academic_year="2026-27",
        name="Autumn",
    )
    course = teaching_repo.create_course(db, code="CS301", name="Operating Systems")
    assert term.id is not None and course.id is not None
    created = calendar_repo.create_offering(db, term_id=term.id, course_id=course.id)
    assert created.id is not None
    return int(created.id)


@pytest.fixture
def intake(db: DbSession) -> int:
    created = groups_repo.create_group(db, name="2024 Intake", size=120)
    assert created.id is not None
    return int(created.id)


@pytest.fixture
def batches(db: DbSession, intake: int) -> list[int]:
    ids = []
    for name in ("A1", "A2", "A3"):
        created = groups_repo.create_group(db, name=name, size=40, parent_id=intake)
        assert created.id is not None
        ids.append(int(created.id))
    return ids


@pytest.fixture
def autumn(db: DbSession, institution: m.Institution, grid: m.TimeGrid) -> Term:
    """Three two-slot lectures for one group and one instructor, and two rooms."""
    return term_with_sessions(db, institution, grid, with_rules=False)
