import DesignSystem
import EngineClient
import Foundation
import os
import Testing

@testable import Tessera

/// An engine that answers from fixtures and counts what it was asked.
///
/// A `URLProtocol` rather than a protocol the store talks to, so the store under test is the
/// one the application runs — the generated client, its middlewares, its decoding — and only
/// the network is replaced. The count is the point: *a subject switch costs no round trip* is
/// a promise about requests, and a duration could not fail at this size where a count can.
final class StubEngine: URLProtocol {
    struct Book {
        var routes: [String: (status: Int, body: Data)] = [:]
        var asked: [String] = []
        /// What was sent with each request that sent anything, as JSON.
        var sent: [String: String] = [:]
        /// Answers that replace others once a request has been made: what is true after an edit.
        var after: [String: [String: (status: Int, body: Data)]] = [:]
        /// Routes whose next answer is to be kept back, and the answers being kept.
        var holding: Set<String> = []
        var held: [String: Answer] = [:]
    }

    /// An answer kept back. Given on the loading thread it was asked on, whoever releases it.
    struct Answer: @unchecked Sendable {
        let engine: StubEngine
        let thread: Thread

        func give() {
            engine.perform(
                #selector(StubEngine.reply), on: thread, with: nil, waitUntilDone: false,
                modes: [RunLoop.Mode.default.rawValue, RunLoop.Mode.common.rawValue]
            )
        }
    }

    private var found: (status: Int, body: Data)?

    /// One book per stub, keyed by a header its session sends, so tests that each serve their
    /// own engine can run side by side without reading each other's requests.
    private static let books = OSAllocatedUnfairLock(initialState: [String: Book]())
    private static let header = "X-Stub-Engine"

    /// One served engine: a connection to it, what it has been asked, and a way to change
    /// what it answers.
    struct Served {
        let id: String
        let connection: EngineConnection

        var asked: [String] { StubEngine.books.withLock { $0[id]?.asked ?? [] } }

        /// The body of the last request to this route, decoded.
        func sent(_ key: String) -> [String: Any]? {
            StubEngine.books.withLock { $0[id]?.sent[key] }
                .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }

        func answer(_ routes: [String: (Int, Any)]) {
            let encoded = StubEngine.encode(routes)
            StubEngine.books.withLock { $0[id, default: Book()].routes = encoded }
        }

        /// Answer these differently once `key` has been asked — as an engine that was edited does.
        func after(_ key: String, _ routes: [String: (Int, Any)]) {
            let encoded = StubEngine.encode(routes)
            StubEngine.books.withLock { $0[id, default: Book()].after[key] = encoded }
        }

        /// Keep back the next answer to `key` until it is released, for tests about one answer
        /// overtaking another. Held rather than delayed, for two reasons: how long is long
        /// enough depends on the machine, and every stub in the process is answered on one
        /// thread, so a stub that slept made all the others wait.
        func hold(_ key: String) {
            StubEngine.books.withLock { _ = $0[id, default: Book()].holding.insert(key) }
        }

        func release(_ key: String) {
            StubEngine.books.withLock { books -> Answer? in
                books[id]?.holding.remove(key)
                return books[id]?.held.removeValue(forKey: key)
            }?.give()
        }
    }

    static func serve(_ routes: [String: (Int, Any)]) -> Served {
        let id = UUID().uuidString
        let encoded = encode(routes)
        books.withLock { $0[id] = Book(routes: encoded) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubEngine.self]
        configuration.httpAdditionalHeaders = [header: id]
        return Served(id: id, connection: EngineConnection(port: 1, token: "test", session: URLSession(configuration: configuration)))
    }

    private static func encode(_ routes: [String: (Int, Any)]) -> [String: (status: Int, body: Data)] {
        routes.mapValues { (status: $0.0, body: try! JSONSerialization.data(withJSONObject: $0.1)) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        // A read is named by its path; anything that writes says how.
        let key = (method == "GET" ? "" : method + " ") + url.path + (url.query.map { "?" + $0 } ?? "")
        let id = request.value(forHTTPHeaderField: Self.header) ?? ""
        let sent = Self.body(of: request)
        let answer = Answer(engine: self, thread: .current)
        // What it says is settled when it is asked, held or not: that is what makes it stale.
        let (found, isHeld) = Self.books.withLock { books -> ((status: Int, body: Data)?, Bool) in
            var book = books[id, default: Book()]
            defer { books[id] = book }
            book.asked.append(key)
            if let sent { book.sent[key] = sent }
            let found = book.routes[key]
            if let after = book.after[key] { book.routes.merge(after) { $1 } }
            guard book.holding.remove(key) != nil else { return (found, false) }
            book.held[key] = answer
            return (found, true)
        }
        self.found = found
        if !isHeld { reply() }
    }

    @objc private func reply() {
        let (status, body) = found ?? (404, Data(#"{"title":"Not Found","status":404}"#.utf8))
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": status < 400 ? "application/json" : "application/problem+json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> String? {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
    }
}

/// A small term with every case the screen has to get right in it.
enum TimetableFixture {
    static let timetableID = 7

    static func cell(
        session: Int, at start: Int, for duration: Int = 1, course: String,
        room: String = "LH-101", instructors: [String] = ["Dr Shah"], attendees: [String] = ["CSE Y1 A"],
        pinned: Bool = false, broken: [String] = [], flagged: Bool? = nil, tint: Int = 0, kind: String = "lecture"
    ) -> [String: Any] {
        [
            "start_slot": start, "duration_slots": duration, "assignment_id": session * 10,
            "session_id": session, "label": course, "kind": kind,
            "room": ["id": room.hashValue & 0xFFFF, "name": room],
            "instructors": instructors, "attendees": attendees, "is_pinned": pinned,
            "has_violation": flagged ?? !broken.isEmpty, "broken_rules": broken, "tint_slot": tint,
        ]
    }

    static func column(_ id: Int, _ name: String, _ cells: [[String: Any]], clashes: Int = 0) -> [String: Any] {
        ["subject": ["id": id, "name": name], "cells": cells, "clashes": clashes, "tint_repeats": 0]
    }

    static func grid(_ pivot: String, _ columns: [[String: Any]], report: [String: Any] = report) -> [String: Any] {
        [
            "timetable_id": timetableID, "pivot": pivot, "days": 5, "slots_per_day": 8,
            "break_slots": [4], "columns": columns, "tints_reused": 0, "report": report,
        ]
    }

    /// Groups: **"Batch A" sorts first and is empty** — the case the opening subject is
    /// about. Batch B has a clash between sessions 1 and 2, a pinned lab and a plain lecture.
    static var groups: [String: Any] { grid("group", [
        column(11, "Batch A", []),
        column(12, "Batch B", [
            cell(session: 1, at: 0, course: "CS101", broken: ["room_not_double_booked"]),
            cell(session: 2, at: 0, course: "MA102", broken: ["room_not_double_booked"], tint: 2),
            cell(session: 3, at: 9, for: 2, course: "CS110", room: "Lab 1", pinned: true, tint: 1, kind: "lab"),
            cell(session: 4, at: 17, course: "CS101"),
        ], clashes: 1),
        column(13, "Batch C", [cell(session: 5, at: 2, course: "PH101", tint: 3)]),
    ]) }

    static var instructors: [String: Any] { grid("instructor", [
        column(21, "Dr Iyer", [cell(session: 3, at: 9, for: 2, course: "CS110", room: "Lab 1",
                                    instructors: ["Dr Iyer"], pinned: true, tint: 1, kind: "lab")]),
        column(22, "Dr Shah", [
            cell(session: 1, at: 0, course: "CS101", instructors: ["Dr Shah", "Dr Rao"], broken: ["room_not_double_booked"]),
        ]),
    ]) }

    static var rooms: [String: Any] { grid("room", [
        column(31, "LH-101", [
            cell(session: 1, at: 0, course: "CS101", broken: ["room_not_double_booked"]),
            cell(session: 2, at: 0, course: "MA102", broken: ["room_not_double_booked"], tint: 2),
        ], clashes: 1),
    ]) }

    static var report: [String: Any] { [
        "timetable_id": timetableID, "is_feasible": false, "penalty": 40,
        "penalty_breakdown": ["minimise_group_gaps": 30, "balance_daily_load": 10],
        "hard_violations": [
            ["rule": "room_not_double_booked", "message": "LH-101 holds two sessions", "session_id": 1, "conflicting_session_id": 2],
            ["rule": "room_not_double_booked", "message": "LH-101 holds two sessions", "session_id": 2, "conflicting_session_id": 1],
        ],
    ] }

    static var routes: [String: (Int, Any)] {
        [
            "/api/v1/terms/1": (200, [
                "id": 1, "academic_year": "2026-27", "name": "Autumn",
                "starts_on": "2026-08-01", "ends_on": "2026-12-15",
                "time_grid": ["id": 1, "name": "Standard"],
            ]),
            "/api/v1/time-grids/1": (200, [
                "id": 1, "name": "Standard", "days": 5, "slots_per_day": 8, "slot_minutes": 60,
                "day_start_minute": 540, "break_slots": [4],
            ]),
            "/api/v1/timetables/7/grid?pivot=group": (200, groups),
            "/api/v1/timetables/7/grid?pivot=instructor": (200, instructors),
            "/api/v1/timetables/7/grid?pivot=room": (200, rooms),
        ]
    }

    static let timetable = TimetableStore.Candidate(
        assignment_count: 480, created_at: nil, id: timetableID, name: "Generated",
        parent_id: nil, penalty: 40, published_at: nil, status: .draft, term_id: 1, unplaced_count: 20
    )
}

@MainActor
struct TimetableStoreTests {
    private func loaded(_ routes: [String: (Int, Any)] = TimetableFixture.routes) async -> (TimetableStore, StubEngine.Served) {
        let engine = StubEngine.serve(routes)
        let store = TimetableStore(connection: engine.connection, timetable: TimetableFixture.timetable)
        await store.load()
        return (store, engine)
    }

    // MARK: - Opening

    @Test func itOpensOnTheFirstSubjectWithTeachingInIt() async {
        let (store, _) = await loaded()
        #expect(store.notice == nil, "\(store.notice ?? "")")
        #expect(store.subjects.first?.name == "Batch A", "the fixture no longer puts an empty subject first")
        #expect(store.current?.name == "Batch B", "opened on \(store.current?.name ?? "nothing") — an empty week")
    }

    @Test func aPivotWithNothingTaughtStillOpensOnSomething() {
        let columns = [Components.Schemas.GridColumn(cells: [], subject: .init(id: 4, name: "Empty"))]
        #expect(TimetableStore.opening(columns, remembered: nil) == 4)
        #expect(TimetableStore.opening([], remembered: nil) == nil)
    }

    @Test func theWeekComesFromTheTermsGrid() async throws {
        let (store, _) = await loaded()
        let week = try #require(store.week)
        #expect(week.days == 5 && week.slotsPerDay == 8 && week.slotMinutes == 60)
        #expect(week.label(forSlotOfDay: 0) == "09:00")
        #expect(week.breakSlots == [4])
    }

    // MARK: - Requests

    /// D6: the whole pivot arrived in one request, so a different subject is a lookup.
    @Test func switchingSubjectCostsNoRequest() async {
        let (store, engine) = await loaded()
        let before = engine.asked.count
        store.select(subject: 13)
        store.select(subject: 11)
        store.select(subject: 12)
        #expect(engine.asked.count == before, "a subject switch asked the engine: \(engine.asked.suffix(3))")
        #expect(store.current?.name == "Batch B")
        // A request started without being awaited — `Task { … }` in `select(subject:)` — has
        // not reached the engine by the line above. One that is awaited lets it: after a
        // pivot, the only new request may be the pivot's.
        await store.select(.room)
        #expect(engine.asked.dropFirst(before) == ["/api/v1/timetables/7/grid?pivot=room"],
                "a subject switch asked the engine: \(engine.asked.dropFirst(before))")
    }

    /// Three, and none of them `/violations`: the grid carries the report it was drawn from,
    /// and asking for it again runs the validator twice for one picture (5.2 D9).
    @Test func openingCostsThreeRequestsAndAPivotCostsOne() async {
        let (store, engine) = await loaded()
        #expect(engine.asked.sorted() == [
            "/api/v1/terms/1", "/api/v1/time-grids/1", "/api/v1/timetables/7/grid?pivot=group",
        ])
        await store.select(.room)
        #expect(engine.asked.last == "/api/v1/timetables/7/grid?pivot=room")
        #expect(engine.asked.count == 4)
        // Asking for the pivot already on screen asks nothing.
        await store.select(.room)
        #expect(engine.asked.count == 4)
    }

    // MARK: - After an edit

    private static func after(penalty: Int) -> [String: Any] {
        ["timetable_id": 7, "is_feasible": true, "penalty": penalty, "hard_violations": []]
    }

    @Test func aRefreshIsOneRequestAndReplacesTheGridAndTheReport() async {
        let (store, engine) = await loaded()
        let before = engine.asked.count
        var routes = TimetableFixture.routes
        routes["/api/v1/timetables/7/grid?pivot=group"] = (200, TimetableFixture.grid("group", [
            TimetableFixture.column(12, "Batch B", [TimetableFixture.cell(session: 1, at: 3, course: "CS101")]),
        ], report: Self.after(penalty: 12)))
        engine.answer(routes)

        await store.refresh()
        #expect(Array(engine.asked.dropFirst(before)) == ["/api/v1/timetables/7/grid?pivot=group"])
        #expect(store.blocks.map(\.start) == [3])
        #expect(store.report?.penalty == 12)
        #expect(store.hardViolations == 0)
        #expect(store.current?.name == "Batch B", "a refresh changed whose week it is")
    }

    @Test func aRefreshThatFailsLeavesTheGridItReplaced() async {
        let (store, engine) = await loaded()
        engine.answer([:])
        await store.refresh()
        #expect(store.blocks.count == 4 && store.report?.penalty == 40)
        #expect(store.notice != nil)
    }

    /// Until something is so, for the races: a fixed sleep is a race of its own.
    private func waiting(_ isSo: () -> Bool) async {
        for _ in 0..<2_000 where !isSo() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// A grid asked for before an edit and answered after it is a picture of a timetable that
    /// no longer exists, however recently it arrived.
    @Test func aGridReadBeforeAnEditIsNotShownAfterIt() async {
        let (store, engine) = await loaded()
        let room = "/api/v1/timetables/7/grid?pivot=room"
        engine.hold(room)
        engine.after(room, [room: (200, TimetableFixture.grid("room", [
            TimetableFixture.column(31, "LH-101", [TimetableFixture.cell(session: 9, at: 6, course: "CS101")]),
        ], report: Self.after(penalty: 3)))])

        async let pivoted: Void = store.select(.room)
        await waiting { engine.asked.contains(room) }
        // The edit lands while the room pivot's old answer is on its way, and is read back
        // first: the old answer is the *last* to arrive, so nothing later covers it up.
        await store.refresh()
        engine.release(room)
        await pivoted

        #expect(store.pivot == .room)
        #expect(store.blocks.map(\.id) == [9], "the grid is the one read before the edit")
        #expect(store.report?.penalty == 3)
    }

    /// A refresh of the pivot being left must not drag the screen back to it.
    @Test func aRefreshDoesNotUndoAPivot() async {
        let (store, engine) = await loaded()
        let group = "/api/v1/timetables/7/grid?pivot=group"
        engine.hold(group)
        async let edited: Void = store.refresh()
        // Asked for twice — once to open, once to refresh — before the pivot changes.
        await waiting { engine.asked.filter { $0 == group }.count == 2 }
        await store.select(.room)
        engine.release(group)
        await edited
        #expect(store.pivot == .room)
        #expect(store.current?.name == "LH-101")
    }

    @Test func aSessionIsNamedAsAPersonWouldNameIt() async {
        let (store, _) = await loaded()
        #expect(store.name(ofSession: 3) == "CS110 lab, Tue 10:00, Lab 1")
        #expect(store.name(ofSession: 5) == "PH101 lecture, Mon 11:00, LH-101", "named only from the week on screen")
        #expect(store.name(ofSession: 404) == nil)
    }

    /// A grid that empties itself while loading reads as a timetable that lost its contents.
    @Test func aPivotThatFailsLeavesTheGridItReplaced() async {
        let (store, engine) = await loaded()
        var routes = TimetableFixture.routes
        routes["/api/v1/timetables/7/grid?pivot=room"] = (500, ["title": "Internal Server Error", "status": 500])
        engine.answer(routes)

        await store.select(.room)
        #expect(store.pivot == .group)
        #expect(store.current?.name == "Batch B")
        #expect(store.blocks.count == 4)
        #expect(store.notice != nil)
    }

    @Test func eachPivotRemembersItsSubject() async {
        let (store, _) = await loaded()
        store.select(subject: 13)
        await store.select(.instructor)
        #expect(store.current?.name == "Dr Iyer")
        await store.select(.group)
        #expect(store.current?.name == "Batch C")
    }

    /// Ids are per table: group 12 and room 12 are different things, and a real term has
    /// both. A week rebuilt only when the id *changes* would keep Batch B's four blocks under
    /// the heading of a room that holds two.
    @Test func aRoomWithAGroupsIdShowsTheRoomsWeek() async {
        var routes = TimetableFixture.routes
        routes["/api/v1/timetables/7/grid?pivot=room"] = (200, TimetableFixture.grid("room", [
            TimetableFixture.column(12, "LH-101", [
                TimetableFixture.cell(session: 1, at: 0, course: "CS101", broken: ["room_not_double_booked"]),
                TimetableFixture.cell(session: 2, at: 0, course: "MA102", broken: ["room_not_double_booked"]),
            ], clashes: 1),
        ]))
        let (store, _) = await loaded(routes)
        #expect(store.subject == 12 && store.blocks.count == 4)
        await store.select(.room)
        #expect(store.subject == 12)
        #expect(Set(store.blocks.map(\.id)) == [1, 2], "the room's heading over the group's week")
    }

    // MARK: - What is drawn

    @Test func bothSidesOfTheClashAreBlocksAndBothSayWhy() async {
        let (store, _) = await loaded()
        let broken = store.blocks.filter(\.isBroken)
        #expect(Set(broken.map(\.id)) == [1, 2])
        #expect(broken.allSatisfy { $0.problems == ["room double-booked"] })
    }

    @Test func aBlockLeavesOutWhoseWeekItIs() async throws {
        let (store, _) = await loaded()
        await store.select(.room)
        let lecture = try #require(store.blocks.first { $0.id == 1 })
        #expect(!lecture.details.contains("LH-101"), "every block on LH-101's week says LH-101")
        #expect(lecture.details.contains("Dr Shah"))

        await store.select(.instructor)
        store.select(subject: 22)
        let taught = try #require(store.blocks.first { $0.id == 1 })
        #expect(taught.details.contains("Dr Rao"), "a co-instructor is not the subject")
        #expect(!taught.details.contains { $0.contains("Dr Shah") })
        #expect(taught.details.contains("LH-101"))
    }

    @Test func aBlockCarriesItsLengthPinAndColour() async throws {
        let (store, _) = await loaded()
        let lab = try #require(store.blocks.first { $0.id == 3 })
        #expect(lab.start == 9 && lab.duration == 2)
        #expect(lab.isPinned)
        #expect(lab.tint == CourseTint(slot: 1))
        // A group's week: where, what kind, who teaches, who else attends.
        #expect(lab.details == ["Lab 1", "Lab", "Dr Shah", "CSE Y1 A"])
    }

    /// A batch's own lab does not say the batch's name on the batch's week.
    @Test func aGroupsWeekLeavesOutTheGroup() {
        let cell = Components.Schemas.GridCell(
            assignment_id: 1, attendees: ["CE Y1 A"], duration_slots: 4, kind: "lab", label: "CE1073",
            room: .init(id: 1, name: "Lab-14"), session_id: 1, start_slot: 0
        )
        #expect(TimetableStore.block(cell, in: .group, of: "CE Y1 A").details == ["Lab-14", "Lab"])
        #expect(TimetableStore.block(cell, in: .room, of: "Lab-14").details == ["CE Y1 A", "Lab"])
    }

    // MARK: - The header

    @Test func theHeaderCountsAreTheValidatorsAndTheTerms() async {
        let (store, _) = await loaded()
        #expect(store.hardViolations == 2)
        #expect(store.timetable.unplaced_count == 20)
        #expect(store.current?.clashes == 1)
        #expect(store.breakdown.map(\.rule) == ["Minimise group gaps", "Balance daily load"])
        #expect(store.breakdown.map(\.cost) == [30, 10])
    }

    @Test func everyReportedViolationIsOnSomebodysWeek() async {
        let (store, _) = await loaded()
        #expect(store.violationsNotDrawn.isEmpty)
    }

    /// The check has to be able to fail: a session the validator names that no block carries.
    @Test func aViolationNoBlockShowsIsCaught() async {
        var routes = TimetableFixture.routes
        var report = TimetableFixture.report
        report["hard_violations"] = [["rule": "room_fits_group", "message": "too small", "session_id": 99]]
        var grid = TimetableFixture.groups
        grid["report"] = report
        routes["/api/v1/timetables/7/grid?pivot=group"] = (200, grid)
        let (store, _) = await loaded(routes)
        #expect(store.violationsNotDrawn == [99])
    }

    // MARK: - Filters dim, they never hide

    @Test func filtersDimAndNeverRemove() async {
        let (store, _) = await loaded()
        #expect(store.dimmed.isEmpty)

        store.filters.conflictsOnly = true
        #expect(store.dimmed == [3, 4])
        #expect(store.blocks.count == 4, "a filter removed a block")

        store.filters.conflictsOnly = false
        store.filters.pinnedOnly = true
        #expect(store.dimmed == [1, 2, 4])

        store.filters.pinnedOnly = false
        store.filters.course = "CS101"
        #expect(store.dimmed == [2, 3])

        // Composed: conflicts *and* CS101 leaves only session 1.
        store.filters.conflictsOnly = true
        #expect(store.dimmed == [2, 3, 4])
        #expect(store.courses == ["CS101", "CS110", "MA102"])
    }

    // MARK: - Words

    /// The flag without the names should not happen — both come from one reading — but a
    /// block that said nothing would be a violation drawn as a valid session.
    @Test func aFlaggedBlockWithNoRuleNamesStillSaysItIsBroken() async {
        var routes = TimetableFixture.routes
        routes["/api/v1/timetables/7/grid?pivot=group"] = (200, TimetableFixture.grid("group", [
            TimetableFixture.column(12, "Batch B", [TimetableFixture.cell(session: 1, at: 0, course: "CS101", flagged: true)]),
        ]))
        let (store, _) = await loaded(routes)
        #expect(store.blocks.first?.isBroken == true)
        #expect(store.blocks.first?.problems == ["breaks a hard rule"])
    }

    /// A block keeps the problems that fit, from the top: on a room's week the room's double
    /// booking is the one it is there for, whatever order the engine named them in.
    @Test func aWeekPutsItsOwnDoubleBookingFirst() {
        let cell = Components.Schemas.GridCell(
            assignment_id: 1,
            broken_rules: ["instructor_not_double_booked", "group_not_double_booked", "room_not_double_booked"],
            duration_slots: 1, has_violation: true, label: "CS101", session_id: 1, start_slot: 0
        )
        #expect(TimetableStore.block(cell, in: .room, of: nil).problems.first == "room double-booked")
        #expect(TimetableStore.block(cell, in: .group, of: nil).problems.first == "group double-booked")
        #expect(TimetableStore.block(cell, in: .instructor, of: nil).problems
            == ["instructor double-booked", "group double-booked", "room double-booked"])
    }

    @Test func ruleKeysReadAsWhatIsWrong() {
        #expect(RuleName.short("room_not_double_booked") == "room double-booked")
        #expect(RuleName.short("room_fits_group") == "room too small")
        #expect(RuleName.sentence("minimise_group_gaps") == "Minimise group gaps")
        // A rule added after this was written is still shown, not dropped.
        #expect(RuleName.short("some_future_rule") == "some future rule")
    }
}

/// Which timetable the sidebar and the pane mean by a stored choice.
struct ChosenTimetableTests {
    private func candidate(_ id: Int) -> ProjectSummary.Timetable {
        .init(created_at: nil, id: id, name: "T\(id)", parent_id: nil, penalty: nil,
              published_at: nil, status: .draft, term_id: 1)
    }

    @Test func aStoredChoiceIsKeptWhileItExists() {
        #expect(ProjectSummary.timetable(2, among: [candidate(3), candidate(2)])?.id == 2)
    }

    @Test func aChoiceThatIsGoneFallsBackToTheNewest() {
        #expect(ProjectSummary.timetable(9, among: [candidate(3), candidate(2)])?.id == 3)
        #expect(ProjectSummary.timetable(nil, among: [candidate(3)])?.id == 3)
        #expect(ProjectSummary.timetable(1, among: []) == nil)
    }
}

/// `--frames` reads what it is asked for, and refuses what it does not know.
@MainActor
struct FramesArgumentTests {
    @Test func verbsAreRead() {
        #expect(Frames.requested(in: ["Tessera"]) == nil)
        #expect(Frames.requested(in: ["Tessera", "--frames", "scroll,zoom"]) == [.scroll, .zoom])
        #expect(Frames.requested(in: ["Tessera", "--frames"]) == Frames.Verb.allCases)
        #expect(Frames.requested(in: ["Tessera", "--frames", "--open", "x"]) == Frames.Verb.allCases)
        #expect(Frames.requested(in: ["Tessera", "--frames", "wobble"]) == nil)
    }

    @Test func theReportCountsLateFrames() {
        let steady = Array(repeating: 16.67, count: 98) + [33.3, 50.0]
        let line = Frames.report("scroll", steady)
        #expect(line.contains("100"))
        #expect(line.contains("2.0%"), "\(line)")
    }
}

/// The timestamps the engine sends are ones this client can read.
///
/// Through the real generated client and its decoder, with only the network replaced. The
/// engine's half — that it sends `…Z` — is `tests/api/test_timestamps.py`; this is the half
/// that says `…Z` is what was needed, and that what it used to send was not.
@MainActor
struct WireTimestampTests {
    private func listing(_ created: String) -> [String: (Int, Any)] {
        ["/api/v1/terms/1/timetables": (200, ["total": 1, "items": [[
            "id": 1, "term_id": 1, "name": "Generated", "status": "draft", "parent_id": NSNull(),
            "penalty": 10, "created_at": created, "published_at": NSNull(),
        ]]])]
    }

    private func list(_ routes: [String: (Int, Any)]) async throws -> [TimetableStore.Candidate] {
        try await StubEngine.serve(routes).connection.run {
            try await $0.listTimetables(path: .init(term_id: 1)).ok.body.json.items
        }
    }

    @Test func whatTheEngineSendsNowIsRead() async throws {
        let read = try await list(listing("2026-12-05T13:06:29Z"))
        #expect(read.first?.created_at == Date(timeIntervalSince1970: 1_796_475_989))
    }

    @Test func whatItUsedToSendIsUnreadableAndSaysSo() async {
        do {
            _ = try await list(listing("2026-12-05T13:06:29.165231"))
            Issue.record("a timestamp without an offset was read")
        } catch {
            guard case .unreadable = EngineFailure.unwrap(error) else {
                Issue.record("reported as \(EngineFailure.unwrap(error)), not as unreadable")
                return
            }
        }
    }
}
