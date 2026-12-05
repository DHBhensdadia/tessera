"""Timetables, placements, validation, history, comparison and export.

The two validation routes carry the constraint measured in Phase 0.2: a request always
names the cells it asks about. There is deliberately **no whole-grid variant** — an
unscoped check ran at 43 ms p99 at the NFR-9 ceiling against a 16 ms frame budget, so
it would have passed every test at department scale and failed only for the largest
institutions, in production. An endpoint that can be misused eventually is.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

from fastapi import APIRouter, Query, status
from fastapi.responses import StreamingResponse

from tessera.api import targets
from tessera.api.deps import Db
from tessera.api.errors import problem_responses
from tessera.api.routers._stubs import pending
from tessera.api.schemas import (
    AssignmentCreate,
    AssignmentRead,
    AssignmentUpdate,
    CommandRead,
    ComparisonReport,
    GridCell,
    GridColumn,
    GridView,
    MoveCheck,
    MoveVerdict,
    Page,
    Reference,
    TimetableCreate,
    TimetableRead,
    TimetableUpdate,
    ViewportCheck,
    ViewportVerdict,
    Violation,
    ViolationReport,
)
from tessera.domain.ids import CourseId
from tessera.domain.timetable import Timetable, TimetableStatus
from tessera.domain.validation import Placement, Snapshot, validate
from tessera.domain.validation.violation import Violation as DomainViolation
from tessera.export import grid
from tessera.repository import calendar as calendar_repo
from tessera.repository import snapshot as snapshot_repo
from tessera.repository import timetables as timetables_repo

if TYPE_CHECKING:
    from collections.abc import Mapping

router = APIRouter(prefix="/api/v1", tags=["timetables"])
ERRORS = problem_responses(404, 409, 422, 501)


# -- timetables ----------------------------------------------------------------


@router.get("/terms/{term_id}/timetables", response_model=Page[TimetableRead], responses=ERRORS)
def list_timetables(term_id: int, db: Db, status_filter: str | None = None) -> Page[TimetableRead]:
    """A term's candidates, newest first — which is almost always the one just generated."""
    wanted = TimetableStatus(status_filter) if status_filter else None
    # Counted once for the whole list rather than once per candidate: every row needs it to
    # say how much of the term it places, and a term's session count is the same for all of
    # them.
    sessions = calendar_repo.term_session_count(db, term_id)
    items = [
        _read(db, timetable, session_count=sessions)
        for timetable in timetables_repo.list_timetables(db, term_id=term_id, status=wanted)
    ]
    return Page(items=items, total=len(items))


@router.post(
    "/terms/{term_id}/timetables",
    response_model=TimetableRead,
    status_code=status.HTTP_201_CREATED,
    responses=ERRORS,
)
def create_timetable(term_id: int, payload: TimetableCreate, db: Db) -> TimetableRead:
    """An empty candidate, to be filled in by hand. A solve makes its own."""
    return _read(
        db,
        timetables_repo.create_timetable(
            db, term_id=term_id, name=payload.name, parent_id=payload.parent_id
        ),
    )


@router.get("/timetables/{timetable_id}", response_model=TimetableRead, responses=ERRORS)
def get_timetable(timetable_id: int, db: Db) -> TimetableRead:
    return _read(db, timetables_repo.get_timetable(db, timetable_id))


@router.patch("/timetables/{timetable_id}", response_model=TimetableRead, responses=ERRORS)
def update_timetable(timetable_id: int, payload: TimetableUpdate, db: Db) -> TimetableRead:
    """Rename it, or move it between draft, published and archived."""
    changes = payload.model_dump(exclude_unset=True)
    return _read(db, timetables_repo.update_timetable(db, timetable_id, changes=changes))


@router.delete(
    "/timetables/{timetable_id}", status_code=status.HTTP_204_NO_CONTENT, responses=ERRORS
)
def delete_timetable(timetable_id: int, db: Db) -> None:
    """Throw a candidate away, with its placements and its history.

    Refused while it is published: that is what an institution is running, and 6.5 owns the
    way back to draft.
    """
    timetables_repo.delete_timetable(db, timetable_id)


def _read(db: Db, timetable: Timetable, *, session_count: int | None = None) -> TimetableRead:
    """One timetable, with the two counts a list view needs and would otherwise fetch rows for.

    `session_count` is accepted rather than always looked up so that a list of candidates
    resolves it once; a single read resolves it here.

    **Both counts, not one.** `assignment_count` alone says a timetable places 480 sessions
    and nothing about whether that is all of them. The console has shown the difference since
    4.8 and the API had no way to say it, so a native grid would have drawn a complete-looking
    week for a term twenty sessions short.
    """
    assert timetable.id is not None
    placed = timetables_repo.assignment_count(db, timetable.id)
    expected = (
        session_count
        if session_count is not None
        else calendar_repo.term_session_count(db, int(timetable.term_id or 0))
    )
    return TimetableRead(
        id=timetable.id,
        term_id=timetable.term_id or 0,
        name=timetable.name,
        status=timetable.status,
        parent_id=timetable.parent_id,
        penalty=timetable.penalty,
        penalty_breakdown=timetable.penalty_breakdown,
        created_at=timetable.created_at,
        published_at=timetable.published_at,
        is_editable=timetable.is_editable,
        assignment_count=placed,
        unplaced_count=max(0, expected - placed),
    )


@router.post(
    "/timetables/{timetable_id}/duplicate",
    response_model=TimetableRead,
    status_code=status.HTTP_201_CREATED,
    responses=ERRORS,
)
def duplicate_timetable(timetable_id: int, payload: TimetableCreate) -> TimetableRead:
    """Fork a candidate, so alternatives can be generated and compared."""
    pending("6.4")


@router.post("/timetables/{timetable_id}/publish", response_model=TimetableRead, responses=ERRORS)
def publish_timetable(timetable_id: int) -> TimetableRead:
    """Mark a timetable authoritative and lock it. Editing afterwards forks a draft."""
    pending("6.5")


# -- assignments ---------------------------------------------------------------


@router.get(
    "/timetables/{timetable_id}/assignments",
    response_model=Page[AssignmentRead],
    responses=ERRORS,
)
def list_assignments(
    timetable_id: int,
    db: Db,
    group_id: int | None = None,
    instructor_id: int | None = None,
    room_id: int | None = None,
) -> Page[AssignmentRead]:
    """A timetable's placements, optionally narrowed to whose week they are on.

    **Filtered through the projection, not through SQL.** `WHERE group_id = ?` would answer a
    different question from the one the grid draws: a lecture to an intake is on every batch's
    week, and `Snapshot.leaves` is where that is resolved. Two readings of *whose week is this*
    is what `tessera.export.grid` exists to prevent, so this route asks it the same way the
    grid and the console page do — at the cost of one snapshot load, which is what the grid
    route already pays.

    Several filters narrow together. The grid draws from `GET …/grid`; this is the per-session
    detail an inspector reads, and 5.2 is its first consumer.
    """
    timetable = timetables_repo.get_timetable(db, timetable_id)
    term_id = int(timetable.term_id or 0)
    term = snapshot_repo.load(db, term_id, seed_timetable_id=timetable_id)
    labels = targets.labels(db, term_id=term_id)

    wanted: set[int] | None = None
    for subject_id, kind in (
        (group_id, grid.Pivot.GROUP),
        (instructor_id, grid.Pivot.INSTRUCTOR),
        (room_id, grid.Pivot.ROOM),
    ):
        if subject_id is None:
            continue
        on_it = {
            int(one.session_id)
            for one in grid.placements_of(
                term, grid.Subject(kind=kind, id=subject_id, name=_name(labels, kind, subject_id))
            )
        }
        wanted = on_it if wanted is None else wanted & on_it

    items = [
        _assignment(term, labels, placement)
        for placement in sorted(term.placements.values(), key=lambda one: int(one.session_id))
        if wanted is None or int(placement.session_id) in wanted
    ]
    return Page(items=items, total=len(items))


def _assignment(term: Snapshot, labels: grid.Labels, placement: Placement) -> AssignmentRead:
    """One placement, with every name already resolved.

    Ids *and* names, where the grid carries names alone: a grid draws text, an inspector offers
    somewhere to go next, and #168 is the decision that says resolving them is one module's job.
    """
    session = term.sessions[placement.session_id]
    course_id = term.course_of.get(placement.session_id)
    return AssignmentRead(
        id=int(placement.assignment_id) if placement.assignment_id else 0,
        session_id=int(placement.session_id),
        start_slot=int(placement.start_slot),
        end_slot=int(placement.start_slot) + session.duration_slots,
        room=_reference(labels.rooms, int(placement.room_id), "room"),
        is_pinned=placement.is_pinned,
        course=_course_reference(labels, course_id),
        instructors=[
            _reference(labels.instructors, int(one), "instructor")
            for one in sorted(int(x) for x in session.instructor_ids)
        ],
        attendees=[
            _reference(labels.groups, int(one), "group")
            for one in sorted(int(x) for x in session.attendee_ids)
        ],
    )


def _reference(names: Mapping[int, str], subject_id: int, kind: str) -> Reference:
    return Reference(id=subject_id, name=names.get(subject_id, f"{kind} {subject_id}"))


def _course_reference(labels: grid.Labels, course_id: CourseId | None) -> Reference | None:
    """A session with no course has none, which is ordinary: `course_of` is supplied rather
    than derived, and 6.2 renders fixtures that leave it out."""
    if course_id is None:
        return None
    return _reference(labels.courses, int(course_id), "course")


def _name(labels: grid.Labels, kind: grid.Pivot, subject_id: int) -> str:
    """A `Subject` needs a name and a filter does not read it. Resolved anyway rather than
    passed as an empty string, because an empty name in a log is a question nobody can answer.
    """
    if kind is grid.Pivot.ROOM:
        return labels.rooms.get(subject_id, f"room {subject_id}")
    if kind is grid.Pivot.INSTRUCTOR:
        return labels.instructors.get(subject_id, f"instructor {subject_id}")
    return labels.groups.get(subject_id, f"group {subject_id}")


@router.post(
    "/timetables/{timetable_id}/assignments",
    response_model=AssignmentRead,
    status_code=status.HTTP_201_CREATED,
    responses=ERRORS,
)
def create_assignment(timetable_id: int, payload: AssignmentCreate) -> AssignmentRead:
    pending("5.4")


@router.patch("/assignments/{assignment_id}", response_model=AssignmentRead, responses=ERRORS)
def update_assignment(assignment_id: int, payload: AssignmentUpdate) -> AssignmentRead:
    """Where a drag lands, and where pinning is toggled."""
    pending("5.4")


@router.delete(
    "/assignments/{assignment_id}", status_code=status.HTTP_204_NO_CONTENT, responses=ERRORS
)
def delete_assignment(assignment_id: int) -> None:
    pending("5.4")


# -- validation ----------------------------------------------------------------


@router.post(
    "/timetables/{timetable_id}/validate-move", response_model=MoveVerdict, responses=ERRORS
)
def validate_move(timetable_id: int, payload: MoveCheck) -> MoveVerdict:
    """Whether one session may sit in one cell, and why not if it may not.

    POST for a read, deliberately: this is kept consistent with the viewport check
    below, whose payload cannot fit in a query string.
    """
    pending("5.5")


@router.post(
    "/timetables/{timetable_id}/validate-viewport",
    response_model=ViewportVerdict,
    responses=ERRORS,
)
def validate_viewport(timetable_id: int, payload: ViewportCheck) -> ViewportVerdict:
    """Legality of every cell currently on screen, for one session.

    Called once when a drag begins; the interface then renders green and red from the
    result and makes no further calls while the pointer moves. Around 600 times less
    transport than checking each cell as the cursor crosses it.

    The request must name its rooms and period range. There is no unscoped form —
    see the module docstring.
    """
    pending("5.5")


@router.get(
    "/timetables/{timetable_id}/violations", response_model=ViolationReport, responses=ERRORS
)
def list_violations(timetable_id: int, db: Db) -> ViolationReport:
    """Everything currently wrong with this timetable, read by the 4.1 validator.

    **A second reading, not a stored one.** `Timetable.penalty` is what the solver said its own
    answer cost; this is what an independently written validator says it costs now. Reporting
    the stored number here would make the two indistinguishable, and the whole reason 4.1 was
    built separately from the solver is that agreement between two readings is evidence and a
    single reading is not.

    5.8 owns showing these to somebody in the application. 4.8 needs the count, because a
    timetable you cannot check is one you have to trust.
    """
    timetable = timetables_repo.get_timetable(db, timetable_id)
    term = snapshot_repo.load(db, int(timetable.term_id or 0), seed_timetable_id=timetable_id)
    found = validate(term)
    return ViolationReport(
        timetable_id=timetable_id,
        is_feasible=found.is_feasible,
        hard_violations=[_violation(one) for one in found.hard],
        penalty=found.penalty,
        penalty_breakdown=found.penalty_breakdown,
    )


def _violation(found: DomainViolation) -> Violation:
    return Violation(
        rule=found.rule,
        message=found.message,
        session_id=int(found.session_id),
        conflicting_session_id=(
            int(found.conflicting_session_id) if found.conflicting_session_id else None
        ),
        conflicting_assignment_id=(
            int(found.conflicting_assignment_id) if found.conflicting_assignment_id else None
        ),
    )


# -- history -------------------------------------------------------------------


@router.get(
    "/timetables/{timetable_id}/commands", response_model=Page[CommandRead], responses=ERRORS
)
def list_commands(timetable_id: int) -> Page[CommandRead]:
    """The change history. Also the audit trail — one mechanism, both uses."""
    pending("5.6")


@router.post("/timetables/{timetable_id}/undo", response_model=CommandRead, responses=ERRORS)
def undo(timetable_id: int) -> CommandRead:
    pending("5.6")


@router.post("/timetables/{timetable_id}/redo", response_model=CommandRead, responses=ERRORS)
def redo(timetable_id: int) -> CommandRead:
    pending("5.6")


# -- views, comparison and export ----------------------------------------------


@router.get("/timetables/{timetable_id}/grid", response_model=GridView, responses=ERRORS)
def grid_view(
    timetable_id: int,
    db: Db,
    pivot: str = Query(default="group", pattern="^(group|instructor|room)$"),
    subject_ids: str = Query(default="", description="Comma-separated ids to include."),
) -> GridView:
    """The same timetable read by group, by instructor, or by room.

    Three pivots because those are the three documents a timetabling committee actually
    produces and hands out.

    **The projection is `tessera.export.grid`, which the console renders from too** — one
    reading of *whose week is this*, not two that agree by convention. It is in `export`
    rather than here because 6.2 writes the same grid to a file and may not import anything
    that touches SQLAlchemy.

    **`subject_ids` is a convenience here and a necessity in a browser.** This response
    carries placements, so its size follows the timetable — 5,000 sessions, whichever pivot.
    A rendered page carries *cells*, most of them empty, and 4.8 measured every room of a
    500-room institution at 1.7 MiB of HTML. The wire can afford the whole grid; the page
    asks for one subject.
    """
    timetable = timetables_repo.get_timetable(db, timetable_id)
    term = snapshot_repo.load(db, int(timetable.term_id or 0), seed_timetable_id=timetable_id)
    broken = grid.broken_by_session(term)
    palette = grid.tints(term)
    by = grid.Pivot(pivot)
    wanted = {int(one) for one in subject_ids.split(",") if one.strip()}

    labels = targets.labels(db, term_id=int(timetable.term_id or 0))
    # `weeks` for the whole pivot and `week` for a named subject, because they cost different
    # things: one pass over the placements for all of them, against a pass per subject. Asking
    # `weeks` for everything and filtering afterwards would do the work for a thousand
    # instructors to answer about one.
    drawn = (
        grid.weeks(term, labels, by, broken, palette)
        if not wanted
        else tuple(
            grid.week(term, labels, subject, broken, palette)
            for subject in grid.subjects(term, labels, by)
            if subject.id in wanted
        )
    )

    columns = [
        GridColumn(
            subject=Reference(id=week.subject.id, name=week.subject.name),
            cells=[
                GridCell(
                    start_slot=block.start_slot,
                    duration_slots=block.duration_slots,
                    assignment_id=block.assignment_id or 0,
                    session_id=block.session_id,
                    label=block.course,
                    kind=block.kind,
                    room=Reference(id=block.room_id, name=block.room),
                    instructors=list(block.instructors),
                    attendees=list(block.attendees),
                    is_pinned=block.is_pinned,
                    has_violation=block.is_broken,
                    broken_rules=list(block.broken_rules),
                    tint_slot=block.tint_slot,
                )
                for block in _blocks(week)
            ],
            clashes=week.clashes,
            tint_repeats=week.tint_repeats,
        )
        for week in drawn
    ]

    return GridView(
        timetable_id=timetable_id,
        pivot=by.value,
        days=term.grid.days,
        slots_per_day=term.grid.slots_per_day,
        break_slots=sorted(term.grid.break_slots),
        columns=columns,
        tints_reused=palette.reused,
    )


def _blocks(week: grid.Week) -> list[grid.Block]:
    """The placed sessions in a rendered week, read out of the cells that draw them.

    Read from the rendering rather than alongside it, so this route and the console page
    cannot disagree about what is in a cell — which is the thing the agreement test asserts.

    **Every block in a cell, and `covered` is not consulted.** Until 5.1 a cell held one block
    and this read it; the page skipped covered cells and this did not, so a session starting
    inside another's span went over the wire and was never drawn. The projection now truncates
    a span at the next thing that starts, which makes a covered cell one with nothing in it —
    so the two readings agree by construction rather than by both remembering a rule.
    """
    return [block for row in week.rows for cell in row.cells for block in cell.blocks]


@router.get("/timetables/compare", response_model=ComparisonReport, responses=ERRORS)
def compare(left: int, right: int) -> ComparisonReport:
    pending("6.4")


@router.post(
    "/timetables/{timetable_id}/export",
    responses=problem_responses(404, 422, 501),
    response_class=StreamingResponse,
    summary="Render a timetable to PDF, HTML, CSV or ICS",
)
def export(
    timetable_id: int,
    export_format: str = Query(default="pdf", alias="format", pattern="^(pdf|html|csv|ics)$"),
    pivot: str = Query(default="group", pattern="^(group|instructor|room)$"),
) -> StreamingResponse:
    pending("6.1")
