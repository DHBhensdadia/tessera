import DesignSystem
import EngineClient
import SwiftUI

/// What the session is — the fields that may diverge from its pattern, each committed on its
/// own the moment it is finished with (D10).
///
/// **Stateless on purpose.** Every control draws the inspection, so a cancelled or refused
/// edit leaves nothing to undo: the control never showed anything but what is true.
struct ShapeFields: View {
    let inspector: SessionInspector
    let inspection: SessionInspector.Inspection
    let week: Week
    let nameOf: (Int) -> String?
    let appearance: Appearance

    private var session: Components.Schemas.SessionRead { inspection.session }
    private var pattern: SessionInspector.Inspection.patternPayload? { inspection.pattern }

    private func diverges(_ field: String) -> Bool { (inspection.diverges_in ?? []).contains(field) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.snug.points) {
            Group {
                kind
                length
                taught
                needs
                quantities
                weeks
            }
            .disabled(!inspection.editable || inspector.isWorking)
        }
    }

    // MARK: - One field each

    @ViewBuilder private var kind: some View {
        let kinds = Components.Schemas.SessionKind.allCases
        PanelField("Kind", pattern: diverges("kind") ? pattern?.kind.rawValue.capitalized : nil, appearance: appearance) {
            ChoiceMenu(
                label: "Kind",
                options: kinds.enumerated().map { .init(id: $0.offset, name: $0.element.rawValue.capitalized) },
                selected: kinds.firstIndex(of: session.kind),
                appearance: appearance
            ) { chosen in
                commit(.kind) { $0.kind = .init(rawValue: kinds[chosen].rawValue) }
            }
        }
        aftermath(.kind)
    }

    @ViewBuilder private var length: some View {
        PanelField(
            "Length", pattern: diverges("duration_slots") ? pattern.map { Self.span($0.duration_slots, in: week) } : nil,
            appearance: appearance
        ) {
            StepField(
                label: "Length", value: session.duration_slots, range: 1...max(week.slotsPerDay, session.duration_slots),
                shown: Self.span(session.duration_slots, in: week), appearance: appearance
            ) { slots in commit(.duration) { $0.duration_slots = slots } }
        }
        aftermath(.duration)
    }

    @ViewBuilder private var taught: some View {
        let mine = session.instructors ?? []
        PanelField(
            "Taught by", pattern: diverges("instructors") ? Self.names(pattern?.instructors) : nil, appearance: appearance
        ) {
            ChoicesMenu(
                label: "Taught by", options: inspector.instructors, selected: Set(mine.map(\.id)),
                names: mine.map { $0.name ?? "Instructor \($0.id)" }, empty: "Nobody", appearance: appearance
            ) { chosen in commit(.instructors) { $0.instructor_ids = chosen.sorted() } }
        }
        aftermath(.instructors)
    }

    @ViewBuilder private var needs: some View {
        let mine = session.required_features ?? []
        PanelField(
            "Room needs", pattern: diverges("required_features") ? Self.names(pattern?.required_features) : nil,
            appearance: appearance
        ) {
            ChoicesMenu(
                label: "Room needs", options: inspector.features, selected: Set(mine.map(\.id)),
                names: mine.map { $0.name ?? "Feature \($0.id)" }, empty: "Nothing special", appearance: appearance
            ) { chosen in commit(.features) { $0.required_feature_ids = chosen.sorted() } }
        }
        aftermath(.features)
    }

    /// *Thirty workstations*, rather than *a workstation*: a feature counted, not just present.
    @ViewBuilder private var quantities: some View {
        let mine = session.required_counts ?? []
        let free = inspector.features.filter { option in !mine.contains { $0.feature_id == option.id } }
        PanelField(
            "Quantities", pattern: diverges("required_counts") ? counted(pattern?.required_counts) : nil,
            appearance: appearance
        ) {
            VStack(alignment: .leading, spacing: Spacing.tight.points) {
                ForEach(mine, id: \.feature_id) { line in
                    HStack(spacing: Spacing.snug.points) {
                        Text(feature(line.feature_id)).font(Typography.body.font)
                        Spacer(minLength: 0)
                        NumberBox(label: "\(feature(line.feature_id)), at least", value: line.count, appearance: appearance) {
                            set(line.feature_id, to: $0)
                        }
                        Button { set(line.feature_id, to: nil) } label: {
                            Image(systemName: "minus.circle").contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(appearance.swiftUI(TextRole.secondary))
                        .accessibilityLabel("Stop counting \(feature(line.feature_id))")
                    }
                }
                ChoiceMenu(
                    label: "Quantities", options: free, selected: nil,
                    fallback: mine.isEmpty ? "None counted" : "Count another", appearance: appearance
                ) {
                    // One per student is the quantity most often meant, and it is a start
                    // that is typed over rather than a form to fill in first.
                    set($0, to: max(1, session.headcount ?? 1))
                }
            }
        }
        aftermath(.counts)
    }

    @ViewBuilder private var weeks: some View {
        let every = Components.Schemas.WeekPattern.allCases
        let mine = session.week_pattern ?? .every_week
        PanelField(
            "Weeks", pattern: diverges("week_pattern") ? Self.weeks(pattern?.week_pattern ?? .every_week) : nil,
            appearance: appearance
        ) {
            ChoiceMenu(
                label: "Weeks",
                options: every.enumerated().map { .init(id: $0.offset, name: Self.weeks($0.element)) },
                selected: every.firstIndex(of: mine), appearance: appearance
            ) { chosen in commit(.weekPattern) { $0.week_pattern = .init(rawValue: every[chosen].rawValue) } }
        }
        aftermath(.weekPattern)
    }

    // MARK: - Committing

    private func commit(_ field: SessionInspector.Field, _ set: (inout SessionInspector.Change) -> Void) {
        var change = SessionInspector.Change()
        set(&change)
        Task { await inspector.edit(field, change) }
    }

    private func set(_ feature: Int, to count: Int?) {
        var counts = Dictionary(uniqueKeysWithValues: (session.required_counts ?? []).map { ($0.feature_id, $0.count) })
        counts[feature] = count
        // A feature can be counted only if it is needed, so counting one asks for it too.
        let needed = Set((session.required_features ?? []).map(\.id))
        commit(.counts) { change in
            if count != nil, !needed.contains(feature) {
                change.required_feature_ids = needed.union([feature]).sorted()
            }
            change.required_counts = counts.sorted { $0.key < $1.key }.map { .init(count: $0.value, feature_id: $0.key) }
        }
    }

    private func aftermath(_ field: SessionInspector.Field) -> some View {
        Aftermath(field, of: inspector, nameOf: nameOf, appearance: appearance)
    }

    // MARK: - In words

    private func feature(_ id: Int) -> String {
        inspector.features.first { $0.id == id }?.name ?? "Feature \(id)"
    }

    private func counted(_ counts: [Components.Schemas.FeatureCount]?) -> String {
        guard let counts, !counts.isEmpty else { return "none" }
        return counts.map { "\($0.count) × \(feature($0.feature_id))" }.joined(separator: ", ")
    }

    static func names(_ references: [Components.Schemas.Reference]?) -> String {
        guard let references, !references.isEmpty else { return "none" }
        return references.map { $0.name ?? "\($0.id)" }.joined(separator: ", ")
    }

    static func weeks(_ pattern: Components.Schemas.WeekPattern) -> String {
        switch pattern {
        case .every_week: "Every week"
        case .odd_weeks: "Odd weeks"
        case .even_weeks: "Even weeks"
        }
    }

    /// A length as a person says it: *1 h 30 min*.
    static func span(_ slots: Int, in week: Week) -> String {
        let minutes = slots * week.slotMinutes
        return [minutes / 60 > 0 ? "\(minutes / 60) h" : nil, minutes % 60 > 0 ? "\(minutes % 60) min" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }
}
