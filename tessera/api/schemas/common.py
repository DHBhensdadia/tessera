"""Shapes shared across resources."""

from __future__ import annotations

from datetime import UTC, datetime
from typing import Annotated

from pydantic import AfterValidator, BaseModel, ConfigDict, Field


class Wire(BaseModel):
    """Base for every wire model.

    ``from_attributes`` lets a response be built directly from a domain object or an ORM
    row without an intermediate dict.
    """

    model_config = ConfigDict(from_attributes=True)


def _as_utc(value: datetime) -> datetime:
    """A stored timestamp as RFC 3339 needs it: with an offset, in whole seconds.

    The database keeps timestamps naive, in UTC, which is fine for a database and wrong for
    the wire. OpenAPI's `date-time` is RFC 3339 `date-time`, whose offset is **not optional**;
    Pydantic serialised a naive value as `2026-12-05T13:06:29.165231`, and the generated Swift
    client — whose decoder implements the RFC — refused every timetable the engine had ever
    described. Nothing noticed until 5.1 made the first native call that returns one.

    Whole seconds, because the client's default transcoder reads `…:29Z` and not `…:29.165Z`,
    and nothing a person reads about a timetable needs microseconds.
    """
    aware = value if value.tzinfo is not None else value.replace(tzinfo=UTC)
    return aware.astimezone(UTC).replace(microsecond=0)


#: A moment on the wire. Use this rather than `datetime` for every timestamp a response carries.
Timestamp = Annotated[datetime, AfterValidator(_as_utc)]


class Reference(Wire):
    """A pointer to another resource, with enough label to display without a second call.

    Returning bare ids would force the client to fetch every related name separately,
    which for a timetable grid means hundreds of requests to render one screen.
    """

    id: int
    name: str = ""


class Page[T](BaseModel):
    """A collection response.

    Envelope rather than a bare array from the start: adding pagination later (D5) then
    means new fields, not a changed response type.
    """

    items: list[T]
    total: int = Field(description="Total available, which today always equals len(items).")
