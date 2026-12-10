import EngineClient
import Foundation
import Observation

/// How much of a project actually exists yet.
///
/// The sidebar shows these beside each section, which turns a navigator into a
/// completeness indicator — P7 Act 3's phrase, and the reason the counts are worth a
/// request rather than being left until each screen loads its own.
///
/// Every count is optional and starts nil. **Nil is not zero**: "we have not asked yet"
/// and "there are none" look identical if both render as `0`, and the second one is a
/// prompt to do something while the first is a spinner that finished too early.
@Observable
@MainActor
final class ProjectSummary {
    enum Entity: String, CaseIterable, Sendable {
        case rooms, instructors, courses, groups, constraints
        case buildings, features, departments, programs
        /// Term-scoped, like constraints: a course offered in Autumn is not offered in
        /// Spring, so a single number for "offerings" would be meaningless.
        case offerings
        case institutions, grids, terms

        /// The endpoint that answers with a `Page`, whose `total` is the count.
        var path: String {
            switch self {
            case .rooms: "rooms"
            case .instructors: "instructors"
            case .courses: "courses"
            case .groups: "student-groups"
            case .constraints: "constraints"
            case .buildings: "buildings"
            case .features: "features"
            case .departments: "departments"
            case .programs: "programs"
            case .offerings: "offerings"
            case .institutions: "institutions"
            case .grids: "time-grids"
            case .terms: "terms"
            }
        }

        /// Some things belong to a term rather than to the institution.
        var isTermScoped: Bool { self == .constraints || self == .offerings }
    }

    private(set) var counts: [Entity: Int] = [:]
    private(set) var terms: [Term] = []
    private(set) var selectedTerm: Term?
    /// The selected term's timetables, newest first — nil until asked, like the counts.
    ///
    /// Loaded separately from the counts and after them: the window is usable without the
    /// candidates, and NFR-3's clock stops at the first usable window, so making it wait for
    /// one more request would charge launch for something the sidebar can draw a moment
    /// later.
    private(set) var timetables: [Timetable]?

    /// What a timetable costs now, for those something has read since it was solved.
    ///
    /// `penalty` on the timetable is the solver's, written once; moving a block by hand changes
    /// the real one and not that one. The screen reading a timetable has the validator's
    /// figure, and puts it here, so the sidebar and the header it sits beside cannot show two
    /// numbers for one thing. A timetable nobody has opened keeps its solver's figure, which
    /// is the only one anybody has asked for: judging every candidate to fill in a list would
    /// cost 0.6 s each at the ceiling.
    private var scores: [Int: Int] = [:]

    func note(score: Int, of timetable: Int) {
        guard scores[timetable] != score else { return }
        // It changed while it was being read, so somebody edited it. Editing a session or a
        // rule changes every draft that has it, so what was read of the others is out of date.
        if scores[timetable] != nil { scores = [:] }
        scores[timetable] = score
    }

    func score(of timetable: Timetable) -> Int? { scores[timetable.id] ?? timetable.penalty }

    typealias Timetable = Components.Schemas.TimetableRead

    /// The generated model, named locally so the views do not each spell out where it
    /// comes from. One `typealias` rather than a wrapper struct: a hand-written mirror of
    /// a generated type is a second definition that has to be kept in step by hand.
    typealias Term = Components.Schemas.TermRead

    func count(_ entity: Entity) -> Int? { counts[entity] }

    /// Load what the sidebar needs, tolerating partial failure.
    ///
    /// A count that does not arrive leaves its entry nil and the sidebar shows nothing
    /// beside that row, which is the honest rendering. Failing the whole load because one
    /// endpoint was slow would blank a sidebar that is otherwise correct.
    func load(from connection: EngineConnection) async {
        terms = (try? await connection.run { try await $0.listTerms(.init()).ok.body.json.items }) ?? []
        if selectedTerm == nil { selectedTerm = terms.first }

        for entity in Entity.allCases {
            counts[entity] = await count(entity, using: connection)
        }
    }

    /// One count, or nil if it did not arrive.
    ///
    /// Each is asked for separately and a failure leaves its entry nil, which the sidebar
    /// draws as nothing rather than as zero. Failing the whole load because one endpoint
    /// was slow would blank a sidebar that is otherwise correct.
    ///
    /// **This downloads every row to count them, and there is no way not to.** The engine
    /// has no pagination: `Page` carries `items` and `total`, and no route accepts `limit`
    /// or `offset`. 3.2's hand-written client sent `?limit=1` and a comment claiming this
    /// was "one request rather than a download of every row" — FastAPI ignored the unknown
    /// parameter and the claim was never true. The generated client cannot send it at all,
    /// which is how the falsehood surfaced.
    ///
    /// Acceptable now, at a department's scale. Not at P1's ceiling of 5,000 sessions and
    /// 1,000 instructors, where a sidebar would drag the whole database across loopback on
    /// every window open. Pagination is in the backlog as an engine change.
    private func count(_ entity: Entity, using connection: EngineConnection) async -> Int? {
        // Constraints hang off a term; without one there is nothing to count, which is a
        // different answer from zero and is why this returns before asking.
        if entity.isTermScoped, selectedTerm == nil { return nil }
        let term = selectedTerm?.id
        return try? await connection.run { client -> Int in
            switch entity {
            case .rooms: try await client.listRooms(.init()).ok.body.json.total
            case .instructors: try await client.listInstructors(.init()).ok.body.json.total
            case .courses: try await client.listCourses(.init()).ok.body.json.total
            case .groups: try await client.listGroups(.init()).ok.body.json.total
            case .buildings: try await client.listBuildings(.init()).ok.body.json.total
            case .features: try await client.listFeatures(.init()).ok.body.json.total
            case .departments: try await client.listDepartments(.init()).ok.body.json.total
            case .programs: try await client.listPrograms(.init()).ok.body.json.total
            case .constraints:
                try await client.listConstraints(
                    .init(path: .init(term_id: term ?? 0))
                ).ok.body.json.total
            case .offerings:
                try await client.listOfferings(
                    .init(path: .init(term_id: term ?? 0))
                ).ok.body.json.total
            case .institutions: try await client.listInstitutions().ok.body.json.total
            case .grids: try await client.listTimeGrids().ok.body.json.total
            case .terms: try await client.listTerms(.init()).ok.body.json.total
            }
        }
    }

    func select(_ term: Term) {
        guard term.id != selectedTerm?.id else { return }
        selectedTerm = term
        // Autumn's candidates under Spring's heading would be worse than a moment of none.
        timetables = nil
    }

    /// Ask for the selected term's timetables. A failure leaves them nil, which the sidebar
    /// draws as the plain Timetables row rather than as *no timetables*.
    func loadTimetables(from connection: EngineConnection) async {
        guard let term = selectedTerm?.id else { return }
        let found = try? await connection.run {
            try await $0.listTimetables(path: .init(term_id: term)).ok.body.json.items
        }
        // The term may have changed while the request was out.
        guard term == selectedTerm?.id else { return }
        timetables = found
        // Fresher than anything noted, until a screen reads one of them again.
        scores = scores.filter { id, _ in (found ?? []).contains { $0.id == id } }
    }

    /// Which timetable a stored choice means: that one while it exists, else the newest.
    ///
    /// The choice is stored per project and outlives candidates — a timetable can be deleted,
    /// or the choice can belong to another term. Falling back to the newest is what a person
    /// who has just generated one expects to see, and it is what the route sorts first.
    nonisolated static func timetable(_ chosen: Int?, among candidates: [Timetable]) -> Timetable? {
        candidates.first { $0.id == chosen } ?? candidates.first
    }
}
