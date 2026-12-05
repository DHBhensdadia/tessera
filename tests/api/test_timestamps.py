"""Every timestamp on the wire is RFC 3339: an offset, and whole seconds.

The contract says `format: date-time`, which is RFC 3339, whose offset is not optional. The
engine sent naive values for every timestamp it had, and the generated Swift client — which
implements the RFC — could not decode a single timetable. It went unnoticed from 1.4 to 5.1
because nothing native had asked for one, and the console renders from Python objects rather
than from the wire.
"""

from __future__ import annotations

import re
from datetime import UTC, datetime, timedelta, timezone
from typing import TYPE_CHECKING

from tessera.api import create_app
from tessera.api.schemas.timetables import CommandRead, TimetableRead
from tessera.repository import create_all, create_memory_engine
from tests.api.test_timetables import a_timetable

if TYPE_CHECKING:
    from fastapi.testclient import TestClient

    from tests.repository.authored import Term

#: What the client's default transcoder reads: `2026-12-05T13:06:29Z`, and nothing looser.
RFC_3339_UTC = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")

#: Every timestamp the contract carries, and the model that carries it. A field added to the
#: contract without being added here fails `test_every_timestamp_in_the_contract_is_covered`,
#: which is the point: the defect was a type, and a new field of that type is the same defect.
COVERED: dict[tuple[str, str], type[TimetableRead] | type[CommandRead]] = {
    ("TimetableRead", "created_at"): TimetableRead,
    ("TimetableRead", "published_at"): TimetableRead,
    ("CommandRead", "created_at"): CommandRead,
    ("CommandRead", "undone_at"): CommandRead,
}


def _date_times(spec: dict[str, object]) -> set[tuple[str, str]]:
    """Every `format: date-time` property in the document, as (schema, field)."""
    found: set[tuple[str, str]] = set()
    schemas = spec["components"]["schemas"]  # type: ignore[index]
    for name, schema in schemas.items():
        for field, definition in schema.get("properties", {}).items():
            options = definition.get("anyOf", [definition])
            if any(option.get("format") == "date-time" for option in options):
                found.add((name, field))
    return found


def test_every_timestamp_in_the_contract_is_covered() -> None:
    engine = create_memory_engine()
    create_all(engine)
    spec = create_app(engine=engine, configure_logs=False).openapi()
    assert _date_times(spec) == set(COVERED), "a timestamp field the checks below do not cover"


def _minimal(model: type[TimetableRead | CommandRead], field: str, value: datetime) -> str:
    base: dict[str, object] = (
        {
            "id": 1,
            "term_id": 1,
            "name": "Draft",
            "status": "draft",
            "parent_id": None,
            "penalty": None,
            "created_at": None,
            "published_at": None,
        }
        if model is TimetableRead
        else {
            "id": 1,
            "sequence": 1,
            "kind": "move",
            "summary": "moved",
            "created_at": None,
            "undone_at": None,
        }
    )
    base[field] = value
    dumped = model.model_validate(base).model_dump(mode="json")[field]
    assert isinstance(dumped, str)
    return dumped


def test_a_naive_timestamp_goes_out_with_an_offset() -> None:
    # How the database hands them over: naive, meaning UTC, with microseconds.
    stored = datetime(2026, 12, 5, 13, 6, 29, 165231)
    for (_, field), model in COVERED.items():
        assert _minimal(model, field, stored) == "2026-12-05T13:06:29Z"


def test_an_aware_timestamp_is_carried_into_utc() -> None:
    ist = datetime(2026, 12, 5, 18, 36, 29, tzinfo=timezone(timedelta(hours=5, minutes=30)))
    assert _minimal(TimetableRead, "created_at", ist) == "2026-12-05T13:06:29Z"
    already = datetime(2026, 12, 5, 13, 6, 29, tzinfo=UTC)
    assert _minimal(TimetableRead, "created_at", already) == "2026-12-05T13:06:29Z"


def test_a_created_timetable_reads_back_in_rfc_3339(
    solving_client: TestClient, solvable: Term
) -> None:
    """Through the real route, where the defect was: the row's own naive `created_at`."""
    made = a_timetable(solving_client, solvable)
    assert isinstance(made["created_at"], str)
    assert RFC_3339_UTC.match(made["created_at"]), made["created_at"]
    listed = solving_client.get(f"/api/v1/terms/{solvable.term_id}/timetables").json()
    assert all(RFC_3339_UTC.match(one["created_at"]) for one in listed["items"])
