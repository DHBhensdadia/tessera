import DesignSystem
import EngineClient
import Foundation
import Observation

/// One block, inspected: what the engine says about it, and the edits made to it.
///
/// **A store of its own rather than part of `TimetableStore`** (5.2 D11). Everything here
/// changes while the grid does not — a panel filling in, a dry run going out, a refusal coming
/// back — and the grid's body reads `TimetableStore`. Kept there, every one of those would
/// re-evaluate a hundred blocks to draw the same picture. The selection is the only thing the
/// two share.
///
/// **No legality here.** What an edit would break is the engine's dry run; why a move is
/// refused is the validator's sentence, repeated. A rule checked in Swift would be a second
/// validator (#5).
@Observable
@MainActor
final class SessionInspector {
    typealias Inspection = Components.Schemas.SessionInspection
    typealias Change = Components.Schemas.SessionUpdate

    /// What can be edited, so that what came of an edit is said beside the thing edited.
    enum Field: String, CaseIterable, Sendable {
        case kind, duration, instructors, features, counts, weekPattern
        case position, pin
        case rules
    }

    /// An edit that would break something, waiting for a person to say whether to make it.
    struct Pending: Equatable {
        let field: Field
        let change: Change
        /// Only the drafts it would break something in.
        let consequences: [Components.Schemas.EditConsequence]

        var count: Int { consequences.reduce(0) { $0 + ($1.added?.count ?? 0) } }
    }

    /// Why an edit did not happen, in the engine's words.
    struct Refusal: Equatable {
        struct Line: Equatable {
            let message: String
            /// The session in the way, when a clash has one.
            var other: Int?
        }

        let lines: [Line]

        /// Every reason the engine gave. A refused move's `detail` is its first violation's
        /// sentence, so the violations replace it rather than follow it.
        init(_ failure: EngineFailure) {
            let violations = failure.problem?.violations ?? []
            if !violations.isEmpty {
                lines = violations.map { Line(message: $0.message, other: $0.conflictingSession) }
            } else if !failure.fields.isEmpty {
                lines = failure.fields.map {
                    Line(message: $0.hint.isEmpty ? $0.message : "\($0.message) \($0.hint)")
                }
            } else {
                lines = [Line(message: failure.message)]
            }
        }
    }

    private let connection: EngineConnection
    let timetable: Int
    let term: Int

    /// The session asked about. The inspection is nil until its answer arrives.
    private(set) var session: Int?
    private(set) var inspection: Inspection?
    /// An edit is on its way to the engine, so another should not start.
    private(set) var isWorking = false
    private(set) var pending: Pending?
    private(set) var refusals: [Field: Refusal] = [:]
    /// Why the session could not be read at all, which belongs to no field.
    private(set) var notice: String?

    /// What an edit can be changed *to*. Read once, when the panel first opens.
    private(set) var rooms: [Chooser.Option] = []
    private(set) var instructors: [Chooser.Option] = []
    private(set) var features: [Chooser.Option] = []
    private var hasChoices = false

    /// Why those could not be read. Apart from `notice`, which the next inspection clears: this
    /// is still true after it.
    private(set) var choicesNotice: String?

    /// What a rule naming this session could say. Read once, when the first one is written.
    private(set) var kinds: [Components.Schemas.ConstraintKindRead] = []

    /// Told that the timetable on screen is no longer the one in the file.
    var onEdit: @MainActor () async -> Void = {}

    init(connection: EngineConnection, timetable: Int, term: Int) {
        self.connection = connection
        self.timetable = timetable
        self.term = term
    }

    // MARK: - Reading

    /// How long a selection must rest before it is asked about. Somebody walking a week with
    /// the arrow keys passes twenty blocks to reach one; at the ceiling each inspection is
    /// 0.6 s of engine, and the twenty in between were never read.
    static let settling = Duration.milliseconds(80)

    /// The inspection that is out, if one is.
    private var reading: Task<Void, Never>?

    /// Inspect a session, or nothing. Run in a task that is cancelled when the selection moves.
    func inspect(_ id: Int?) async {
        if id != session {
            session = id
            inspection = nil
            pending = nil
            refusals = [:]
            notice = nil
        }
        guard let id else { return }
        guard (try? await Task.sleep(for: Self.settling)) != nil else { return }
        // One at a time, and never called back. The engine finishes an inspection whether or
        // not anybody is still waiting for it, so abandoning one and asking for the next does
        // not replace the work, it adds to it. At the ceiling, clicking through thirty blocks
        // left the next change of pivot waiting thirty-nine seconds behind answers to
        // questions nobody was asking any more.
        while let reading { await reading.value }
        // Somebody who moved on while this waited has been waiting for another block since.
        guard !Task.isCancelled, id == session else { return }
        let task = Task {
            await read(id)
            // Cleared here rather than by whoever waited: two can be waiting, and the one that
            // wakes first must not find a finished task and wait on it again for ever.
            reading = nil
        }
        reading = task
        await task.value
    }

    /// Read it again, because something about it changed.
    func reread() async {
        if let session { await read(session) }
    }

    private func read(_ id: Int) async {
        do {
            let found = try await connection.run { [timetable] in
                try await $0.inspectSession(path: .init(timetable_id: timetable, session_id: id)).ok.body.json
            }
            // The selection may have moved while the request was out.
            guard id == session else { return }
            inspection = found
            notice = nil
        } catch {
            // A cancelled request fails too, and the selection that cancelled it is not a fault.
            guard id == session, !Task.isCancelled else { return }
            notice = EngineFailure.unwrap(error).message
        }
    }

    /// The rooms, instructors and features an edit can choose between.
    ///
    /// A failure leaves them empty and is asked again next time: the panel can still be read
    /// and most of it edited, and refusing to show a session because a list of rooms was slow
    /// would be the wrong trade.
    func loadChoices() async {
        guard !hasChoices else { return }
        do {
            async let rooms = connection.run { try await $0.listRooms().ok.body.json.items }
            async let instructors = connection.run { try await $0.listInstructors().ok.body.json.items }
            async let features = connection.run { try await $0.listFeatures().ok.body.json.items }
            self.rooms = try await rooms.map { .init(id: $0.id, name: "\($0.name) · seats \($0.capacity)") }
            self.instructors = try await instructors.map { .init(id: $0.id, name: $0.name) }
            self.features = try await features.map { .init(id: $0.id, name: $0.name) }
            hasChoices = true
            choicesNotice = nil
        } catch {
            guard !Task.isCancelled else { return }
            choicesNotice = "What can be chosen here did not load. " + EngineFailure.unwrap(error).message
        }
    }

    // MARK: - Editing the session

    /// Make a change — after asking what it would break.
    ///
    /// Nothing: it is made, one round trip later, and nobody is asked anything. Something: it
    /// waits in `pending` for a person (D10). A dialog on every edit is one people learn to
    /// click through; one that appears only when the edit breaks something gets read.
    func edit(_ field: Field, _ change: Change) async {
        await work(field) { id in
            let preview = try await self.send(change, to: id, dryRun: true)
            let broken = (preview.consequences ?? []).filter { !($0.added ?? []).isEmpty }
            guard broken.isEmpty else {
                guard id == self.session else { return false }
                self.pending = Pending(field: field, change: change, consequences: broken)
                return false
            }
            _ = try await self.send(change, to: id, dryRun: false)
            return true
        }
    }

    /// *Change anyway.*
    func confirm() async {
        guard let pending else { return }
        await work(pending.field) { id in
            _ = try await self.send(pending.change, to: id, dryRun: false)
            return true
        }
    }

    /// *Cancel.* Nothing to undo: the fields draw the inspection, which never changed.
    func cancel() { pending = nil }

    private func send(
        _ change: Change, to id: Int, dryRun: Bool
    ) async throws -> Components.Schemas.SessionEditReport {
        try await connection.run {
            try await $0.updateSession(
                path: .init(session_id: id), query: .init(dry_run: dryRun), body: .json(change)
            ).ok.body.json
        }
    }

    // MARK: - Editing the placement

    /// Move it, change its room, or both — as one move, so going from Monday 9 to Tuesday 14
    /// does not need Tuesday 9 to be free on the way.
    func move(start: Int, room: Int?) async {
        guard let placement = inspection?.placement else { return }
        await place(.position, placement.id, .init(
            room_id: room == placement.room?.id ? nil : room,
            start_slot: start == placement.start_slot ? nil : start
        ))
    }

    func pin(_ pinned: Bool) async {
        guard let placement = inspection?.placement else { return }
        await place(.pin, placement.id, .init(is_pinned: pinned))
    }

    private func place(
        _ field: Field, _ assignment: Int, _ change: Components.Schemas.AssignmentUpdate
    ) async {
        await work(field) { _ in
            _ = try await self.connection.run {
                try await $0.updateAssignment(path: .init(assignment_id: assignment), body: .json(change)).ok
            }
            return true
        }
    }

    // MARK: - Rules

    /// Retune a rule that names this session, or switch it on or off.
    func change(_ rule: Int, to change: Components.Schemas.ConstraintUpdate) async {
        await work(.rules) { _ in
            _ = try await self.connection.run {
                try await $0.updateConstraint(path: .init(constraint_id: rule), body: .json(change)).ok
            }
            return true
        }
    }

    func withdraw(_ rule: Int) async {
        await work(.rules) { _ in
            _ = try await self.connection.run {
                try await $0.deleteConstraint(path: .init(constraint_id: rule))
            }
            return true
        }
    }

    /// Write a rule naming this session and others. True if it was written.
    func write(_ rule: RuleDraft) async -> Bool {
        guard let session else { return false }
        var body = Components.Schemas.ConstraintCreate(kind: rule.kind)
        body.targets = ([session] + rule.others.sorted()).map { .init(id: $0, kind: .session) }
        body.params = .init(additionalProperties: rule.params)
        body.is_hard = rule.isHard
        body.weight = rule.weight
        let wire = body
        return await work(.rules) { _ in
            _ = try await self.connection.run { [term = self.term] in
                try await $0.createConstraint(path: .init(term_id: term), body: .json(wire)).created
            }
            return true
        }
    }

    /// A rule about this session, before it is written.
    struct RuleDraft {
        var kind: Components.Schemas.ConstraintKind
        var others: Set<Int> = []
        var params: [String: Int] = [:]
        var isHard = false
        var weight = 5
    }

    /// The kinds of rule that can name sessions.
    func loadKinds() async {
        guard kinds.isEmpty else { return }
        do {
            kinds = try await connection.run { try await $0.constraintCatalogue().ok.body.json }.kinds
                .filter { $0.scope == .targeted && $0.targets.contains(.session) }
        } catch {
            refusals[.rules] = Refusal(EngineFailure.unwrap(error))
        }
    }

    /// The other sessions of this session's course, for a rule between them.
    func siblings() async -> [Components.Schemas.SessionRead] {
        guard let mine = inspection?.session else { return [] }
        let found = try? await connection.run { [term] in
            try await $0.listSessions(
                path: .init(term_id: term), query: .init(offering_id: mine.offering_id)
            ).ok.body.json.items
        }
        return (found ?? []).filter { $0.id != mine.id }
    }

    /// Forget why something was refused — the person has moved on from the attempt.
    func dismiss(_ field: Field) { refusals[field] = nil }

    // MARK: - One edit at a time

    /// Run an edit, and if it changed anything read everything it could have changed.
    ///
    /// Returns whether it changed anything. The grid and the panel are read together: they
    /// are two pictures of one timetable, and one of them being a second behind is the panel
    /// saying a clash is mended beside a grid still drawing it red.
    @discardableResult
    private func work(_ field: Field, _ edit: (Int) async throws -> Bool) async -> Bool {
        guard let id = session, !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        refusals[field] = nil
        pending = nil
        do {
            guard try await edit(id) else { return false }
        } catch {
            if id == session { refusals[field] = Refusal(EngineFailure.unwrap(error)) }
            return false
        }
        async let grid: Void = onEdit()
        async let panel: Void = read(id)
        _ = await (grid, panel)
        return true
    }
}
