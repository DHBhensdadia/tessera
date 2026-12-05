"""The five timetable routes Decision #94 moved to 4.7.

They were stubbed in 1.4 and pointed here because this is *"the first phase in which a
timetable can exist at all"* — the solver produces one. The repository behind them is tested
in `tests/repository/test_timetables.py`; these are about the surface, and about the two
refusals that only mean anything over HTTP.
"""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from tests.repository.authored import Term
from tests.solving import settled


@pytest.fixture
def solved(solving_client: TestClient, solvable: Term) -> int:
    """A timetable a solve produced, so the routes that read placements have some to read."""
    started = solving_client.post(
        f"/api/v1/terms/{solvable.term_id}/solve", json={"time_budget_seconds": 20}
    )
    assert started.status_code == 202, started.text
    ended = settled(solving_client, str(started.json()["job_id"]))
    assert ended["timetable_id"], ended
    return int(str(ended["timetable_id"]))


def a_timetable(client: TestClient, term: Term, name: str = "Draft A") -> dict[str, object]:
    made = client.post(f"/api/v1/terms/{term.term_id}/timetables", json={"name": name})
    assert made.status_code == 201, made.text
    return dict(made.json())


class TestTheOrdinaryLife:
    def test_a_term_starts_with_none(self, solving_client: TestClient, solvable: Term) -> None:
        listed = solving_client.get(f"/api/v1/terms/{solvable.term_id}/timetables")

        assert listed.status_code == 200
        assert listed.json() == {"items": [], "total": 0}

    def test_created_empty_and_read_back(self, solving_client: TestClient, solvable: Term) -> None:
        made = a_timetable(solving_client, solvable)

        assert made["status"] == "draft"
        assert made["penalty"] is None, "never solved is not the same as costing nothing"
        assert made["assignment_count"] == 0
        assert made["is_editable"] is True

        read = solving_client.get(f"/api/v1/timetables/{made['id']}")
        assert read.status_code == 200
        assert read.json() == made

    def test_listed_newest_first(self, solving_client: TestClient, solvable: Term) -> None:
        first = a_timetable(solving_client, solvable, "Draft A")
        second = a_timetable(solving_client, solvable, "Draft B")

        listed = solving_client.get(f"/api/v1/terms/{solvable.term_id}/timetables").json()

        assert [item["id"] for item in listed["items"]] == [second["id"], first["id"]]
        assert listed["total"] == 2

    def test_narrowed_by_status(self, solving_client: TestClient, solvable: Term) -> None:
        made = a_timetable(solving_client, solvable)
        solving_client.patch(f"/api/v1/timetables/{made['id']}", json={"status": "archived"})

        drafts = solving_client.get(
            f"/api/v1/terms/{solvable.term_id}/timetables", params={"status_filter": "draft"}
        ).json()
        archived = solving_client.get(
            f"/api/v1/terms/{solvable.term_id}/timetables", params={"status_filter": "archived"}
        ).json()

        assert drafts["total"] == 0
        assert archived["total"] == 1

    def test_renamed(self, solving_client: TestClient, solvable: Term) -> None:
        made = a_timetable(solving_client, solvable)

        renamed = solving_client.patch(
            f"/api/v1/timetables/{made['id']}", json={"name": "What we ran"}
        )

        assert renamed.status_code == 200
        assert renamed.json()["name"] == "What we ran"
        assert renamed.json()["status"] == "draft", "renaming is not publishing"

    def test_published_and_then_no_longer_editable(
        self, solving_client: TestClient, solvable: Term
    ) -> None:
        made = a_timetable(solving_client, solvable)

        published = solving_client.patch(
            f"/api/v1/timetables/{made['id']}", json={"status": "published"}
        ).json()

        assert published["published_at"] is not None
        assert published["is_editable"] is False

    def test_deleted(self, solving_client: TestClient, solvable: Term) -> None:
        made = a_timetable(solving_client, solvable)

        assert solving_client.delete(f"/api/v1/timetables/{made['id']}").status_code == 204
        assert solving_client.get(f"/api/v1/timetables/{made['id']}").status_code == 404


class TestWhatItRefuses:
    def test_a_timetable_that_is_not_there(self, solving_client: TestClient) -> None:
        assert solving_client.get("/api/v1/timetables/404").status_code == 404
        assert solving_client.patch("/api/v1/timetables/404", json={"name": "x"}).status_code == 404
        assert solving_client.delete("/api/v1/timetables/404").status_code == 404

    def test_a_term_that_is_not_there(self, solving_client: TestClient) -> None:
        assert solving_client.get("/api/v1/terms/404/timetables").status_code == 404
        assert solving_client.post("/api/v1/terms/404/timetables", json={}).status_code == 404

    def test_an_empty_name(self, solving_client: TestClient, solvable: Term) -> None:
        refused = solving_client.post(
            f"/api/v1/terms/{solvable.term_id}/timetables", json={"name": ""}
        )

        assert refused.status_code == 422

    def test_deleting_something_an_institution_is_running(
        self, solving_client: TestClient, solvable: Term
    ) -> None:
        """A published timetable is what they are actually running, and a delete that quietly
        took it out is not something to discover afterwards. 6.5 owns the way back to draft."""
        made = a_timetable(solving_client, solvable)
        solving_client.patch(f"/api/v1/timetables/{made['id']}", json={"status": "published"})

        refused = solving_client.delete(f"/api/v1/timetables/{made['id']}")

        assert refused.status_code == 409

    def test_a_lineage_that_crosses_terms(
        self, solving_client: TestClient, solvable: Term, another_term: Term
    ) -> None:
        """A comparison drawing two timetables of different terms side by side compares
        nothing, and `parent_id` is a plain foreign key with nothing to stop it."""
        theirs = a_timetable(solving_client, another_term)

        refused = solving_client.post(
            f"/api/v1/terms/{solvable.term_id}/timetables",
            json={"name": "Forked", "parent_id": theirs["id"]},
        )

        assert refused.status_code == 409


class TestHowMuchOfTheTermItPlaces:
    """`assignment_count` alone says a timetable places 480 sessions and nothing about whether
    that is all of them. The console has shown the difference since 4.8 and the API could not."""

    def test_an_empty_candidate_places_none_of_them(
        self, solving_client: TestClient, solvable: Term
    ) -> None:
        made = a_timetable(solving_client, solvable)

        assert made["assignment_count"] == 0
        assert made["unplaced_count"] == len(solvable.session_ids)

    def test_a_solved_one_places_all_of_them(
        self, solving_client: TestClient, solvable: Term
    ) -> None:
        started = solving_client.post(
            f"/api/v1/terms/{solvable.term_id}/solve", json={"time_budget_seconds": 20}
        )
        ended = settled(solving_client, str(started.json()["job_id"]))
        read = solving_client.get(f"/api/v1/timetables/{ended['timetable_id']}").json()

        assert read["assignment_count"] == len(solvable.session_ids)
        assert read["unplaced_count"] == 0

    def test_the_list_says_it_too(self, solving_client: TestClient, solvable: Term) -> None:
        """Which is where it is read: P7 Act 3 puts the candidates in the sidebar with their
        scores, and a score with no sense of completeness is half a comparison."""
        a_timetable(solving_client, solvable)

        listed = solving_client.get(f"/api/v1/terms/{solvable.term_id}/timetables").json()

        assert [one["unplaced_count"] for one in listed["items"]] == [len(solvable.session_ids)]


class TestThePlacementsThemselves:
    """`GET /timetables/{id}/assignments`, which said `pending("5.1")` until it was this one.

    The grid draws from `…/grid`; this is the per-session detail an inspector reads, and 5.2 is
    its first consumer.
    """

    def test_all_of_them_with_no_filter(self, solving_client: TestClient, solved: int) -> None:
        listed = solving_client.get(f"/api/v1/timetables/{solved}/assignments")

        assert listed.status_code == 200
        assert listed.json()["total"] == len(listed.json()["items"])
        assert listed.json()["total"] > 0

    def test_a_placement_carries_names_and_not_only_ids(
        self, solving_client: TestClient, solved: int
    ) -> None:
        """#168: a response that sends bare ids makes the client fetch every name separately,
        which for one screen is hundreds of requests."""
        one = solving_client.get(f"/api/v1/timetables/{solved}/assignments").json()["items"][0]

        assert one["room"]["name"]
        assert one["course"]["name"]
        assert [x["name"] for x in one["instructors"]]
        assert [x["name"] for x in one["attendees"]]
        assert one["end_slot"] > one["start_slot"]

    def test_narrowed_to_one_room(self, solving_client: TestClient, solved: int) -> None:
        """A room the solver actually used, read from the timetable rather than from the term.

        Picking `room_ids[0]` instead gave an empty answer and a failing test: a two-room term
        solved into one of them. That is the same trap the console's `_chosen` exists for, and
        it is worth meeting here, where it costs a line, rather than in a screen.
        """
        everything = solving_client.get(f"/api/v1/timetables/{solved}/assignments").json()
        room = int(everything["items"][0]["room"]["id"])

        listed = solving_client.get(
            f"/api/v1/timetables/{solved}/assignments?room_id={room}"
        ).json()

        assert listed["items"]
        assert {one["room"]["id"] for one in listed["items"]} == {room}

    def test_narrowed_to_one_instructor(
        self, solving_client: TestClient, solved: int, solvable: Term
    ) -> None:
        listed = solving_client.get(
            f"/api/v1/timetables/{solved}/assignments?instructor_id={solvable.instructor_id}"
        ).json()

        assert listed["items"]
        assert all(
            solvable.instructor_id in {x["id"] for x in one["instructors"]}
            for one in listed["items"]
        )

    def test_narrowed_to_one_group_the_way_the_grid_reads_it(
        self, solving_client: TestClient, solved: int, solvable: Term
    ) -> None:
        """This route and the grid answer *whose week is this* the same way.

        Asserted against the grid itself rather than against a number written here, which is
        what makes it a guard on the agreement rather than on a count. Breaking the resolution
        itself — reading a session's own groups instead of `Snapshot.leaves`, so a lecture to
        an intake stops appearing on its batches' weeks — moves both sides together and is
        caught in `tests/export/test_grid.py` instead; checked by putting that fault back.
        What *this* catches is this route growing a reading of its own, which is the shape of
        every drift #311 and #312 were written about.
        """
        group = solvable.group_id

        listed = solving_client.get(
            f"/api/v1/timetables/{solved}/assignments?group_id={group}"
        ).json()
        drawn = solving_client.get(
            f"/api/v1/timetables/{solved}/grid?pivot=group&subject_ids={group}"
        ).json()

        assert {one["session_id"] for one in listed["items"]} == {
            cell["session_id"] for column in drawn["columns"] for cell in column["cells"]
        }

    def test_two_filters_narrow_together(
        self, solving_client: TestClient, solved: int, solvable: Term
    ) -> None:
        everything = solving_client.get(f"/api/v1/timetables/{solved}/assignments").json()
        room = int(everything["items"][0]["room"]["id"])

        both = solving_client.get(
            f"/api/v1/timetables/{solved}/assignments"
            f"?room_id={room}&instructor_id={solvable.instructor_id}"
        ).json()
        by_room = solving_client.get(
            f"/api/v1/timetables/{solved}/assignments?room_id={room}"
        ).json()

        assert both["items"]
        assert len(both["items"]) <= len(by_room["items"])
        assert {one["room"]["id"] for one in both["items"]} == {room}

    def test_a_subject_with_nothing_in_it_is_empty_rather_than_absent(
        self, solving_client: TestClient, solved: int
    ) -> None:
        listed = solving_client.get(f"/api/v1/timetables/{solved}/assignments?room_id=9999").json()

        assert listed == {"items": [], "total": 0}

    def test_an_unknown_timetable_is_404(self, solving_client: TestClient) -> None:
        assert solving_client.get("/api/v1/timetables/9999/assignments").status_code == 404
