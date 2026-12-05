"""The pivot: whose week a placed session appears in, and how it is drawn.

Built on the same small institution the validator's mutation tests use, because it already has
the two things this projection is hard about: a two-hour lecture, which must be drawn once
across two rows rather than twice, and a parent group with two batches under it, which decides
whose timetable that lecture is on.
"""

from __future__ import annotations

from dataclasses import replace

import pytest

from tessera.domain.entities import Session, SessionKind
from tessera.domain.ids import AssignmentId, CourseId, InstructorId, SessionId
from tessera.domain.timetable import Assignment
from tessera.domain.validation import Snapshot
from tessera.export import grid
from tests.domain.validation.institution import (
    BATCH_A,
    BATCH_B,
    COMPUTING,
    CUPBOARD,
    GRID,
    GROUPS,
    HALL,
    LAB,
    LAB_A,
    LAB_B,
    LECTURE,
    LUNCH,
    MATHS,
    ROOMS,
    STUDIO,
    YEAR_1,
    Institution,
)

NAMES = grid.Labels(
    rooms={
        int(HALL): "Main Hall",
        int(LAB): "Computer Lab",
        int(CUPBOARD): "Seminar Room",
        int(STUDIO): "Studio",
    },
    instructors={1: "Prof. Sharma", 2: "Dr Iyer", 3: "Prof. Rao"},
    groups={int(YEAR_1): "Year 1", int(BATCH_A): "Batch A", int(BATCH_B): "Batch B"},
    courses={int(MATHS): "MA101 Calculus", int(COMPUTING): "CS201 Systems"},
)


@pytest.fixture
def term() -> Snapshot:
    return Institution().snapshot()


#: Two labs in the one room at the one time. Different instructors and different batches, so it
#: is a room clash and nothing else — which is what lets a mutation prove one rule fires.
CLASHING = Institution(
    assignments=(
        *(a for a in Institution().assignments if a.session_id != LAB_B),
        Assignment(session_id=LAB_B, start_slot=2, room_id=LAB),
    )
).snapshot()

THE_LAB = grid.Subject(kind=grid.Pivot.ROOM, id=int(LAB), name="Computer Lab")
THE_HALL = grid.Subject(kind=grid.Pivot.ROOM, id=int(HALL), name="Main Hall")


def week_of(term: Snapshot, by: grid.Pivot, name: str) -> grid.Week:
    for subject in grid.subjects(term, NAMES, by):
        if subject.name == name:
            return grid.week(term, NAMES, subject)
    raise AssertionError(f"no {by.value} called {name!r}")


def blocks(week: grid.Week) -> list[grid.Block]:
    """Every block drawn, from every cell. A cell holds a list — two in one is a clash, and a
    helper that read `cell.blocks[0]` would hide exactly the defect this suite now covers."""
    return [block for row in week.rows for cell in row.cells for block in cell.blocks]


class TestWhoseWeekItIs:
    def test_a_lecture_to_the_parent_appears_in_every_batch(self, term: Snapshot) -> None:
        """A leaf is the set of students who share a week, which is the same reading the
        clash rule uses. Pivoting on the parent would produce a document no student is
        handed."""
        for batch in ("Batch A", "Batch B"):
            drawn = {block.session_id for block in blocks(week_of(term, grid.Pivot.GROUP, batch))}

            assert int(LECTURE) in drawn, batch

    def test_a_batchs_own_lab_is_not_on_the_other_batchs_week(self, term: Snapshot) -> None:
        drawn = {block.session_id for block in blocks(week_of(term, grid.Pivot.GROUP, "Batch A"))}

        assert int(LAB_A) in drawn
        assert int(LAB_B) not in drawn

    def test_an_instructor_sees_what_they_teach(self, term: Snapshot) -> None:
        drawn = {
            block.session_id for block in blocks(week_of(term, grid.Pivot.INSTRUCTOR, "Dr Iyer"))
        }

        assert drawn == {int(LAB_A), 4}

    def test_a_room_sees_what_is_booked_into_it(self, term: Snapshot) -> None:
        drawn = {
            block.session_id for block in blocks(week_of(term, grid.Pivot.ROOM, "Computer Lab"))
        }

        assert drawn == {int(LAB_A), int(LAB_B)}


class TestWhoIsOffered:
    def test_every_room_is_a_subject_even_an_empty_one(self, term: Snapshot) -> None:
        """An empty week answers *is this lab free?*, which is worth being able to ask."""
        offered = {s.name for s in grid.subjects(term, NAMES, grid.Pivot.ROOM)}

        assert "Seminar Room" in offered
        assert week_of(term, grid.Pivot.ROOM, "Seminar Room").is_empty

    def test_only_the_leaves_are_group_subjects(self, term: Snapshot) -> None:
        """`Year 1` is a parent: it has no students of its own, so it has no week of its
        own either."""
        offered = {s.name for s in grid.subjects(term, NAMES, grid.Pivot.GROUP)}

        assert offered == {"Batch A", "Batch B"}

    def test_an_instructor_who_teaches_nothing_is_not_offered(self, term: Snapshot) -> None:
        offered = {s.name for s in grid.subjects(term, NAMES, grid.Pivot.INSTRUCTOR)}

        assert offered == {"Prof. Sharma", "Dr Iyer", "Prof. Rao"}

    def test_occupied_agrees_with_what_is_drawn(self, term: Snapshot) -> None:
        """The page opens on a subject with teaching in it, and this is what decides which."""
        for by in grid.Pivot:
            busy = grid.occupied(term, by)

            for subject in grid.subjects(term, NAMES, by):
                drawn = not grid.week(term, NAMES, subject).is_empty

                assert drawn is (subject.id in busy), f"{by.value} {subject.name}"


class TestHowItIsDrawn:
    def test_a_two_hour_lecture_is_one_block_over_two_rows(self, term: Snapshot) -> None:
        week = week_of(term, grid.Pivot.ROOM, "Main Hall")
        drawn = blocks(week)

        assert len(drawn) == 1
        assert drawn[0].duration_slots == 2

    def test_the_slot_underneath_it_is_not_drawn_again(self, term: Snapshot) -> None:
        """Omitting the skip draws the lecture twice, in the row below its own."""
        week = week_of(term, grid.Pivot.ROOM, "Main Hall")
        covered = [cell for row in week.rows for cell in row.cells if cell.covered]

        assert len(covered) == 1
        assert covered[0].slot == 1

    def test_lunch_is_drawn_as_structure(self, term: Snapshot) -> None:
        week = week_of(term, grid.Pivot.ROOM, "Main Hall")

        assert week.rows[LUNCH].is_break
        assert all(cell.is_break for cell in week.rows[LUNCH].cells)

    def test_a_block_carries_what_a_reader_needs(self, term: Snapshot) -> None:
        drawn = blocks(week_of(term, grid.Pivot.ROOM, "Main Hall"))[0]

        assert drawn.course == "MA101 Calculus"
        assert drawn.room == "Main Hall"
        assert drawn.instructors == ("Prof. Sharma",)
        # The group the *session* names, not the leaf whose week this is: a block on Batch
        # A's timetable saying "Year 1" is what tells a reader it is a shared lecture.
        assert set(drawn.attendees) == {"Year 1"}

    def test_an_unresolved_id_reads_as_an_id_rather_than_raising(self, term: Snapshot) -> None:
        """6.2 will render fixtures with no project behind them, and a KeyError is not a
        timetable."""
        week = grid.week(
            term,
            grid.Labels.unresolved(),
            grid.Subject(kind=grid.Pivot.ROOM, id=int(HALL), name="room 1"),
        )

        assert blocks(week)[0].course == "course 1"

    def test_the_week_is_as_wide_as_the_teaching_week(self, term: Snapshot) -> None:
        week = week_of(term, grid.Pivot.ROOM, "Main Hall")

        assert week.days == ("Mon", "Tue", "Wed", "Thu", "Fri")
        assert len(week.rows) == 8


class TestWhatIsWrongWithIt:
    def test_a_valid_timetable_marks_nothing(self, term: Snapshot) -> None:
        assert grid.broken_by_session(term) == {}

    def test_a_clash_marks_both_sides(self) -> None:
        """Two labs in one room at one time. Different instructors and different batches, so
        it is a room clash and nothing else."""
        broken = grid.broken_by_session(CLASHING)

        assert set(broken) == {LAB_A, LAB_B}
        assert all("room" in rule for rules in broken.values() for rule in rules)

    def test_both_sides_are_drawn(self) -> None:
        """The guard that earns its name.

        Until 5.1 `week` keyed its blocks by start slot, so the second of two placements at one
        time replaced the first: the validator reported both and the grid drew one. The test
        beside this one passed throughout, because `all(block.is_broken)` over a single block
        is true — a guard named for both sides that could only ever see one.
        """
        week = grid.week(CLASHING, NAMES, THE_LAB, grid.broken_by_session(CLASHING))
        drawn = blocks(week)

        assert {block.session_id for block in drawn} == {int(LAB_A), int(LAB_B)}
        assert week.blocks == 2
        assert week.clashes == 1

    def test_the_clash_is_one_cell_holding_two(self) -> None:
        """Which is what makes it visible as a clash rather than as two ordinary sessions."""
        week = grid.week(CLASHING, NAMES, THE_LAB, grid.broken_by_session(CLASHING))
        crowded = [cell for row in week.rows for cell in row.cells if cell.is_clash]

        assert len(crowded) == 1
        assert crowded[0].slot == 2
        # A table cell cannot be both spanned through and started in, so a contested cell takes
        # one row and nothing beneath it is swallowed.
        assert crowded[0].span == 1
        assert not any(cell.covered for row in week.rows for cell in row.cells)

    def test_a_marked_block_says_which_rule(self) -> None:
        week = grid.week(CLASHING, NAMES, THE_LAB, grid.broken_by_session(CLASHING))
        drawn = blocks(week)

        assert len(drawn) == 2
        assert all(block.is_broken for block in drawn)
        assert all("room" in rule for block in drawn for rule in block.broken_rules)


class TestOneSessionInsideAnothersSpan:
    """The second half of the same defect, and the one that made two consumers disagree.

    A two-hour lecture at 09:00 and a one-hour lab at 10:00, both in the hall. The cell at
    10:00 used to carry a block *and* `covered`; `_week.html` skips covered cells and the grid
    route did not, so the lab went over the wire and was never drawn on the page.
    """

    @pytest.fixture
    def overlapping(self) -> Snapshot:
        return Institution(
            assignments=(
                *(a for a in Institution().assignments if a.session_id not in {LECTURE, LAB_A}),
                Assignment(session_id=LECTURE, start_slot=0, room_id=HALL),
                Assignment(session_id=LAB_A, start_slot=1, room_id=HALL),
            )
        ).snapshot()

    def test_both_are_drawn(self, overlapping: Snapshot) -> None:
        week = grid.week(overlapping, NAMES, THE_HALL, grid.broken_by_session(overlapping))

        assert {block.session_id for block in blocks(week)} == {int(LECTURE), int(LAB_A)}

    def test_the_lecture_stops_where_the_lab_starts(self, overlapping: Snapshot) -> None:
        """It is still a two-hour lecture — `Block.duration_slots` says so — and the *table*
        gives it one row, because the row beneath it is somebody else's."""
        week = grid.week(overlapping, NAMES, THE_HALL)
        first = week.rows[0].cells[0]

        assert [block.session_id for block in first.blocks] == [int(LECTURE)]
        assert first.blocks[0].duration_slots == 2
        assert first.span == 1

    def test_no_cell_is_both_covered_and_started_in(self, overlapping: Snapshot) -> None:
        """What makes the two renderers agree by construction. A page that skips covered cells
        and a route that ignores them then draw the same set, whatever either remembers."""
        week = grid.week(overlapping, NAMES, THE_HALL)

        assert not any(cell.covered and cell.blocks for row in week.rows for cell in row.cells)

    def test_the_route_and_the_page_draw_the_same_blocks(self, overlapping: Snapshot) -> None:
        week = grid.week(overlapping, NAMES, THE_HALL)
        everything = [
            block.session_id for row in week.rows for c in row.cells for block in c.blocks
        ]
        not_covered = [
            block.session_id
            for row in week.rows
            for c in row.cells
            if not c.covered
            for block in c.blocks
        ]

        assert everything == not_covered


class TestAPlacementTheGridRefuses:
    def test_it_draws_one_row_rather_than_raising(self) -> None:
        """`Assignment` accepts any non-negative slot and 5.4 will let one be dragged there. A
        renderer that raises shows nothing at all, which is worse than showing the fault."""
        straddling = Institution(
            assignments=(
                *(a for a in Institution().assignments if a.session_id != LECTURE),
                # Two hours starting in the last slot of Monday: past the end of the day.
                Assignment(session_id=LECTURE, start_slot=7, room_id=HALL),
            )
        ).snapshot()

        week = grid.week(
            straddling,
            NAMES,
            grid.Subject(kind=grid.Pivot.ROOM, id=int(HALL), name="Main Hall"),
        )

        assert blocks(week)[0].duration_slots == 1


class TestEveryWeekAtOnce:
    def test_it_is_one_per_subject(self, term: Snapshot) -> None:
        """What 6.2 writes to a file, and what the agreement test compares."""
        for by in grid.Pivot:
            everything = grid.weeks(term, NAMES, by)

            assert len(everything) == len(grid.subjects(term, NAMES, by))


class TestASessionWithNoCourse:
    def test_it_is_named_by_its_own_id(self, term: Snapshot) -> None:
        """`course_of` is supplied rather than derived, so a caller can leave a session out
        of it — 6.2 renders fixtures, and a `KeyError` is not a timetable."""
        anonymous = Institution().snapshot()
        stripped = replace(anonymous, course_of={})

        drawn = blocks(
            grid.week(
                stripped,
                NAMES,
                grid.Subject(kind=grid.Pivot.ROOM, id=int(HALL), name="Main Hall"),
            )
        )

        assert drawn[0].course == f"session {int(LECTURE)}"


class TestEveryWeekAtOnceAgreesWithOneAtATime:
    """`weeks` inverts the loop for speed and must not change the answer.

    `week` asks each placement whether it belongs to one subject; `weeks` asks each placement
    which subjects it belongs to. The second is what makes 5.1's one-request-per-pivot fetch
    affordable — `dept(5000,500)` by group measured 719 ms the other way — and the only thing
    that makes it safe is that both go through `_subject_ids`.
    """

    def test_cell_for_cell_in_every_pivot(self, term: Snapshot) -> None:
        for by in grid.Pivot:
            one_at_a_time = [
                grid.week(term, NAMES, subject) for subject in grid.subjects(term, NAMES, by)
            ]

            assert grid.weeks(term, NAMES, by) == tuple(one_at_a_time), by.value

    def test_including_a_clash(self) -> None:
        """The case the inverted loop could most easily get wrong: one placement belonging to
        a subject twice, or two belonging to one slot."""
        for by in grid.Pivot:
            one_at_a_time = tuple(
                grid.week(CLASHING, NAMES, subject, grid.broken_by_session(CLASHING))
                for subject in grid.subjects(CLASHING, NAMES, by)
            )

            assert (
                grid.weeks(CLASHING, NAMES, by, grid.broken_by_session(CLASHING)) == one_at_a_time
            )


class TestColourPerCourse:
    def test_two_courses_in_one_week_never_share_a_colour(self, term: Snapshot) -> None:
        """The whole point. Year 1 takes MA101 and CS201, so they must differ."""
        palette = grid.tints(term)

        assert palette.slot(int(MATHS)) != palette.slot(int(COMPUTING))
        assert palette.reused == 0

    def test_it_holds_across_all_three_pivots(self, term: Snapshot) -> None:
        """P7's *"consistent everywhere"*. Assigning per rendered week would give one course
        three colours, which is what makes a pattern unreadable rather than visible."""
        palette = grid.tints(term)
        seen: dict[str, set[int]] = {}
        for by in grid.Pivot:
            for week in grid.weeks(term, NAMES, by, None, palette):
                for block in blocks(week):
                    seen.setdefault(block.course, set()).add(block.tint_slot)

        assert all(len(slots) == 1 for slots in seen.values()), seen

    def test_courses_that_never_share_a_week_may_share_a_colour(self) -> None:
        """Eight colours for a catalogue of sixty is only possible because of this.

        Twelve courses taught to two groups that share nobody, six each, in separate rooms with
        separate staff: twelve courses, and the palette only has to separate six at a time. A
        hash of the course id would have used twelve slots' worth of luck and repeated anyway.
        """
        palette = grid.tints(_two_untouching_halves())

        assert len(palette.of_course) == 12
        assert len(set(palette.of_course.values())) <= 6
        assert palette.reused == 0

    def test_a_session_with_no_course_takes_the_first_colour(self, term: Snapshot) -> None:
        """Rather than raising. `course_of` is supplied, not derived — 6.2 renders fixtures."""
        palette = grid.tints(replace(term, course_of={}))

        assert palette.of_course == {}
        assert palette.slot(None) == 0

    def test_adding_a_course_does_not_repaint_the_others(self) -> None:
        """Greedy in ascending id, so a new course appends. A colouring that re-sorted would
        change the colour of every block in the term the first time somebody added a course.
        """
        before = grid.tints(_nine_courses_for_one_group(courses=5))
        after = grid.tints(_nine_courses_for_one_group(courses=6))

        assert before.of_course.items() <= after.of_course.items()
        assert len(after.of_course) == len(before.of_course) + 1

    def test_past_the_palette_it_admits_the_reuse(self) -> None:
        """Nine courses all taught to one group: eight colours cannot separate them, and a
        silently repeated colour is worse than an admitted one."""
        crowded = _nine_courses_for_one_group()
        palette = grid.tints(crowded)

        assert palette.reused == 1
        assert len(set(palette.of_course.values())) == grid.TINT_SLOTS

    def test_the_week_says_how_far_short_the_palette_fell(self) -> None:
        """The number worth showing somebody, and the one the plan got wrong.

        `Tints.reused` is a property of the term and is **not** zero at department scale — a
        generated `dept(500,40)` puts thirteen distinct courses in one group's week, which no
        eight-colour assignment can separate, so 82 of its 166 courses reuse. A warning built
        on that would fire on every real term. This is per week, so it is checkable by looking.
        """
        crowded = _nine_courses_for_one_group()
        palette = grid.tints(crowded)
        batch = next(
            subject
            for subject in grid.subjects(crowded, NAMES, grid.Pivot.GROUP)
            if subject.id == int(BATCH_A)
        )

        week = grid.week(crowded, NAMES, batch, None, palette)

        # Nine courses over eight colours: exactly one of them doubles up.
        assert week.tint_repeats == 1

    def test_a_week_the_palette_covers_says_nothing(self, term: Snapshot) -> None:
        palette = grid.tints(term)

        assert all(
            week.tint_repeats == 0
            for week in grid.weeks(term, NAMES, grid.Pivot.GROUP, None, palette)
        )


def _nine_courses_for_one_group(courses: int = 9) -> Snapshot:
    """One group, one course each hour, so every pair of them shares a week."""
    sessions = tuple(
        Session(
            id=SessionId(100 + index),
            kind=SessionKind.LECTURE,
            duration_slots=1,
            attendee_ids=frozenset({BATCH_A}),
            instructor_ids=frozenset({InstructorId(9)}),
        )
        for index in range(courses)
    )
    assignments = tuple(
        Assignment(
            id=AssignmentId(100 + index),
            session_id=SessionId(100 + index),
            # Consecutive slots, running into the next day where a day runs out: a day here is
            # eight slots long and this wants nine.
            start_slot=index,
            room_id=HALL,
        )
        for index in range(courses)
    )
    return Snapshot.of(
        grid=GRID,
        sessions=sessions,
        rooms=ROOMS,
        groups=GROUPS,
        assignments=assignments,
        course_of={SessionId(100 + index): CourseId(200 + index) for index in range(courses)},
    )


def _two_untouching_halves() -> Snapshot:
    """Two batches with nothing in common: different courses, rooms and staff.

    Six courses each, so nothing in either half needs more than six colours — and the twelve
    together need no more than six, because no week holds a course from both.
    """
    sessions: list[Session] = []
    assignments: list[Assignment] = []
    course_of: dict[SessionId, CourseId] = {}
    for half, (group, room) in enumerate(((BATCH_A, HALL), (BATCH_B, STUDIO))):
        for index in range(6):
            session_id = SessionId(300 + half * 10 + index)
            sessions.append(
                Session(
                    id=session_id,
                    kind=SessionKind.LECTURE,
                    duration_slots=1,
                    attendee_ids=frozenset({group}),
                    instructor_ids=frozenset({InstructorId(20 + half)}),
                )
            )
            assignments.append(
                Assignment(
                    id=AssignmentId(300 + half * 10 + index),
                    session_id=session_id,
                    start_slot=index,
                    room_id=room,
                )
            )
            course_of[session_id] = CourseId(300 + half * 10 + index)

    return Snapshot.of(
        grid=GRID,
        sessions=sessions,
        rooms=ROOMS,
        groups=GROUPS,
        assignments=assignments,
        course_of=course_of,
    )
