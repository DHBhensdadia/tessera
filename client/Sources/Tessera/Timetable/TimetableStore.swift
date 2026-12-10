import DesignSystem
import EngineClient
import Foundation
import Observation

/// One timetable, read one subject's week at a time.
///
/// **One request per pivot, and none per subject** (D6). The grid route is asked for the
/// whole pivot — every group, or every instructor, or every room — and the answer is kept;
/// choosing a different subject reads a column that is already here. 5.1's plan measured the
/// alternative: a subject switch as a request costs about 40 ms at department scale and 350 ms
/// at the NFR-9 ceiling, every time, because the engine loads the term again to answer it.
/// The whole pivot is one such load: measured in part 3, 67 ms and 325 KiB for a department's
/// groups, and 0.88 s and 3.3 MiB at the ceiling, once per pivot rather than once per click.
///
/// **Changing pivot keeps the old grid on screen until the new one has arrived.** A grid
/// that empties itself while loading reads as a timetable that lost its contents.
///
/// **The violation count is the validator's**, not the solver's claim about its own answer —
/// the console's rule since 4.8, because two readings of one timetable that agree are evidence
/// and one reading is not. It arrives with the grid, which the engine could not draw without
/// judging the timetable anyway (5.2 D9): asking for it separately ran the validator twice for
/// one picture, about 450 ms of it at the ceiling, after every edit.
@Observable
@MainActor
final class TimetableStore {
    typealias Candidate = Components.Schemas.TimetableRead
    typealias Report = Components.Schemas.GridView.reportPayload

    /// The three documents a timetabling committee produces.
    enum Pivot: String, CaseIterable, Identifiable, Sendable {
        case group, instructor, room

        var id: String { rawValue }

        var title: String {
            switch self {
            case .group: "Groups"
            case .instructor: "Instructors"
            case .room: "Rooms"
            }
        }

        /// What one subject of this pivot is called, for a menu that says *Choose a room*.
        var noun: String {
            switch self {
            case .group: "group"
            case .instructor: "instructor"
            case .room: "room"
            }
        }
    }

    /// One thing a timetable can be read for, and how much of it there is.
    struct Subject: Identifiable, Hashable, Sendable {
        let id: Int
        let name: String
        /// Sessions in this subject's week. Zero is a subject with nothing scheduled — a room
        /// the solver never used, an instructor with no teaching this term.
        let blocks: Int
        /// Slots holding more than one session.
        let clashes: Int
    }

    /// The block filters (D11). Each one **dims** what it does not match and hides nothing:
    /// a timetable that hid a session would show free time that is not free.
    struct Filters: Hashable, Sendable {
        var conflictsOnly = false
        var pinnedOnly = false
        /// A course code, or nil for every course.
        var course: String?

        var isActive: Bool { conflictsOnly || pinnedOnly || course != nil }

        func admits(_ block: WeekBlock) -> Bool {
            (!conflictsOnly || block.isBroken)
                && (!pinnedOnly || block.isPinned)
                && (course.map { $0 == block.title } ?? true)
        }
    }

    let connection: EngineConnection
    let timetable: Candidate

    private(set) var week: Week?
    private(set) var pivot: Pivot = .group
    /// The pivot on screen, decoded, as the engine sent it.
    private(set) var columns: [Components.Schemas.GridColumn] = []
    private(set) var report: Report?
    /// Courses in the whole term that had to share a colour with a course they meet.
    private(set) var tintsReused = 0
    /// Setting it rebuilds `blocks` — always, not only when the id differs, because group 3
    /// and room 3 are the same id in two pivots and different weeks.
    private(set) var subject: Int? {
        didSet { blocks = Self.week(of: column, in: pivot) }
    }
    /// True between asking for a pivot and having it.
    private(set) var isLoading = false
    var filters = Filters()
    var notice: String?

    /// The subject chosen in each pivot, so going from groups to rooms and back returns to the
    /// group you were reading rather than to the first one again.
    private var chosen: [Pivot: Int] = [:]

    /// The pivot last asked for, which is not the one on screen while a request is out.
    private var wanted: Pivot = .group
    /// How many times the timetable has changed under this store. A grid asked for before a
    /// change and answered after it is a picture of something that is no longer true.
    private var changes = 0

    init(connection: EngineConnection, timetable: Candidate) {
        self.connection = connection
        self.timetable = timetable
    }

    // MARK: - Loading

    /// The week's shape and the first pivot, which brings the validator's report with it.
    ///
    /// Asked for together, because neither needs the other: the screen can draw as soon as
    /// both are here, and the slower — the grid, at the ceiling — is not queued behind the
    /// week's two small requests.
    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let shape = TeachingWeek.load(connection, term: timetable.term_id)
            async let pivoted = fetch(pivot)
            let (week, grid) = try await (shape, pivoted)
            self.week = week
            show(grid, as: pivot)
        } catch {
            notice = EngineFailure.unwrap(error).message
        }
    }

    /// Read the timetable another way. One request; the subject is reset to whatever was
    /// last chosen in that pivot, or to the first with teaching in it.
    func select(_ pivot: Pivot) async {
        guard pivot != self.pivot || columns.isEmpty else { return }
        wanted = pivot
        isLoading = true
        defer { isLoading = false }
        do {
            try await read(pivot)
        } catch {
            // The grid already on screen stays. It is still a true picture of the pivot it
            // says it is; a notice says why the new one did not arrive.
            wanted = self.pivot
            notice = EngineFailure.unwrap(error).message
        }
    }

    /// Read the pivot on screen again, because the timetable has changed.
    ///
    /// The whole pivot rather than the block that was edited: moving one session can break or
    /// mend its clash partner, which is another block and may be another subject's week. The
    /// old grid stays up until the new one lands.
    func refresh() async {
        changes += 1
        do {
            try await read(wanted)
        } catch {
            notice = EngineFailure.unwrap(error).message
        }
    }

    /// Fetch a pivot and show it — unless, by the time it arrives, it is not the pivot wanted
    /// or not the timetable it was read from.
    private func read(_ pivot: Pivot) async throws {
        while true {
            let asked = changes
            let grid = try await fetch(pivot)
            guard pivot == wanted else { return }
            if asked == changes { return show(grid, as: pivot) }
        }
    }

    /// Read another subject's week. Local: the column is already here.
    func select(subject id: Int) {
        guard subjects.contains(where: { $0.id == id }) else { return }
        subject = id
        chosen[pivot] = id
    }

    private func fetch(_ pivot: Pivot) async throws -> Components.Schemas.GridView {
        try await connection.run { [id = timetable.id] in
            try await $0.gridView(path: .init(timetable_id: id), query: .init(pivot: pivot.rawValue)).ok.body.json
        }
    }

    /// Everything derived from the whole pivot is worked out here, once, rather than read
    /// as a computed property by every body that wants it. At the NFR-9 ceiling the group
    /// pivot is 560 columns and 5,039 cells; recomputing the subject list and the
    /// not-drawn check on each evaluation of the header made two frames in six hundred late
    /// while cycling subjects, and computing them here made it none (5.1 part 3).
    private func show(_ grid: Components.Schemas.GridView, as pivot: Pivot) {
        self.pivot = pivot
        report = grid.report
        columns = grid.columns ?? []
        placed = Self.placed(in: columns)
        tintsReused = grid.tints_reused ?? 0
        subjects = columns.map { Self.subject($0, in: pivot) }
        violationsNotDrawn = Self.notDrawn(report, in: columns)
        subject = Self.opening(columns, remembered: chosen[pivot])
        if let subject { chosen[pivot] = subject }
    }

    /// Which subject a pivot opens on.
    ///
    /// The one chosen last time, if it is still there; otherwise **the first with teaching in
    /// it** — not the first by name, which opens on an empty week whenever the solver did not
    /// use whatever sorts first. The console has made the same choice since 4.8; the exit test
    /// names it because the obvious implementation gets it wrong.
    static func opening(_ columns: [Components.Schemas.GridColumn], remembered: Int?) -> Int? {
        if let remembered, columns.contains(where: { $0.subject.id == remembered }) { return remembered }
        return (columns.first { !($0.cells ?? []).isEmpty } ?? columns.first)?.subject.id
    }

    // MARK: - What the screen reads

    private(set) var subjects: [Subject] = []

    private static func subject(_ column: Components.Schemas.GridColumn, in pivot: Pivot) -> Subject {
        Subject(
            id: column.subject.id,
            name: column.subject.name ?? "\(pivot.noun.capitalized) \(column.subject.id)",
            blocks: column.cells?.count ?? 0,
            clashes: column.clashes ?? 0
        )
    }

    var current: Subject? { subjects.first { $0.id == subject } }

    /// Every session in the pivot, by id, for naming the other side of a clash. The engine's
    /// sentence says *session 4*, and a person has never seen a session's number.
    private var placed: [Int: Components.Schemas.GridCell] = [:]

    private static func placed(in columns: [Components.Schemas.GridColumn]) -> [Int: Components.Schemas.GridCell] {
        var found: [Int: Components.Schemas.GridCell] = [:]
        for column in columns {
            for cell in column.cells ?? [] { found[cell.session_id] = cell }
        }
        return found
    }

    /// A session the way somebody reading the screen would say it: *MA102 lecture, Mon 09:00,
    /// LH-101*. Nil when this pivot draws it on nobody's week.
    func name(ofSession id: Int) -> String? {
        guard let cell = placed[id] else { return nil }
        let what = [cell.label, cell.kind ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        let when = week.map {
            "\($0.name(ofDay: $0.day(of: cell.start_slot))) \($0.label(forSlotOfDay: $0.slotOfDay(cell.start_slot)))"
        }
        return [what, when, cell.room?.name].compactMap { $0 }.joined(separator: ", ")
    }

    private var column: Components.Schemas.GridColumn? {
        columns.first { $0.subject.id == subject }
    }

    /// The subject's week as the design system draws it. Rebuilt when the subject changes,
    /// not on every read: the header, the warnings, the filters and the grid all ask.
    private(set) var blocks: [WeekBlock] = []

    private static func week(of column: Components.Schemas.GridColumn?, in pivot: Pivot) -> [WeekBlock] {
        guard let column else { return [] }
        let name = column.subject.name
        return (column.cells ?? []).map { block($0, in: pivot, of: name) }
    }

    /// Blocks a filter does not match. They stay where they are, drawn quietly.
    var dimmed: Set<WeekBlock.ID> {
        guard filters.isActive else { return [] }
        return Set(blocks.filter { !filters.admits($0) }.map(\.id))
    }

    /// Every course in the week, for the course filter.
    var courses: [String] { Array(Set(blocks.map(\.title))).sorted() }

    /// Courses in *this* week that share a colour with another course in it.
    var tintRepeats: Int { column?.tint_repeats ?? 0 }

    /// The validator's count of hard violations in the whole timetable.
    var hardViolations: Int? { report.map { $0.hard_violations?.count ?? 0 } }

    /// Sessions the validator says break a hard rule that no block in this pivot is drawn as
    /// breaking.
    ///
    /// Empty whenever the projection and the validator agree, which they do by construction —
    /// the grid route asks the same validator. Computed anyway, and stated when it is not
    /// empty, because clause 4 of the exit test is a promise about what a person can *see*,
    /// and the cheapest way to keep a promise honest is to check it where it is shown.
    private(set) var violationsNotDrawn: Set<Int> = []

    private static func notDrawn(_ report: Report?, in columns: [Components.Schemas.GridColumn]) -> Set<Int> {
        guard let report else { return [] }
        let reported = Set((report.hard_violations ?? []).compactMap(\.session_id))
        guard !reported.isEmpty else { return [] }
        let drawn = Set(
            columns.flatMap { $0.cells ?? [] }
                .filter { !($0.broken_rules ?? []).isEmpty || $0.has_violation == true }
                .map(\.session_id)
        )
        return reported.subtracting(drawn)
    }

    /// The score by rule, highest cost first, as the validator reads it now.
    var breakdown: [(rule: String, cost: Int)] {
        (report?.penalty_breakdown?.additionalProperties ?? [:])
            .map { (RuleName.sentence($0.key), $0.value) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }

    // MARK: - From the wire to the grid

    /// One placed session as the grid draws it.
    ///
    /// **The details leave out whose week this is.** Every block on room LH-101's week saying
    /// *LH-101*, or every lab on batch A's week saying *batch A*, is a line spent on nothing —
    /// and at the standard zoom a one-hour block has room for two. What stays is what the
    /// pivot is read to answer, most important first, because a block drops lines from the
    /// end when it runs out of height:
    ///
    /// - a group's week — **where**, then what kind, then who teaches, then who else attends
    ///   (*CE Year 1* on a batch's week is what says a lecture is shared);
    /// - an instructor's week — where, then **for whom**, then what kind;
    /// - a room's week — **for whom**, then who teaches, then what kind.
    static func block(_ cell: Components.Schemas.GridCell, in pivot: Pivot, of subject: String?) -> WeekBlock {
        let kind = (cell.kind ?? "").isEmpty ? nil : cell.kind?.capitalized
        let room = pivot == .room ? nil : cell.room?.name
        let instructors = (cell.instructors ?? []).filter { pivot != .instructor || $0 != subject }
        let attendees = (cell.attendees ?? []).filter { pivot != .group || $0 != subject }
        let teaching = instructors.isEmpty ? nil : instructors.joined(separator: ", ")
        let audience = attendees.isEmpty ? nil : attendees.joined(separator: ", ")
        let details: [String] = switch pivot {
        case .group: [room, kind, teaching, audience].compactMap { $0 }
        case .instructor: [room, audience, kind, teaching].compactMap { $0 }
        case .room: [audience, teaching, kind].compactMap { $0 }
        }

        // The pivot's own double booking first: on LH-110's week a block that breaks three rules
        // is there because of the room, and a block keeps only the lines that fit.
        let own = "\(pivot.rawValue)_not_double_booked"
        let rules = cell.broken_rules ?? []
        var problems = (rules.filter { $0 == own } + rules.filter { $0 != own }).map(RuleName.short)
        // The flag without the names should not happen — both come from one reading — but if
        // it does, a block that says nothing is a violation drawn as a valid session.
        if problems.isEmpty, cell.has_violation == true { problems = ["breaks a hard rule"] }

        return WeekBlock(
            id: cell.session_id,
            start: cell.start_slot,
            duration: cell.duration_slots,
            title: cell.label,
            details: details,
            tint: CourseTint(slot: cell.tint_slot ?? 0),
            isPinned: cell.is_pinned ?? false,
            problems: problems
        )
    }
}

/// A rule's key, in words a person reads.
///
/// The engine names rules by stable keys — `room_not_double_booked`, `minimise_group_gaps` —
/// so the interface can look them up across releases. The console shows them with the
/// underscores replaced, which reads *"room not double booked"* on a block that is double
/// booked. The seven hard rules get a phrase that says what is **wrong**; anything else, the
/// soft kinds and any rule added later, falls back to the key in sentence case, so an
/// unknown rule is still shown rather than dropped.
enum RuleName {
    static func short(_ key: String) -> String {
        switch key {
        case "room_not_double_booked": "room double-booked"
        case "instructor_not_double_booked": "instructor double-booked"
        case "group_not_double_booked": "group double-booked"
        case "room_fits_group": "room too small"
        case "room_has_required_features": "room lacks a feature"
        case "availability_respected": "during unavailability"
        case "breaks_protected": "runs into a break"
        default: key.replacingOccurrences(of: "_", with: " ")
        }
    }

    static func sentence(_ key: String) -> String {
        let words = short(key)
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
