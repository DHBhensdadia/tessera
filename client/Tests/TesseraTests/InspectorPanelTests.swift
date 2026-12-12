import AppKit
import EngineClient
import Foundation
import SwiftUI
import Testing

@testable import DesignSystem
@testable import Tessera

/// The panel as a person meets it: in a window, over a grid, with keys and VoiceOver.
///
/// Serialised, because one of these counts how often the grid's blocks are drawn and that
/// count is one number for the whole process.
@MainActor
@Suite(.serialized)
struct InspectorPanelTests {
    private typealias F = InspectionFixture

    @Observable
    final class Model {
        var isInspecting = false
        var zoom = WeekGrid.Zoom.standard
        var went: InspectorPanel.Going?
        var score: Int?
    }

    private struct Screen: View {
        @Bindable var model: Model
        let connection: EngineConnection

        var body: some View {
            TimetableScreen(
                connection: connection, timetable: TimetableFixture.timetable, zoom: $model.zoom,
                isInspecting: $model.isInspecting, appearance: Appearance(),
                go: { model.went = $0 }, scored: { model.score = $0 }
            )
        }
    }

    private enum Key {
        static let right: (String, UInt16) = ("\u{F703}", 124)
        static let enter: (String, UInt16) = ("\r", 36)
        static let escape: (String, UInt16) = ("\u{1B}", 53)
    }

    /// The whole timetable screen, loaded, in a window tall enough that the panel does not
    /// scroll: what is off screen is not in the tree, and nothing here is about scrolling.
    ///
    /// `open` is said here rather than set afterwards because a panel that opens *animates*
    /// open, the display drives the animation, and with the display asleep it never finishes.
    private func screen(
        _ routes: [String: (Int, Any)] = F.routes, open: Bool = false
    ) async -> (HostedWindow, Model, StubEngine.Served) {
        let engine = StubEngine.serve(routes)
        let model = Model()
        model.isInspecting = open
        let hosted = HostedWindow(Screen(model: model, connection: engine.connection), width: 1_280, height: 1_700)
        await hosted.until { hosted.element("Timetable week") != nil }
        await hosted.settle()
        return (hosted, model, engine)
    }

    /// Select the block for session 1 as VoiceOver would, and wait for the panel to fill.
    private func inspected(
        _ routes: [String: (Int, Any)] = F.routes
    ) async -> (HostedWindow, Model, StubEngine.Served) {
        let (hosted, model, engine) = await screen(routes, open: true)
        select(in: hosted)
        await hosted.until { hosted.says("CS101 Programming") }
        await hosted.settle()
        return (hosted, model, engine)
    }

    private func select(in hosted: HostedWindow) {
        hosted.elements.first { $0.label.hasPrefix("CS101") && $0.label.contains("Monday") }?.press()
    }

    private func hasSelection(in hosted: HostedWindow) -> Bool {
        hosted.elements.contains { $0.isSelected && $0.label.hasPrefix("CS101") }
    }

    // MARK: - Opening it

    /// Somebody clicking around is reading the week, which should not narrow under them.
    @Test func selectingABlockDoesNotOpenIt() async {
        let (hosted, model, engine) = await screen()
        defer { hosted.close() }
        select(in: hosted)
        await hosted.until { hasSelection(in: hosted) }
        #expect(hasSelection(in: hosted), "nothing was selected")
        // Long enough for it to have opened, and asked, if it were going to.
        await hosted.settle()
        #expect(!model.isInspecting)
        #expect(!engine.asked.contains(F.inspect), "a closed panel asked about the block")
    }

    @Test func returnOpensItOnTheSelection() async {
        let (hosted, model, _) = await screen()
        defer { hosted.close() }
        focusTheWeek(in: hosted)
        hosted.type(Key.enter.0, code: Key.enter.1)
        await hosted.settle()
        #expect(!model.isInspecting, "opened on no selection")

        hosted.type(Key.right.0, code: Key.right.1)
        await hosted.until { hosted.elements.contains { $0.isSelected && $0.label.contains("Monday") } }
        await hosted.settle()
        hosted.type(Key.enter.0, code: Key.enter.1)
        await hosted.until { model.isInspecting }
        #expect(model.isInspecting)
    }

    @Test func theShortcutOpensAndClosesIt() async {
        let (hosted, model, _) = await screen()
        defer { hosted.close() }
        #expect(hosted.shortcut("i", code: 34, [.option, .command]), "nothing answers ⌥⌘I")
        await hosted.until { model.isInspecting }
        #expect(model.isInspecting)
        hosted.shortcut("i", code: 34, [.option, .command])
        await hosted.until { !model.isInspecting }
        #expect(!model.isInspecting)
    }

    @Test func escapeEmptiesIt() async {
        let (hosted, _, _) = await inspected()
        defer { hosted.close() }
        #expect(hosted.says("CS101 Programming"))
        focusTheWeek(in: hosted)
        hosted.type(Key.escape.0, code: Key.escape.1)
        await hosted.until { hosted.says("Nothing selected") }
        #expect(hosted.says("Nothing selected"))
        #expect(!hosted.says("CS101 Programming"), "the last block is still described")
    }

    private func focusTheWeek(in hosted: HostedWindow) {
        hosted.window.makeKey()
        hosted.window.selectNextKeyView(nil)
    }

    // MARK: - Every field has a home

    /// Where each field the engine sends about a block can be found in the panel.
    ///
    /// Checked against the contract rather than against this list: a field added to the
    /// engine's schema and not to the panel fails here, naming it. `nil` is a field with
    /// nothing to say to a person, and the reason is beside it.
    private static let homes: [String: String?] = [
        "SessionRead.id": nil,  // a number nobody has ever seen; the course and kind name it
        "SessionRead.offering_id": "Pattern: differs in length",  // followed, not read
        "SessionRead.template_id": "Pattern: differs in length",
        "SessionRead.course": "CS101 Programming",
        "SessionRead.kind": "Kind: Lecture",
        "SessionRead.duration_slots": "Length: 1 h",
        "SessionRead.occurrence": "Lecture 4 of its pattern",
        "SessionRead.attendees": "CSE Y1 A, CSE Y1 C",
        "SessionRead.instructors": "Taught by: Dr Shah",
        "SessionRead.required_features": "Room needs: Projector",
        "SessionRead.required_counts": "Workstation, at least: 37",
        "SessionRead.week_pattern": "Weeks: Odd weeks",
        "SessionRead.headcount": "83 students",

        "AssignmentRead.id": nil,  // what an edit is addressed to
        "AssignmentRead.session_id": nil,
        "AssignmentRead.start_slot": "Starts: 09:00",
        "AssignmentRead.end_slot": "Ends, 10:00",
        "AssignmentRead.room": "Room: LH-101 · seats 90",
        "AssignmentRead.is_pinned": "Pinned: no",
        "AssignmentRead.course": "CS101 Programming",
        "AssignmentRead.instructors": "Taught by: Dr Shah",
        "AssignmentRead.attendees": "CSE Y1 A",

        "SessionInspection.timetable_id": nil,  // the header's
        "SessionInspection.session": "CS101 Programming",
        "SessionInspection.pattern": "Pattern: 2 h",
        "SessionInspection.diverges_in": "differs in length",
        "SessionInspection.placement": "Day: Monday",
        "SessionInspection.placed_in": "Placed in 2 drafts",
        "SessionInspection.editable": nil,  // felt as controls that work; see the published test
        "SessionInspection.not_editable_because": nil,  // absent whenever it is editable; same test
        "SessionInspection.hard_violations": "LH-101 is already taken by session 2",
        "SessionInspection.marginal": "Removing this block would lower the penalty by 14.",
        "SessionInspection.penalty": "The whole timetable's penalty is 40.",
        "SessionInspection.involved_in": "Batch B waits three hours on Tuesday.",
        "SessionInspection.constraints": "Never run CS101 lecture 4 and MA102 lecture 0 at the same time",
    ]

    private static func properties(of schema: String) throws -> [String] {
        var root = URL(fileURLWithPath: #filePath)
        while !FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path) {
            root.deleteLastPathComponent()
            try #require(root.pathComponents.count > 1)
        }
        let data = try Data(contentsOf: root.appending(path: "Sources/EngineClient/openapi.json"))
        let document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let schemas = try #require((document["components"] as? [String: Any])?["schemas"] as? [String: Any])
        let properties = try #require((schemas[schema] as? [String: Any])?["properties"] as? [String: Any])
        return properties.keys.sorted()
    }

    @Test func everyFieldOfTheSessionAndItsPlacementHasAHome() async throws {
        var routes = F.routes
        routes[F.inspect] = (200, F.inspection(["placed_in": [
            ["timetable": F.named(7, "Generated"), "status": "draft"],
            ["timetable": F.named(8, "Second try"), "status": "draft"],
        ]]))
        let (hosted, _, _) = await inspected(routes)
        defer { hosted.close() }
        let spoken = hosted.spoken

        for schema in ["SessionRead", "AssignmentRead", "SessionInspection"] {
            for property in try Self.properties(of: schema) {
                let field = "\(schema).\(property)"
                guard let home = Self.homes[field] else {
                    Issue.record("\(field) has no home in the panel")
                    continue
                }
                guard let words = home else { continue }
                #expect(spoken.contains { $0.contains(words) }, "\(field): the panel does not say “\(words)”")
            }
        }
    }

    // MARK: - What it says

    @Test func theOtherSideOfAClashIsNamed() async {
        let (hosted, _, _) = await inspected()
        defer { hosted.close() }
        #expect(hosted.says("With MA102 lecture, Mon 09:00, LH-101"), "a person has never seen “session 2”")
    }

    @Test func aSharedCostIsCalledShared() async {
        let (hosted, _, _) = await inspected()
        defer { hosted.close() }
        #expect(hosted.spoken.contains { $0.contains("Batch B waits") && $0.contains("shared by 3 sessions") && $0.contains("24") })
        #expect(!hosted.spoken.contains { $0.contains("Monday is heavy") && $0.contains("shared") })
    }

    @Test func rulesAreListedByHowTheyApply() async {
        let (hosted, model, _) = await inspected()
        defer { hosted.close() }
        #expect(hosted.element("Withdraw: Never run CS101 lecture 4 and MA102 lecture 0 at the same time") != nil)
        #expect(hosted.says("Through Dr Shah"))
        #expect(hosted.elements.filter { $0.label.hasPrefix("Withdraw") }.count == 1, "a rule about more than this session can be withdrawn from it")
        // Term-wide ones are folded until asked for.
        #expect(!hosted.says("Keep every course in the same room"))
        hosted.element("1 term-wide rule")?.press()
        await hosted.until { hosted.says("Keep every course in the same room") }
        #expect(hosted.says("Keep every course in the same room"))

        hosted.element("Change these on the rules screen")?.press()
        await hosted.until { model.went != nil }
        #expect(model.went == .rules)
    }

    @Test func thePatternIsALinkToItsOffering() async {
        let (hosted, model, _) = await inspected()
        defer { hosted.close() }
        hosted.elements.first { $0.label.hasPrefix("Pattern: differs") }?.press()
        await hosted.until { model.went != nil }
        #expect(model.went == .pattern(offering: 61))
    }

    /// Identity is read and never edited: no control in the panel is named for it.
    @Test func whoAttendsIsNotAControl() async {
        let (hosted, _, _) = await inspected()
        defer { hosted.close() }
        // The panel's own: a block in the grid is a button that says who attends it.
        let buttons = hosted.elements
            .filter { $0.role == NSAccessibility.Role.button.rawValue && !$0.label.contains("Monday") }
            .map(\.spoken)
            .drop { $0 != "Pattern: differs in length" }
        #expect(buttons.count > 8, "the panel's controls were not found: \(buttons)")
        #expect(!buttons.contains { $0.contains("CSE Y1 A") }, "\(buttons)")
        #expect(!buttons.contains { $0.contains("CS101 Programming") })
    }

    @Test func aPublishedSessionSaysWhyItCannotBeEditedAndCannotBe() async {
        let why = "This session is placed in 'Autumn final', which is published."
        var routes = F.routes
        routes[F.inspect] = (200, F.inspection(["editable": false, "not_editable_because": why]))
        let (hosted, _, engine) = await inspected(routes)
        defer { hosted.close() }
        #expect(hosted.says(why))
        for control in ["Kind", "Taught by", "Room needs", "Weeks"] {
            #expect(hosted.element(control)?.isEnabled == false, "\(control) can be pressed")
        }
        hosted.element("Length")?.increment()
        await hosted.settle()
        #expect(!engine.asked.contains(F.dryRun))
    }

    // MARK: - Editing without a pointer

    @Test func everyControlIsReachable() async {
        let (hosted, _, _) = await inspected()
        defer { hosted.close() }
        for control in ["Day", "Starts", "Room", "Pinned", "Kind", "Length", "Taught by",
                        "Room needs", "Quantities", "Weeks", "How strongly", "New rule…"] {
            let found = hosted.element(control)
            #expect(found != nil, "VoiceOver cannot find \(control)")
            #expect(found?.isEnabled != false, "\(control) is disabled")
        }
    }

    @Test func aFieldIsEditedByVoiceOver() async {
        let (hosted, _, engine) = await inspected()
        defer { hosted.close() }
        #expect(hosted.element("Length")?.increment() == true)
        await hosted.until { engine.asked.contains(F.commit) }
        #expect(engine.sent(F.commit)?["duration_slots"] as? Int == 2)

        // The fields are disabled until the edit has been read back.
        await hosted.until { engine.asked.filter { $0 == F.inspect }.count == 2 }
        await hosted.until { hosted.element("Pinned")?.isEnabled == true }
        hosted.element("Pinned")?.press()
        await hosted.until { engine.asked.contains(F.place) }
        #expect(engine.sent(F.place)?["is_pinned"] as? Bool == true)
    }

    @Test func aBlockIsMovedByVoiceOver() async throws {
        let (hosted, _, engine) = await inspected()
        defer { hosted.close() }
        hosted.element("Day")?.press()
        let list = await popover(of: hosted)
        try #require(list != nil, "the list of days did not open")
        try #require(list?.first { $0.label == "Wednesday" }).press()
        await hosted.until { hosted.element("Move here") != nil }
        await hosted.settle()
        #expect(!engine.asked.contains(F.place), "choosing a day moved the block before anybody said to")
        try #require(hosted.element("Move here")).press()
        await hosted.until { engine.asked.contains(F.place) }
        #expect(engine.sent(F.place)?["start_slot"] as? Int == 16)
    }

    /// An edit disables the fields while it is out, and a list opened afterwards has sometimes
    /// kept that: choices, none of which did anything. Seen in the running application and not
    /// reproducible in a window here, so this asks for what prevents it.
    @Test func whatIsInAnOpenListCanBeChosen() async {
        var picked: Int?
        let list = OptionList(
            options: [.init(id: 7, name: "Wednesday")], chosen: [], appearance: Appearance()
        ) { picked = $0 }
        let hosted = HostedWindow(list.disabled(true), width: 300, height: 120)
        defer { hosted.close() }
        await hosted.until { hosted.element("Wednesday") != nil }
        hosted.element("Wednesday")?.press()
        #expect(picked == 7)
    }

    /// The engine counts only what a session needs, so counting a thing says it is needed too.
    @Test func countingAFeatureAlsoAsksForIt() async throws {
        var routes = F.routes
        routes[F.inspect] = (200, F.inspection(["session": F.session(["required_counts": [[String: Any]]()])]))
        let (hosted, _, engine) = await inspected(routes)
        defer { hosted.close() }
        hosted.element("Quantities")?.press()
        try #require(await popover(of: hosted)?.first { $0.label == "Workstation" }).press()
        await hosted.until { engine.asked.contains(F.commit) }
        let sent = engine.sent(F.commit)
        #expect(sent?["required_feature_ids"] as? [Int] == [81, 82])
        let counts = sent?["required_counts"] as? [[String: Int]]
        #expect(counts == [["feature_id": 82, "count": 83]], "one for each student, to begin with")
    }

    /// The elements of whatever popover the window has open.
    private func popover(of hosted: HostedWindow) async -> [HostedWindow.Element]? {
        for _ in 0..<50 {
            if let child = hosted.window.childWindows?.first(where: \.isVisible), let content = child.contentView {
                content.layoutSubtreeIfNeeded()
                let found = HostedWindow.elements(in: content)
                if found.contains(where: { $0.role == NSAccessibility.Role.button.rawValue }) { return found }
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return nil
    }

    @Test func anEditThatBreaksSomethingNamesItAndOffersBothAnswers() async {
        var routes = F.routes
        routes[F.dryRun] = (200, F.report([F.clash], committed: false))
        let (hosted, _, engine) = await inspected(routes)
        defer { hosted.close() }
        hosted.element("Length")?.increment()
        await hosted.until { hosted.element("Change anyway") != nil }
        #expect(hosted.says("This would break a hard rule:"))
        #expect(hosted.says("GENERATED"), "the draft it breaks is not named")
        #expect(hosted.says("Instructor 23 is already teaching session 5."))
        #expect(hosted.says("With PH101 lecture, Mon 11:00, LH-101"))

        hosted.element("Cancel")?.press()
        await hosted.until { hosted.element("Change anyway") == nil }
        #expect(hosted.element("Change anyway") == nil)
        #expect(hosted.element("Length")?.value == "1 h", "a cancelled edit is still drawn")
        #expect(!engine.asked.contains(F.commit))
    }

    @Test func aRefusedMoveIsExplainedUnderTheField() async throws {
        var routes = F.routes
        routes[F.place] = F.refusal(409, "LH-101 is taken.", violations: [
            ["rule": "room_not_double_booked", "message": "LH-101 is taken at day 3, 09:00.", "conflicting_session_id": 4],
        ])
        let (hosted, _, _) = await inspected(routes)
        defer { hosted.close() }
        hosted.element("Day")?.press()
        try #require(await popover(of: hosted)?.first { $0.label == "Wednesday" }).press()
        await hosted.until { hosted.element("Move here") != nil }
        hosted.element("Move here")?.press()
        await hosted.until { hosted.says("LH-101 is taken at day 3") }
        #expect(hosted.says("LH-101 is taken at day 3, 09:00."))
        #expect(hosted.says("With CS101 lecture, Wed 10:00, LH-101"))
        // What was tried is still there to be tried differently; putting it back clears both.
        hosted.element("Put back")?.press()
        await hosted.until { !hosted.says("LH-101 is taken at day 3") }
        #expect(hosted.element("Day")?.value == "Monday")
        #expect(!hosted.says("LH-101 is taken at day 3"))
    }

    @Test func aRuleIsWrittenAgainstABlockInTheWeek() async throws {
        var routes = F.routes
        routes["/api/v1/constraint-catalogue"] = (200, ["invariants": [[String: Any]](), "kinds": [[
            "kind": "not_overlap", "scope": "targeted", "targets": ["session"], "unnarrowed": "sessions",
            "summary_template": "Never run {targets} at the same time", "example": "Never at the same time",
            "params": [[String: Any]](),
        ]]])
        routes["/api/v1/terms/1/sessions?offering_id=61"] = (200, ["total": 2, "items": [
            F.session(), F.session(["id": 44, "occurrence": 5]),
        ]])
        let (hosted, _, _) = await inspected(routes)
        defer { hosted.close() }
        hosted.element("New rule…")?.press()
        await hosted.until { hosted.element("With") != nil }
        await hosted.settle()
        hosted.element("With")?.press()
        let list = try #require(await popover(of: hosted))
        let names = list.filter { $0.role == NSAccessibility.Role.button.rawValue }.map(\.label)
        // This week's blocks first, in reading order and without the block itself; then the
        // course's other sessions.
        #expect(names == ["MA102 lecture, Mon 09:00, LH-101", "CS110 lab, Tue 10:00, Lab 1",
                          "CS101 lecture, Wed 10:00, LH-101", "CS101 Programming — lecture 5"])
    }

    // MARK: - Staying out of the grid's way

    /// Clause 9's count. Selecting, filling the panel, an edit going out and being refused,
    /// and an edit waiting to be confirmed are all the panel's business.
    @Test func nothingThePanelDoesRedrawsTheBlocks() async {
        var routes = F.routes
        routes[F.dryRun] = (200, F.report([F.clash], committed: false))
        routes[F.place] = F.refusal(409, "no")
        let (hosted, _, engine) = await inspected(routes)
        defer { hosted.close() }
        // One of each first: SwiftUI evaluates the blocks once on the first update after a
        // view is mounted, whatever changed (`WeekGridIsolationTests`).
        hosted.element("Pinned")?.press()
        await hosted.settle()
        let blocks = Evaluations.count(.blocks)
        let asked = engine.asked.count
        // Which step it was, because *twice* on a machine nobody can look at is not much to go on.
        var redrawn: [String] = []
        var counted = blocks
        func after(_ step: String) {
            let now = Evaluations.count(.blocks)
            if now != counted { redrawn.append("\(step): \(now - counted)") }
            counted = now
        }

        let placed = engine.asked.filter { $0 == F.place }.count
        hosted.element("Pinned")?.press()
        await hosted.until { engine.asked.filter { $0 == F.place }.count > placed }
        await hosted.until { hosted.element("Pinned")?.isEnabled == true }
        await hosted.settle()
        after("a move refused")
        hosted.element("Length")?.increment()
        await hosted.until { hosted.element("Change anyway") != nil }
        after("an edit asking to be confirmed")
        hosted.element("Cancel")?.press()
        await hosted.settle()
        after("an edit cancelled")
        hosted.elements.first { $0.label.hasPrefix("CS110") }?.press()
        await hosted.until { engine.asked.contains("/api/v1/timetables/7/sessions/3") }
        await hosted.settle()
        after("another block selected")

        #expect(engine.asked.count >= asked + 3, "nothing happened, so this proves nothing about the blocks")
        #expect(Evaluations.count(.blocks) == blocks,
                "the panel redrew the blocks \(Evaluations.count(.blocks) - blocks) times — \(redrawn)")
    }

    /// The guard on the guard, as in the grid's own suite: the blocks do redraw when an edit
    /// changes them.
    @Test func anEditThatChangesTheWeekDoesRedrawTheBlocks() async {
        let (hosted, model, engine) = await inspected()
        defer { hosted.close() }
        engine.after(F.place, [F.grid: (200, TimetableFixture.grid("group", [
            TimetableFixture.column(12, "Batch B", [TimetableFixture.cell(session: 1, at: 0, course: "CS101", pinned: true)]),
        ], report: ["timetable_id": 7, "is_feasible": true, "penalty": 26, "hard_violations": []]))])
        let blocks = Evaluations.count(.blocks)
        hosted.element("Pinned")?.press()
        await hosted.until { model.score == 26 }
        await hosted.settle()
        #expect(Evaluations.count(.blocks) > blocks)
        #expect(model.score == 26, "the sidebar was not told what the timetable costs now")
    }

    /// The panel never describes a session that is not on screen.
    @Test func anEditThatTakesTheBlockOffTheWeekLetsItGo() async {
        let (hosted, _, engine) = await inspected()
        defer { hosted.close() }
        engine.after(F.commit, [F.grid: (200, TimetableFixture.grid("group", [
            TimetableFixture.column(12, "Batch B", [TimetableFixture.cell(session: 2, at: 0, course: "MA102")]),
            TimetableFixture.column(13, "Batch C", [TimetableFixture.cell(session: 1, at: 0, course: "CS101")]),
        ]))])
        hosted.element("Length")?.increment()
        await hosted.until { hosted.says("Nothing selected") }
        #expect(hosted.says("Nothing selected"))
        #expect(hosted.says("CS101 lecture, Mon 09:00, LH-101 is no longer on this week."))
    }
}
