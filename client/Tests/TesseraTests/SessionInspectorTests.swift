import DesignSystem
import EngineClient
import Foundation
import Testing

@testable import Tessera

/// One block of `TimetableFixture`'s week, inspected.
///
/// Every value that a test looks for is distinctive, so finding it in the panel means the
/// panel drew that field and not another that happened to say the same.
enum InspectionFixture {
    static let inspect = "/api/v1/timetables/7/sessions/1"
    static let dryRun = "PATCH /api/v1/sessions/1?dry_run=true"
    static let commit = "PATCH /api/v1/sessions/1?dry_run=false"
    static let place = "PATCH /api/v1/assignments/10"
    static let grid = "/api/v1/timetables/7/grid?pivot=group"

    static func named(_ id: Int, _ name: String) -> [String: Any] { ["id": id, "name": name] }

    static func session(_ overrides: [String: Any] = [:]) -> [String: Any] {
        [
            "id": 1, "offering_id": 61, "template_id": 71, "course": named(51, "CS101 Programming"),
            "kind": "lecture", "duration_slots": 1, "occurrence": 4,
            "attendees": [named(12, "CSE Y1 A"), named(14, "CSE Y1 C")],
            "instructors": [named(22, "Dr Shah")], "required_features": [named(81, "Projector")],
            "required_counts": [["feature_id": 82, "count": 37]], "week_pattern": "odd_weeks", "headcount": 83,
        ].merging(overrides) { $1 }
    }

    static func placement(_ overrides: [String: Any] = [:]) -> [String: Any] {
        [
            "id": 10, "session_id": 1, "start_slot": 0, "end_slot": 1, "is_pinned": false,
            "room": named(91, "LH-101"), "course": named(51, "CS101 Programming"),
            "instructors": [named(22, "Dr Shah")], "attendees": [named(12, "CSE Y1 A")],
        ].merging(overrides) { $1 }
    }

    static func rule(
        _ id: Int, _ summary: String, because: String = "named", hard: Bool = false, weight: Int = 5,
        through: [[String: Any]] = []
    ) -> [String: Any] {
        [
            "because": because, "through": through,
            "constraint": [
                "id": id, "term_id": 1, "kind": "not_overlap", "scope": "targeted", "is_hard": hard,
                "weight": weight, "enabled": true, "summary": summary, "params": [String: Int](),
                "target_ids": [1, 2], "targets": [["kind": "session", "id": 1], ["kind": "session", "id": 2]],
            ],
        ]
    }

    static func inspection(_ overrides: [String: Any] = [:]) -> [String: Any] {
        [
            "timetable_id": 7, "session": session(), "editable": true,
            "pattern": [
                "template_id": 71, "kind": "lecture", "duration_slots": 2, "week_pattern": "odd_weeks",
                "instructors": [named(22, "Dr Shah")], "required_features": [named(81, "Projector")],
                "required_counts": [["feature_id": 82, "count": 37]],
            ],
            "diverges_in": ["duration_slots"],
            "placement": placement(),
            "placed_in": [["timetable": named(7, "Generated"), "status": "draft"]],
            "hard_violations": [[
                "rule": "room_not_double_booked", "message": "LH-101 is already taken by session 2 at day 1, 09:00.",
                "session_id": 1, "conflicting_session_id": 2,
            ]],
            "marginal": 14, "penalty": 40,
            "involved_in": [
                ["rule": "minimise_group_gaps", "message": "Batch B waits three hours on Tuesday.",
                 "is_hard": false, "cost": 24, "involved": [1, 3, 4]],
                ["rule": "balance_daily_load", "message": "Monday is heavy.", "is_hard": false, "cost": 2, "involved": [1]],
            ],
            "constraints": [
                rule(301, "Never run CS101 lecture 4 and MA102 lecture 0 at the same time"),
                rule(302, "Minimise idle gaps in the day for Dr Shah", because: "instructor", through: [named(22, "Dr Shah")]),
                rule(303, "Keep every course in the same room all week", because: "term"),
            ],
        ].merging(overrides) { $1 }
    }

    static func report(_ consequences: [[String: Any]] = [], committed: Bool = true) -> [String: Any] {
        ["session": session(), "committed": committed, "breaks_anything": !consequences.isEmpty, "consequences": consequences]
    }

    static var clash: [String: Any] { [
        "timetable": named(7, "Generated"),
        "added": [["rule": "instructor_not_double_booked", "message": "Instructor 23 is already teaching session 5.",
                   "conflicting_session_id": 5]],
    ] }

    static var routes: [String: (Int, Any)] {
        TimetableFixture.routes.merging([
            inspect: (200, inspection()),
            "/api/v1/timetables/7/sessions/3": (200, inspection(["session": session(["id": 3])])),
            "/api/v1/rooms": (200, ["total": 2, "items": [room(91, "LH-101", 90), room(92, "LH-202", 120)]]),
            "/api/v1/instructors": (200, ["total": 2, "items": [instructor(22, "Dr Shah"), instructor(23, "Dr Rao")]]),
            "/api/v1/features": (200, ["total": 2, "items": [feature(81, "Projector"), feature(82, "Workstation")]]),
            dryRun: (200, report(committed: false)),
            commit: (200, report()),
            place: (200, placement()),
            "PATCH /api/v1/constraints/301": (200, (rule(301, "x")["constraint"])!),
            "DELETE /api/v1/constraints/301": (204, [String: Any]()),
            "POST /api/v1/terms/1/constraints": (201, (rule(304, "x")["constraint"])!),
        ]) { $1 }
    }

    private static func room(_ id: Int, _ name: String, _ seats: Int) -> [String: Any] {
        ["id": id, "name": name, "capacity": seats, "features": [[String: Any]]()]
    }

    private static func instructor(_ id: Int, _ name: String) -> [String: Any] {
        ["id": id, "name": name, "email": "", "max_slots_per_day": NSNull(),
         "max_slots_per_week": NSNull(), "max_consecutive_slots": NSNull()]
    }

    private static func feature(_ id: Int, _ name: String) -> [String: Any] {
        ["id": id, "institution_id": 1, "name": name]
    }

    static func refusal(_ status: Int, _ detail: String, violations: [[String: Any]] = []) -> (Int, Any) {
        (status, ["type": "https://tessera.dev/errors/x", "title": "Refused", "status": status,
                  "detail": detail, "violations": violations])
    }
}

@MainActor
struct SessionInspectorTests {
    private typealias F = InspectionFixture

    /// An inspector reading session 1, beside a loaded grid that it refreshes, as the screen
    /// wires them.
    private func inspecting(
        _ routes: [String: (Int, Any)] = F.routes
    ) async -> (SessionInspector, TimetableStore, StubEngine.Served) {
        let engine = StubEngine.serve(routes)
        let store = TimetableStore(connection: engine.connection, timetable: TimetableFixture.timetable)
        await store.load()
        let inspector = SessionInspector(connection: engine.connection, timetable: 7, term: 1)
        inspector.onEdit = { await store.refresh() }
        await inspector.inspect(1)
        return (inspector, store, engine)
    }

    /// Until something is so: a fixed sleep is a race of its own.
    private func waiting(_ isSo: () -> Bool) async {
        for _ in 0..<2_000 where !isSo() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    // MARK: - Reading

    @Test func itReadsTheSessionInOneRequest() async {
        let (inspector, _, engine) = await inspecting()
        #expect(inspector.notice == nil, "\(inspector.notice ?? "")")
        #expect(inspector.inspection?.session.course?.name == "CS101 Programming")
        #expect(engine.asked.filter { $0.contains("sessions") } == [F.inspect])
    }

    /// Twenty blocks passed on the way to one are twenty questions nobody wants answered.
    @Test func walkingPastBlocksAsksOnlyAboutTheOneReached() async {
        let engine = StubEngine.serve(F.routes)
        let inspector = SessionInspector(connection: engine.connection, timetable: 7, term: 1)
        for passed in [2, 4, 5] {
            let task = Task { await inspector.inspect(passed) }
            // Started, and no more: a sleep, however short, can be outlasted on a busy machine.
            await Task.yield()
            #expect(inspector.session == passed)
            task.cancel()
            await task.value
        }
        await inspector.inspect(1)
        #expect(engine.asked == [F.inspect])
        #expect(inspector.inspection?.session.id == 1)
    }

    /// The choices failing is not the session failing, and outlives the next session read.
    @Test func choicesThatDoNotLoadAreSaid() async {
        var routes = F.routes
        routes["/api/v1/instructors"] = F.refusal(500, "broken")
        let (inspector, _, engine) = await inspecting(routes)
        await inspector.loadChoices()
        await inspector.inspect(3)
        #expect(inspector.inspection?.session.id == 3)
        #expect(inspector.choicesNotice?.contains("broken") == true)
        engine.answer(F.routes)
        await inspector.loadChoices()
        #expect(inspector.choicesNotice == nil)
        #expect(inspector.instructors.map(\.name) == ["Dr Shah", "Dr Rao"])
    }

    /// The engine answers every question it is asked, wanted or not. Clicking faster than it
    /// answers must not leave a queue that everything else then waits behind.
    @Test func clickingFasterThanTheEngineAnswersLeavesNoQueue() async {
        var routes = F.routes
        for id in 1...5 {
            routes["/api/v1/timetables/7/sessions/\(id)"] = (200, F.inspection(["session": F.session(["id": id])]))
        }
        let engine = StubEngine.serve(routes)
        engine.hold("/api/v1/timetables/7/sessions/2")
        let inspector = SessionInspector(connection: engine.connection, timetable: 7, term: 1)
        var clicks: [Task<Void, Never>] = []
        // Each rests long enough to be asked about, and all are in before one is answered.
        for id in [2, 4, 5, 3] {
            clicks.last?.cancel()
            clicks.append(Task { await inspector.inspect(id) })
            if id == 2 { await waiting { !engine.asked.isEmpty } }
            try? await Task.sleep(for: .milliseconds(300))
        }
        engine.release("/api/v1/timetables/7/sessions/2")
        for click in clicks { await click.value }
        #expect(engine.asked == ["/api/v1/timetables/7/sessions/2", "/api/v1/timetables/7/sessions/3"],
                "the first, and the last, and nothing between: \(engine.asked)")
        #expect(inspector.inspection?.session.id == 3)
    }

    @Test func aSelectionClearedEmptiesIt() async {
        let (inspector, _, _) = await inspecting()
        await inspector.inspect(nil)
        #expect(inspector.session == nil && inspector.inspection == nil)
    }

    /// The last block must not stand in for one that could not be read.
    @Test func aSessionThatCannotBeReadSaysSoAndShowsNoOther() async {
        let (inspector, _, _) = await inspecting()
        await inspector.inspect(99)
        #expect(inspector.inspection == nil)
        #expect(inspector.notice != nil)
    }

    @Test func anAnswerThatArrivesLateIsNotShownForAnotherBlock() async {
        let engine = StubEngine.serve(F.routes)
        engine.hold(F.inspect)
        engine.hold("/api/v1/timetables/7/sessions/3")
        let inspector = SessionInspector(connection: engine.connection, timetable: 7, term: 1)
        // Not cancelled: an answer already on its way, as after an edit.
        async let first: Void = inspector.inspect(1)
        await waiting { !engine.asked.isEmpty }
        async let second: Void = inspector.inspect(3)
        await waiting { inspector.session == 3 }
        engine.release(F.inspect)
        await first
        #expect(inspector.inspection == nil, "the block left is described as the block reached")
        engine.release("/api/v1/timetables/7/sessions/3")
        await second
        #expect(inspector.inspection?.session.id == 3)
    }

    // MARK: - Editing

    @Test func anEditThatBreaksNothingIsMadeWithoutAsking() async {
        let (inspector, _, engine) = await inspecting()
        let before = engine.asked.count
        await inspector.edit(.kind, .init(kind: .lab))
        #expect(inspector.pending == nil && inspector.refusals.isEmpty)
        let asked = Array(engine.asked.dropFirst(before))
        #expect(asked.prefix(2) == [F.dryRun, F.commit])
        // And then exactly two, for the two pictures of what it changed.
        #expect(asked.dropFirst(2).sorted() == [F.grid, F.inspect].sorted())
        #expect(engine.sent(F.commit)?["kind"] as? String == "lab")
        #expect(engine.sent(F.commit)?.count == 1, "an edit of one field sent others: \(engine.sent(F.commit) ?? [:])")
    }

    @Test func anEditThatBreaksSomethingWaitsToBeConfirmed() async {
        var routes = F.routes
        routes[F.dryRun] = (200, F.report([F.clash, ["timetable": F.named(8, "Untouched"), "added": []]], committed: false))
        let (inspector, _, engine) = await inspecting(routes)
        await inspector.edit(.instructors, .init(instructor_ids: [23]))

        #expect(!engine.asked.contains(F.commit), "it was made before anybody agreed to it")
        #expect(inspector.pending?.field == .instructors)
        #expect(inspector.pending?.count == 1)
        #expect(inspector.pending?.consequences.map(\.timetable.name) == ["Generated"],
                "a draft it breaks nothing in is listed as broken")

        await inspector.confirm()
        #expect(engine.asked.contains(F.commit))
        #expect(engine.sent(F.commit)?["instructor_ids"] as? [Int] == [23])
        #expect(inspector.pending == nil)
    }

    @Test func cancellingAsksTheEngineNothing() async {
        var routes = F.routes
        routes[F.dryRun] = (200, F.report([F.clash], committed: false))
        let (inspector, _, engine) = await inspecting(routes)
        await inspector.edit(.instructors, .init(instructor_ids: [23]))
        let before = engine.asked.count
        inspector.cancel()
        #expect(inspector.pending == nil)
        #expect(engine.asked.count == before)
    }

    /// An edit waiting for an answer is about one block, and must not be confirmed on another.
    @Test func selectingAnotherBlockDropsAnEditThatWasWaiting() async {
        var routes = F.routes
        routes[F.dryRun] = (200, F.report([F.clash], committed: false))
        let (inspector, _, engine) = await inspecting(routes)
        await inspector.edit(.instructors, .init(instructor_ids: [23]))
        await inspector.inspect(3)
        #expect(inspector.pending == nil)
        await inspector.confirm()
        // Not to the first block, and above all not to the second.
        #expect(!engine.asked.contains { $0.contains("dry_run=false") }, "\(engine.asked)")
    }

    @Test func aPublishedSessionIsRefusedInTheEnginesWords() async {
        var routes = F.routes
        routes[F.dryRun] = F.refusal(409, "This session is placed in 'Autumn final', which is published.")
        let (inspector, _, engine) = await inspecting(routes)
        let before = engine.asked.count
        await inspector.edit(.duration, .init(duration_slots: 3))
        #expect(inspector.refusals[.duration]?.lines.map(\.message)
            == ["This session is placed in 'Autumn final', which is published."])
        #expect(Array(engine.asked.dropFirst(before)) == [F.dryRun], "a refused edit read the timetable again")
    }

    /// A refusal is about one attempt. The next attempt at that field starts clean, and one
    /// at another field leaves it where it is.
    @Test func aRefusalGoesWhenTheFieldIsTriedAgain() async {
        var routes = F.routes
        routes[F.dryRun] = F.refusal(422, "too long")
        let (inspector, _, engine) = await inspecting(routes)
        await inspector.edit(.duration, .init(duration_slots: 99))
        #expect(inspector.refusals[.duration] != nil)
        engine.answer(F.routes)
        await inspector.edit(.kind, .init(kind: .lab))
        #expect(inspector.refusals[.duration] != nil)
        await inspector.edit(.duration, .init(duration_slots: 2))
        #expect(inspector.refusals[.duration] == nil)
    }

    // MARK: - Moving

    @Test func aMoveIsOneRequestHoweverManyPartsItHas() async {
        let (inspector, _, engine) = await inspecting()
        await inspector.move(start: 19, room: 92)
        #expect(engine.sent(F.place)?["start_slot"] as? Int == 19)
        #expect(engine.sent(F.place)?["room_id"] as? Int == 92)
        #expect(engine.asked.filter { $0 == F.place }.count == 1)
    }

    @Test func aMoveSaysOnlyWhatMoved() async {
        let (inspector, _, engine) = await inspecting()
        await inspector.move(start: 0, room: 92)
        #expect(engine.sent(F.place)?.keys.sorted() == ["room_id"])
    }

    @Test func aRefusedMoveGivesEveryReasonAndChangesNothing() async {
        var routes = F.routes
        routes[F.place] = F.refusal(409, "LH-202 is already taken.", violations: [
            ["rule": "room_not_double_booked", "message": "LH-202 is already taken.", "conflicting_session_id": 5],
            ["rule": "room_fits_group", "message": "LH-202 seats 30, and this session has 83 students."],
        ])
        let (inspector, _, engine) = await inspecting(routes)
        let before = engine.asked.count
        await inspector.move(start: 2, room: 92)
        let lines = inspector.refusals[.position]?.lines ?? []
        #expect(lines.map(\.message) == ["LH-202 is already taken.", "LH-202 seats 30, and this session has 83 students."])
        #expect(lines.first?.other == 5)
        #expect(Array(engine.asked.dropFirst(before)) == [F.place])
    }

    @Test func pinningSaysOnlyThat() async {
        let (inspector, _, engine) = await inspecting()
        await inspector.pin(true)
        #expect(engine.sent(F.place)?.keys.sorted() == ["is_pinned"])
        #expect(engine.sent(F.place)?["is_pinned"] as? Bool == true)
    }

    // MARK: - Rules

    @Test func aRuleIsRetunedAndWithdrawn() async {
        let (inspector, _, engine) = await inspecting()
        await inspector.change(301, to: .init(weight: 9))
        #expect(engine.sent("PATCH /api/v1/constraints/301")?["weight"] as? Int == 9)
        await inspector.withdraw(301)
        #expect(engine.asked.contains("DELETE /api/v1/constraints/301"))
        #expect(engine.asked.filter { $0 == F.grid }.count == 3, "a rule changed and the score on screen did not")
    }

    @Test func aRuleWrittenHereNamesThisSession() async {
        let (inspector, _, engine) = await inspecting()
        let wrote = await inspector.write(.init(kind: .min_gap, others: [4, 2], params: ["slots": 3], isHard: true))
        #expect(wrote)
        let sent = engine.sent("POST /api/v1/terms/1/constraints")
        let targets = sent?["targets"] as? [[String: Any]] ?? []
        #expect(targets.compactMap { $0["id"] as? Int } == [1, 2, 4])
        #expect(targets.allSatisfy { $0["kind"] as? String == "session" })
        #expect(sent?["is_hard"] as? Bool == true)
        #expect((sent?["params"] as? [String: Any])?["slots"] as? Int == 3)
    }

    // MARK: - Nothing stale

    /// Clause 8: after an edit the grid, the header and the panel are all the new timetable.
    @Test func afterAnEditTheGridTheHeaderAndThePanelAgree() async {
        let (inspector, store, engine) = await inspecting()
        #expect(store.hardViolations == 2 && inspector.inspection?.hard_violations?.count == 1)
        engine.after(F.place, [
            F.grid: (200, TimetableFixture.grid("group", [
                TimetableFixture.column(12, "Batch B", [
                    TimetableFixture.cell(session: 1, at: 19, course: "CS101"),
                    TimetableFixture.cell(session: 2, at: 0, course: "MA102"),
                ]),
            ], report: ["timetable_id": 7, "is_feasible": true, "penalty": 26, "hard_violations": []])),
            F.inspect: (200, F.inspection([
                "placement": F.placement(["start_slot": 19]), "hard_violations": [], "penalty": 26, "marginal": 0,
            ])),
        ])

        await inspector.move(start: 19, room: 91)

        #expect(store.blocks.first { $0.id == 1 }?.start == 19)
        // Its clash partner is another block, and it was mended too.
        #expect(store.blocks.allSatisfy { !$0.isBroken })
        #expect(store.hardViolations == 0 && store.report?.penalty == 26)
        #expect(inspector.inspection?.placement?.start_slot == 19)
        #expect(inspector.inspection?.hard_violations?.isEmpty == true)
        #expect(inspector.inspection?.penalty == store.report?.penalty)
    }

    /// The validator runs once for a grid and once for an inspection, and never for
    /// `/violations` — counted, because a duration would fail on a slow machine instead.
    @Test func nothingHereAsksForViolations() async {
        let (inspector, store, engine) = await inspecting()
        await inspector.edit(.kind, .init(kind: .lab))
        await inspector.pin(true)
        await store.select(.room)
        await store.refresh()
        #expect(engine.asked.allSatisfy { !$0.contains("violations") }, "\(engine.asked)")
    }

    // MARK: - Words

    /// What removing it would change, in words — and never a share, which is not a number that
    /// exists: the marginals of two blocks in one gap overlap.
    @Test func theMarginalIsWhatRemovingWouldChange() {
        #expect(InspectedSession.sentence(forMarginal: 14) == "Removing this block would lower the penalty by 14.")
        #expect(InspectedSession.sentence(forMarginal: -60) == "Removing this block would raise the penalty by 60.")
        #expect(InspectedSession.sentence(forMarginal: 0) == "Removing this block would not change the penalty.")
    }

    @Test func aLengthReadsAsTime() {
        let hours = Week(days: 5, slotsPerDay: 8, slotMinutes: 60, dayStartMinute: 540)
        let halves = Week(days: 5, slotsPerDay: 20, slotMinutes: 30, dayStartMinute: 480)
        #expect(ShapeFields.span(2, in: hours) == "2 h")
        #expect(ShapeFields.span(3, in: halves) == "1 h 30 min")
        #expect(ShapeFields.span(1, in: halves) == "30 min")
    }
}

/// The sidebar and the header are beside each other, and must not disagree.
@MainActor
struct TimetableScoreTests {
    @Test func theSidebarShowsTheValidatorsFigureOnceThereIsOne() {
        let summary = ProjectSummary()
        let timetable = TimetableFixture.timetable
        #expect(summary.score(of: timetable) == 40)
        summary.note(score: 26, of: timetable.id)
        #expect(summary.score(of: timetable) == 26, "the sidebar kept the solver's figure after an edit")
    }

    /// A session is in every draft, so an edit made on one of them changes the others too.
    @Test func anEditForgetsWhatWasReadOfTheOthers() {
        let summary = ProjectSummary()
        let other = TimetableFixture.timetable
        summary.note(score: 31, of: other.id)
        summary.note(score: 50, of: 99)
        #expect(summary.score(of: other) == 31, "opening another draft forgot this one's")
        summary.note(score: 58, of: 99)
        #expect(summary.score(of: other) == 40, "an edit on another draft left a figure nobody has checked since")
    }
}
