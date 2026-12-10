import DesignSystem
import EngineClient
import SwiftUI

/// One block, read and edited: what it is, where it is, what it costs and what is wrong with it.
///
/// The order is the order of a person's questions on selecting a block. What is this. What is
/// wrong with it. Where is it, and can it go elsewhere. What is it. What is it costing. Which
/// rules are behind that.
///
/// **It never describes a block that is not selected.** Cleared, it says so; between one
/// selection and the next block's answer, it says it is reading. Showing the last block until
/// the new one arrives would look smoother and, at the ceiling, be wrong for half a second.
struct InspectorPanel: View {
    let inspector: SessionInspector
    let store: TimetableStore
    @Binding var selection: WeekBlock.ID?
    /// Whether anybody can see it. A closed panel asks the engine nothing.
    let isOpen: Bool
    let go: (Going) -> Void
    let appearance: Appearance

    /// Somewhere else in the project the panel can send a person.
    enum Going: Equatable {
        case pattern(offering: Int)
        case rules
    }

    /// The narrowest and widest it is drawn, and how wide it opens (D7).
    static let width: (least: CGFloat, ideal: CGFloat, most: CGFloat) = (280, 320, 420)

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(appearance.swiftUI(SurfaceRole.base))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Session inspector")
            .task(id: isOpen ? selection : nil) { await inspector.inspect(isOpen ? selection : nil) }
            .task(id: isOpen) { if isOpen { await inspector.loadChoices() } }
            .onExitCommand {
                // Escape gives up the nearest thing: an edit that is waiting, then the block.
                if inspector.pending != nil { inspector.cancel() } else { selection = nil }
            }
    }

    @ViewBuilder private var content: some View {
        if selection == nil {
            EmptyState(
                symbol: "square.dashed",
                title: "Nothing selected",
                explanation: "Choose a block in the week to read it and change it.",
                appearance: appearance
            )
        } else if let inspection = inspector.inspection, inspection.session.id == selection {
            ScrollsInAWindow {
                InspectedSession(
                    inspector: inspector, inspection: inspection, store: store, go: go, appearance: appearance
                )
            }
        } else if let notice = inspector.notice {
            PanelNote(notice, role: .critical, appearance: appearance).padding(Spacing.loose.points)
        } else {
            PanelNote("Reading this session…", appearance: appearance).padding(Spacing.loose.points)
        }
    }
}

/// The panel with something in it.
struct InspectedSession: View {
    let inspector: SessionInspector
    let inspection: SessionInspector.Inspection
    let store: TimetableStore
    let go: (InspectorPanel.Going) -> Void
    let appearance: Appearance

    @State private var showsEveryCost = false

    /// How many broken preferences are listed before the rest are folded away. Costliest
    /// first, so what is folded is what matters least.
    private static let costsShown = 5

    private var session: Components.Schemas.SessionRead { inspection.session }
    private var drafts: [Components.Schemas.PlacedIn] { (inspection.placed_in ?? []).filter { $0.status == .draft } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            identity
            if let notice = inspector.notice ?? inspector.choicesNotice {
                PanelNote(notice, role: .critical, appearance: appearance).padding(Spacing.loose.points)
            }
            if let wrong = inspection.hard_violations, !wrong.isEmpty {
                section(wrong.count == 1 ? "1 hard violation" : "\(wrong.count) hard violations") {
                    ForEach(Array(wrong.enumerated()), id: \.offset) { _, one in
                        Grievance(
                            message: one.message,
                            other: one.conflicting_session_id.flatMap(store.name(ofSession:)),
                            appearance: appearance
                        )
                    }
                }
            }
            section("Where it is") { placement }
            section("What it is") { shape }
            section("What it costs") { cost }
            section("Rules", showsRule: false) {
                SessionRules(
                    inspector: inspector, inspection: inspection, store: store,
                    openRules: { go(.rules) }, appearance: appearance
                )
                // The half-written rule belongs to the session it was begun for.
                .id(session.id)
            }
        }
    }

    // MARK: - Which session

    private var identity: some View {
        section(nil) {
            Text(session.course?.name ?? "Session \(session.id)")
                .font(Typography.title.font)
                .foregroundStyle(appearance.swiftUI(TextRole.primary))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            PanelFact("Attends", appearance: appearance) {
                Text("\(ShapeFields.names(session.attendees)) · \(session.headcount ?? 0) students")
            }
            // The number the rules call it by: *EC1001 lecture 0*. Counting from one here
            // would put two numbers for one session in one panel.
            PanelFact("Which", appearance: appearance) {
                Text("\(session.kind.rawValue.capitalized) \(session.occurrence) of its pattern")
            }
            HStack(alignment: .firstTextBaseline, spacing: Spacing.snug.points) {
                PanelLabel("Pattern", appearance: appearance).accessibilityHidden(true)
                PanelLink(patternLine, appearance: appearance) { go(.pattern(offering: session.offering_id)) }
                    .accessibilityLabel("Pattern: \(patternLine)")
                    .accessibilityHint("Opens the weekly pattern this session was made from")
            }
            PanelNote("Who attends and which course are the pattern's to change.", appearance: appearance)
        }
    }

    private var patternLine: String {
        guard session.template_id != nil, inspection.pattern != nil else { return "its pattern has been deleted" }
        let fields = (inspection.diverges_in ?? []).map {
            switch $0 {
            case "duration_slots": "length"
            case "required_features": "what the room needs"
            case "required_counts": "quantities"
            case "week_pattern": "weeks"
            default: $0
            }
        }
        return fields.isEmpty ? "as its weekly pattern" : "differs in \(RuleSentence.list(fields))"
    }

    // MARK: - Where

    @ViewBuilder private var placement: some View {
        if let placed = inspection.placement, let week = store.week {
            PlacementFields(
                inspector: inspector, placement: placed, week: week,
                lockedBecause: store.timetable.status == .draft
                    ? nil : "This timetable is \(store.timetable.status.rawValue), so nothing in it moves.",
                nameOf: store.name(ofSession:), appearance: appearance
            )
            .id("\(placed.id) \(placed.start_slot) \(placed.room?.id ?? 0)")
        } else {
            PanelNote("Not placed in this timetable.", role: .secondary, appearance: appearance)
        }
    }

    // MARK: - What

    @ViewBuilder private var shape: some View {
        if let refused = inspection.not_editable_because {
            PanelNote(refused, role: .warning, appearance: appearance)
        } else if drafts.count > 1 {
            // Before the edit rather than after: this is not a property of one timetable.
            PanelNote(
                "Placed in \(drafts.count) drafts. A change here changes all of them: "
                    + RuleSentence.list(drafts.map { $0.timetable.name ?? "\($0.timetable.id)" }) + ".",
                role: .warning, appearance: appearance
            )
        }
        if let week = store.week {
            ShapeFields(
                inspector: inspector, inspection: inspection, week: week,
                nameOf: store.name(ofSession:), appearance: appearance
            )
        }
    }

    // MARK: - What it costs

    @ViewBuilder private var cost: some View {
        if let marginal = inspection.marginal {
            Text(Self.sentence(forMarginal: marginal))
                .font(Typography.body.font)
                .foregroundStyle(appearance.swiftUI(TextRole.primary))
                .fixedSize(horizontal: false, vertical: true)
            PanelNote(
                "The whole timetable's penalty is \(GridHeader.number(inspection.penalty ?? 0)). These "
                    + "differences do not add up from block to block.",
                appearance: appearance
            )
        }
        let involved = (inspection.involved_in ?? []).sorted { ($0.cost ?? 0) > ($1.cost ?? 0) }
        if involved.isEmpty {
            PanelNote("It has no part in any broken preference.", appearance: appearance)
        } else {
            SectionLabel("Preferences it has a part in breaking", appearance: appearance)
            let shown = showsEveryCost ? involved : Array(involved.prefix(Self.costsShown))
            ForEach(Array(shown.enumerated()), id: \.offset) { _, one in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.snug.points) {
                    VStack(alignment: .leading, spacing: Spacing.hairline.points) {
                        Text(one.message)
                            .font(Typography.caption.font)
                            .foregroundStyle(appearance.swiftUI(TextRole.primary))
                            .fixedSize(horizontal: false, vertical: true)
                        if (one.involved ?? []).count > 1 {
                            PanelNote("shared by \((one.involved ?? []).count) sessions", appearance: appearance)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(GridHeader.number(one.cost ?? 0))
                        .font(Typography.data.font)
                        .foregroundStyle(appearance.swiftUI(TextRole.secondary))
                }
                .accessibilityElement(children: .combine)
            }
            if involved.count > Self.costsShown {
                PanelLink(
                    showsEveryCost ? "Show fewer" : "Show \(involved.count - Self.costsShown) more",
                    appearance: appearance
                ) { showsEveryCost.toggle() }
            }
        }
    }

    /// The marginal in words, so that neither its sign nor its meaning has to be known.
    ///
    /// What removing the block would change — never *what it costs* as a share of the total,
    /// which is a number that does not exist: the differences of two blocks in one gap
    /// overlap, and those of a whole timetable add up to nothing in particular (§1c).
    static func sentence(forMarginal marginal: Int) -> String {
        if marginal == 0 { return "Removing this block would not change the penalty." }
        let by = GridHeader.number(abs(marginal))
        return marginal > 0
            ? "Removing this block would lower the penalty by \(by)."
            : "Removing this block would raise the penalty by \(by)."
    }

    // MARK: - Layout

    private func section<Content: View>(
        _ title: String?, showsRule: Bool = true, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.snug.points) {
                if let title {
                    SectionLabel(title, appearance: appearance).accessibilityAddTraits(.isHeader)
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.loose.points)
            if showsRule { Rule(appearance: appearance) }
        }
    }
}
