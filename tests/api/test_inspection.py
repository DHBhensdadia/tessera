"""The inspector's three routes: look at a block, edit it, move it — plan 5.2.

The rules behind them are tested where they live (`tests/export/test_inspection.py`,
`tests/repository/test_session_edits.py`, `tests/repository/test_placements.py`). These are
about what only exists over HTTP: the shape of an answer, the shape of a refusal, and whether
the three routes agree with each other and with the ones already there.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import Engine
from sqlalchemy.orm import Session as DbSession

from tessera.domain import entities as d
from tessera.domain.constraints import ConstraintKind, ConstraintTarget, TargetKind
from tessera.domain.ids import RoomId
from tessera.domain.timetable import Assignment
from tessera.repository import constraints as constraints_repo
from tessera.repository import people as people_repo
from tessera.repository import placements as placements_repo
from tessera.repository import timetables as timetables_repo
from tests.repository.authored import Term, a_draft

API = "/api/v1"
# A day is eight one-hour slots here, and a lecture is two.
TUESDAY, WEDNESDAY = 8, 16


@dataclass(frozen=True)
class Week:
    """A term with one draft in it: three lectures, on three mornings."""

    term: Term
    timetable_id: int
    assignment_ids: list[int]

    def inspecting(self, index: int = 0) -> str:
        return f"{API}/timetables/{self.timetable_id}/sessions/{self.term.session_ids[index]}"


def in_a_draft(db: DbSession, term: Term, *starts: int, name: str = "Draft") -> Week:
    made = a_draft(db, term, *starts, name=name)
    db.commit()
    placed = timetables_repo.assignments_of(db, made)
    return Week(term, made, [int(a.id or 0) for a in placed])


@pytest.fixture
def week(project_db: DbSession, solvable: Term) -> Week:
    return in_a_draft(project_db, solvable, 0, TUESDAY, WEDNESDAY)


def stored(project: Engine) -> list[str]:
    """Every row in the project, as SQL. Two of these being equal is nothing having changed."""
    raw = project.raw_connection()
    try:
        return list(raw.driver_connection.iterdump())  # type: ignore[union-attr]
    finally:
        raw.close()


def ok(response: Any) -> dict[str, Any]:
    assert response.status_code == 200, response.text
    return dict(response.json())


class TestInspecting:
    def test_everything_about_one_block_in_one_answer(
        self, solving_client: TestClient, week: Week
    ) -> None:
        seen = ok(solving_client.get(week.inspecting()))

        assert seen["timetable_id"] == week.timetable_id
        assert seen["session"]["course"]["name"] == "CS301 Operating Systems"
        assert seen["session"]["instructors"][0]["name"] == "Prof. Sharma"
        assert seen["session"]["week_pattern"] == "every_week"
        assert seen["placement"]["start_slot"] == 0
        assert seen["placement"]["room"]["name"] == "LH-1"
        assert seen["placed_in"] == [
            {"timetable": {"id": week.timetable_id, "name": "Draft"}, "status": "draft"}
        ]
        assert seen["editable"] is True
        assert seen["not_editable_because"] is None
        assert seen["hard_violations"] == []

    def test_every_field_of_a_session_and_its_placement_has_a_home(
        self, solving_client: TestClient, week: Week
    ) -> None:
        """Exit test clause 1, the engine's half. A field added to the domain and not carried
        here is one the panel cannot show, and nothing else would say so."""
        seen = ok(solving_client.get(week.inspecting()))
        spelled = {
            "attendee_ids": "attendees",
            "instructor_ids": "instructors",
            "room_id": "room",
            "timetable_id": None,
        }

        for model, part in ((d.Session, "session"), (Assignment, "placement")):
            for field in model.model_fields:
                home = spelled.get(field, field)
                assert home is None or home in seen[part], f"{part}.{field} has no home"

    def test_its_cost_is_what_removing_it_would_change(
        self, solving_client: TestClient, project_db: DbSession, week: Week
    ) -> None:
        """Against the engine's own answer for a timetable that does not have the block in it."""
        seen = ok(solving_client.get(week.inspecting(2)))
        without = in_a_draft(project_db, week.term, 0, TUESDAY, name="Without it")

        def penalty(of: Week) -> int:
            report = ok(solving_client.get(f"{API}/timetables/{of.timetable_id}/violations"))
            return int(report["penalty"])

        assert seen["penalty"] == penalty(week)
        assert seen["marginal"] == penalty(week) - penalty(without)

    def test_an_unplaced_one_can_still_be_looked_at(
        self, solving_client: TestClient, project_db: DbSession, solvable: Term
    ) -> None:
        partial = in_a_draft(project_db, solvable, 0)

        seen = ok(solving_client.get(partial.inspecting(2)))

        assert (seen["placement"], seen["marginal"], seen["placed_in"]) == (None, None, [])

    def test_a_clash_is_said_once_and_names_the_other_block(
        self, solving_client: TestClient, project_db: DbSession, solvable: Term
    ) -> None:
        clashing = in_a_draft(project_db, solvable, 0, 0, WEDNESDAY)

        seen = ok(solving_client.get(clashing.inspecting()))

        assert {v["rule"] for v in seen["hard_violations"]} == {
            "room_not_double_booked",
            "instructor_not_double_booked",
            "group_not_double_booked",
        }
        assert len(seen["hard_violations"]) == 3
        assert {v["conflicting_session_id"] for v in seen["hard_violations"]} == {
            solvable.session_ids[1]
        }

    def test_how_it_differs_from_its_pattern(self, solving_client: TestClient, week: Week) -> None:
        """Shown, never stored, so it cannot drift: nothing records that it diverged."""
        assert ok(solving_client.get(week.inspecting()))["diverges_in"] == []
        ok(
            solving_client.patch(
                f"{API}/sessions/{week.term.session_ids[0]}",
                json={"duration_slots": 3, "instructor_ids": []},
            )
        )

        seen = ok(solving_client.get(week.inspecting()))

        assert seen["diverges_in"] == ["duration_slots", "instructors"]
        assert (seen["session"]["duration_slots"], seen["pattern"]["duration_slots"]) == (3, 2)

    def test_the_rules_that_apply_by_how_and_in_words(
        self, solving_client: TestClient, project_db: DbSession, week: Week
    ) -> None:
        first, second, _ = week.term.session_ids
        for kind, target, ids in (
            (ConstraintKind.SAME_ROOM, TargetKind.SESSION, (first, second)),
            (
                ConstraintKind.MINIMISE_INSTRUCTOR_GAPS,
                TargetKind.INSTRUCTOR,
                (week.term.instructor_id,),
            ),
        ):
            constraints_repo.create_constraint(
                project_db,
                week.term.term_id,
                kind=kind,
                targets=[ConstraintTarget(kind=target, id=i) for i in ids],
            )
        project_db.commit()

        seen = ok(solving_client.get(week.inspecting()))["constraints"]

        named, narrowed, *rest = seen
        assert (named["because"], named["constraint"]["summary"]) == (
            "named",
            "Put CS301 lecture 0, CS301 lecture 1 in the same room",
        )
        assert (narrowed["because"], [t["name"] for t in narrowed["through"]]) == (
            "instructor",
            ["Prof. Sharma"],
        )
        assert {one["because"] for one in rest} == {"term"}
        assert {one["constraint"]["kind"] for one in rest} >= {"minimise_group_gaps"}

    def test_in_a_timetable_people_have_been_given(
        self, solving_client: TestClient, week: Week
    ) -> None:
        ok(
            solving_client.patch(
                f"{API}/timetables/{week.timetable_id}", json={"status": "published"}
            )
        )

        seen = ok(solving_client.get(week.inspecting()))

        assert seen["editable"] is False
        refused = solving_client.patch(
            f"{API}/sessions/{week.term.session_ids[0]}", json={"duration_slots": 3}
        )
        assert refused.status_code == 409
        assert refused.json()["detail"] == seen["not_editable_because"], "one sentence, twice"

    def test_one_that_is_not_in_this_term(
        self, solving_client: TestClient, week: Week, another_term: Term
    ) -> None:
        elsewhere = f"{API}/timetables/{week.timetable_id}/sessions/{another_term.session_ids[0]}"

        assert solving_client.get(elsewhere).status_code == 404
        assert solving_client.get(f"{API}/timetables/999/sessions/1").status_code == 404


class TestEditing:
    def test_a_dry_run_changes_nothing_at_all(
        self, solving_client: TestClient, project: Engine, project_db: DbSession, week: Week
    ) -> None:
        """Every row in the file, before and after. Not only the session: an edit that rolled
        back all but a link row would leave a session half-edited by a preview."""
        other = people_repo.create_instructor(project_db, name="Dr. Rao")
        project_db.commit()
        session_id = week.term.session_ids[0]
        before = stored(project)

        report = ok(
            solving_client.patch(
                f"{API}/sessions/{session_id}",
                params={"dry_run": True},
                json={
                    "kind": "lab",
                    "duration_slots": 3,
                    "instructor_ids": [other.id],
                    "week_pattern": "odd_weeks",
                },
            )
        )

        assert report["committed"] is False
        assert report["session"]["duration_slots"] == 3
        assert [i["name"] for i in report["session"]["instructors"]] == ["Dr. Rao"]
        assert stored(project) == before

    def test_it_says_what_it_would_break_in_every_draft(
        self, solving_client: TestClient, project_db: DbSession, week: Week
    ) -> None:
        in_a_draft(project_db, week.term, 0, 2, name="Tight")

        report = ok(
            solving_client.patch(
                f"{API}/sessions/{week.term.session_ids[0]}",
                params={"dry_run": True},
                json={"duration_slots": 3},
            )
        )

        assert report["breaks_anything"] is True
        assert {c["timetable"]["name"]: len(c["added"]) for c in report["consequences"]} == {
            "Draft": 0,
            "Tight": 3,
        }

    def test_after_an_edit_nothing_is_stale(
        self, solving_client: TestClient, project_db: DbSession, week: Week
    ) -> None:
        """Exit test clause 8, the engine's half: edit into a clash, and the grid, the
        violations and the inspector all say the same thing."""
        tight = in_a_draft(project_db, week.term, 0, 2, name="Tight")
        ok(
            solving_client.patch(
                f"{API}/sessions/{week.term.session_ids[0]}", json={"duration_slots": 3}
            )
        )

        report = ok(solving_client.get(f"{API}/timetables/{tight.timetable_id}/violations"))
        grid = ok(solving_client.get(f"{API}/timetables/{tight.timetable_id}/grid"))
        seen = ok(solving_client.get(tight.inspecting()))

        assert report["is_feasible"] is False
        assert grid["report"] == report
        assert all(v in report["hard_violations"] for v in seen["hard_violations"])
        assert {c["session_id"] for col in grid["columns"] for c in col["cells"]} == {
            v["session_id"] for v in report["hard_violations"]
        }

    @pytest.mark.parametrize("field", ["attendee_ids", "occurrence", "template_id", "id"])
    def test_what_a_session_is_is_not_editable(
        self, solving_client: TestClient, week: Week, field: str
    ) -> None:
        refused = solving_client.patch(
            f"{API}/sessions/{week.term.session_ids[0]}", json={field: 1}
        )

        assert refused.status_code == 422
        assert d.SESSION_IDENTITY[field] in refused.text

    def test_a_field_nobody_knows_is_refused_rather_than_ignored(
        self, solving_client: TestClient, week: Week
    ) -> None:
        refused = solving_client.patch(
            f"{API}/sessions/{week.term.session_ids[0]}", json={"colour": "red"}
        )

        assert refused.status_code == 422

    def test_counts_go_in_and_come_back(
        self, solving_client: TestClient, project_db: DbSession, week: Week
    ) -> None:
        institution = solving_client.get(f"{API}/institutions").json()["items"][0]["id"]
        computers = solving_client.post(
            f"{API}/features", json={"institution_id": institution, "name": "computers"}
        ).json()["id"]

        report = ok(
            solving_client.patch(
                f"{API}/sessions/{week.term.session_ids[0]}",
                json={
                    "required_feature_ids": [computers],
                    "required_counts": [{"feature_id": computers, "count": 30}],
                },
            )
        )

        assert report["session"]["required_counts"] == [{"feature_id": computers, "count": 30}]

    def test_a_null_changes_nothing(self, solving_client: TestClient, week: Week) -> None:
        """It was a 500: `int(None)`."""
        report = ok(
            solving_client.patch(
                f"{API}/sessions/{week.term.session_ids[0]}",
                json={"duration_slots": None, "kind": None, "required_counts": None},
            )
        )

        assert report["session"]["duration_slots"] == 2


class TestMoving:
    def test_to_another_time_and_room_and_pinned(
        self, solving_client: TestClient, week: Week
    ) -> None:
        moved = ok(
            solving_client.patch(
                f"{API}/assignments/{week.assignment_ids[0]}",
                json={"start_slot": 4, "room_id": week.term.room_ids[1], "is_pinned": True},
            )
        )

        assert (moved["start_slot"], moved["end_slot"]) == (4, 6)
        assert moved["room"]["name"] == "LH-2"
        assert moved["is_pinned"] is True
        assert ok(solving_client.get(week.inspecting()))["placement"] == moved
        listed = ok(solving_client.get(f"{API}/timetables/{week.timetable_id}/assignments"))
        assert next(a for a in listed["items"] if a["id"] == moved["id"]) == moved

    def test_a_refusal_carries_the_validators_own_words(
        self, solving_client: TestClient, project: Engine, week: Week
    ) -> None:
        before = stored(project)

        refused = solving_client.patch(
            f"{API}/assignments/{week.assignment_ids[0]}",
            json={"start_slot": TUESDAY, "is_pinned": True},
        )

        assert refused.status_code == 409
        problem = refused.json()
        assert refused.headers["content-type"].startswith("application/problem+json")
        assert problem["type"].endswith("/illegal-move")
        assert problem["detail"] == problem["violations"][0]["message"]
        assert {v["conflicting_session_id"] for v in problem["violations"]} == {
            week.term.session_ids[1]
        }
        assert stored(project) == before, "not moved, and not pinned either"

    def test_what_a_drag_would_be_told_is_what_a_drop_is(
        self, project_db: DbSession, solving_client: TestClient, week: Week
    ) -> None:
        """Every cell of the week, in both rooms: the route moves a block exactly where the
        validator allows one, so 5.5's green cells and this cannot disagree."""
        from tessera.domain.ids import SessionId
        from tessera.domain.validation import validate_move
        from tessera.repository import snapshot as snapshot_repo

        term = snapshot_repo.load(
            project_db, week.term.term_id, seed_timetable_id=week.timetable_id
        )
        first = week.term.session_ids[0]
        answers: set[bool] = set()
        for room in week.term.room_ids:
            for slot in range(term.grid.slot_count):
                legal = validate_move(term, SessionId(first), slot, RoomId(room)).legal
                code = solving_client.patch(
                    f"{API}/assignments/{week.assignment_ids[0]}",
                    json={"start_slot": slot, "room_id": room},
                ).status_code
                assert code == (200 if legal else 409), (slot, room)
                answers.add(legal)
        assert answers == {True, False}, "both answers were seen, so the loop proved something"

    def test_not_in_a_published_timetable(self, solving_client: TestClient, week: Week) -> None:
        ok(
            solving_client.patch(
                f"{API}/timetables/{week.timetable_id}", json={"status": "published"}
            )
        )

        refused = solving_client.patch(
            f"{API}/assignments/{week.assignment_ids[0]}", json={"start_slot": 4}
        )

        assert refused.status_code == 409
        assert refused.json()["type"].endswith("/conflict")

    def test_a_placement_that_is_not_there(self, solving_client: TestClient) -> None:
        refused = solving_client.patch(f"{API}/assignments/999", json={"start_slot": 4})

        assert refused.status_code == 404

    def test_it_is_still_there_when_the_project_is_opened_again(
        self, solving_client: TestClient, project_db: DbSession, week: Week
    ) -> None:
        ok(
            solving_client.patch(
                f"{API}/assignments/{week.assignment_ids[0]}", json={"start_slot": 4}
            )
        )

        project_db.expire_all()
        assert placements_repo.get(project_db, week.assignment_ids[0]).start_slot == 4


class TestARuleThatDoesNothing:
    def test_it_says_so_in_the_list_and_in_the_panel(
        self, solving_client: TestClient, project_db: DbSession, week: Week
    ) -> None:
        constraints_repo.create_constraint(
            project_db,
            week.term.term_id,
            kind=ConstraintKind.NOT_OVERLAP,
            targets=[ConstraintTarget(kind=TargetKind.SESSION, id=week.term.session_ids[0])],
        )
        project_db.commit()

        listed = ok(solving_client.get(f"{API}/terms/{week.term.term_id}/constraints"))["items"]
        panel = ok(solving_client.get(week.inspecting()))["constraints"]

        saying = "names 1 session; needs at least 2"
        assert [c["inert"] for c in listed if c["inert"]] == [saying]
        assert panel[0]["constraint"]["inert"] == saying


def test_the_grid_validates_once(
    solving_client: TestClient, week: Week, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The grid marks broken blocks and returns the report it marked them from (5.2 D9). A
    second validator pass is most of a refresh at the ceiling, and would be invisible in any
    test that only looked at the answer — so this counts them."""
    from tessera.api.routers import timetables as router
    from tessera.domain.validation import validate
    from tessera.export import grid as projection

    ran: list[int] = []

    def counted(*args: Any, **kwargs: Any) -> Any:
        ran.append(1)
        return validate(*args, **kwargs)

    monkeypatch.setattr(router, "validate", counted)
    monkeypatch.setattr(projection, "validate", counted)

    ok(solving_client.get(f"{API}/timetables/{week.timetable_id}/grid"))

    assert len(ran) == 1
