import DesignSystem
import EngineClient
import SwiftUI

/// The rules that reach this session, closest first, and writing another (D8).
///
/// Three kinds of *applies*, and they are drawn differently because a person can do different
/// things about them. A rule **naming** this session is theirs to change here. One **narrowed**
/// to its instructor or its room is a rule about that instructor or room — changing it from a
/// block's panel would quietly change every other block they touch — so it is read here and
/// changed on the rules screen. A **term-wide** one is about everybody, and starts folded.
struct SessionRules: View {
    let inspector: SessionInspector
    let inspection: SessionInspector.Inspection
    let store: TimetableStore
    let openRules: () -> Void
    let appearance: Appearance

    @State private var isWriting = false
    @State private var showsTermWide = false

    private typealias Applied = Components.Schemas.AppliedConstraint

    private var applied: [Applied] { inspection.constraints ?? [] }
    private var named: [Applied] { applied.filter { $0.because == .named } }
    private var narrowed: [Applied] { applied.filter { $0.because != .named && $0.because != .term } }
    private var termWide: [Applied] { applied.filter { $0.because == .term } }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.regular.points) {
            if named.isEmpty {
                PanelNote("No rule names this session.", appearance: appearance)
            }
            ForEach(named, id: \.constraint.id) { rule in
                NamedRule(rule: rule.constraint, inspector: inspector, appearance: appearance)
            }

            Aftermath(.rules, of: inspector, nameOf: store.name(ofSession:), appearance: appearance)

            if isWriting {
                RuleWriter(inspector: inspector, inspection: inspection, store: store, appearance: appearance) {
                    isWriting = false
                }
            } else {
                ActionButton(enabled: !inspector.isWorking, appearance: appearance) { isWriting = true } label: {
                    Text("New rule…")
                }
            }

            if !narrowed.isEmpty {
                SectionLabel("Through what it involves", appearance: appearance)
                ForEach(narrowed, id: \.constraint.id) { rule in
                    ReadOnlyRule(rule: rule, appearance: appearance)
                }
            }

            if !termWide.isEmpty {
                Button { showsTermWide.toggle() } label: {
                    Label(termWide.count == 1 ? "1 term-wide rule" : "\(termWide.count) term-wide rules",
                          systemImage: showsTermWide ? "chevron.down" : "chevron.right")
                        .font(Typography.caption.font)
                        .foregroundStyle(appearance.swiftUI(TextRole.secondary))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsTermWide ? "expanded" : "collapsed")
                if showsTermWide {
                    ForEach(termWide, id: \.constraint.id) { rule in
                        ReadOnlyRule(rule: rule, appearance: appearance)
                    }
                }
            }
            if !narrowed.isEmpty || !termWide.isEmpty {
                PanelLink("Change these on the rules screen", appearance: appearance, action: openRules)
            }
        }
    }
}

/// A rule that names this session, and everything a person may do to it.
private struct NamedRule: View {
    let rule: Components.Schemas.ConstraintRead
    let inspector: SessionInspector
    let appearance: Appearance

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight.points) {
            Text(rule.summary)
                .font(Typography.body.font)
                .foregroundStyle(appearance.swiftUI(rule.enabled ? TextRole.primary : TextRole.tertiary))
                .fixedSize(horizontal: false, vertical: true)
            if let inert = rule.inert {
                PanelNote(inert, role: .warning, appearance: appearance)
            }
            if !rule.enabled {
                PanelNote("Switched off.", role: .warning, appearance: appearance)
            }
            Strength(isHard: rule.is_hard, weight: rule.weight, appearance: appearance) { isHard in
                var change = Components.Schemas.ConstraintUpdate()
                change.is_hard = isHard
                send(change)
            } weigh: { weight in
                var change = Components.Schemas.ConstraintUpdate()
                change.weight = weight
                send(change)
            }
            HStack(spacing: Spacing.loose.points) {
                if !rule.enabled {
                    PanelLink("Switch on", appearance: appearance) {
                        var change = Components.Schemas.ConstraintUpdate()
                        change.enabled = true
                        send(change)
                    }
                }
                PanelLink("Withdraw", appearance: appearance) { Task { await inspector.withdraw(rule.id) } }
                    .accessibilityLabel("Withdraw: \(rule.summary)")
            }
        }
        .disabled(inspector.isWorking)
        .accessibilityElement(children: .contain)
    }

    private func send(_ change: Components.Schemas.ConstraintUpdate) {
        Task { await inspector.change(rule.id, to: change) }
    }
}

/// Must hold, or matters this much. The weight goes away rather than greys out when a rule must
/// hold, as it does on the rules screen: a hard rule has no weight to set.
private struct Strength: View {
    let isHard: Bool
    let weight: Int
    let appearance: Appearance
    let harden: (Bool) -> Void
    let weigh: (Int) -> Void

    private struct Way: Identifiable, Hashable {
        let id: Bool
        let title: String
    }

    private static let ways = [Way(id: true, title: "Must hold"), Way(id: false, title: "Preferred")]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight.points) {
            SegmentedChoice(
                options: Self.ways, selected: Self.ways[isHard ? 0 : 1], label: \.title, appearance: appearance
            ) { if $0.id != isHard { harden($0.id) } }
            if !isHard {
                StepField(
                    label: "How strongly", value: weight, range: WeightScale.range,
                    shown: "\(weight) · \(WeightScale.word(for: weight))", appearance: appearance, change: weigh
                )
            }
        }
    }
}

/// A rule that is about something wider than this session.
private struct ReadOnlyRule: View {
    let rule: Components.Schemas.AppliedConstraint
    let appearance: Appearance

    private var through: String? {
        let names = (rule.through ?? []).compactMap(\.name).filter { !$0.isEmpty }
        return names.isEmpty ? nil : RuleSentence.list(names)
    }

    private var strength: String {
        guard rule.constraint.enabled else { return "switched off" }
        return rule.constraint.is_hard ? "must hold" : "preferred · \(WeightScale.word(for: rule.constraint.weight))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hairline.points) {
            Text(rule.constraint.summary)
                .font(Typography.caption.font)
                .foregroundStyle(appearance.swiftUI(TextRole.primary))
                .fixedSize(horizontal: false, vertical: true)
            PanelNote([through.map { "Through \($0)" }, strength].compactMap { $0 }.joined(separator: " · "),
                      appearance: appearance)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Writing a rule between this session and others.
///
/// This session is already named; what is left is which others, and which kind. The list opens
/// on the week being read, because a person writing *not at the same time as that one* is
/// usually looking at that one. Pointing at it in the grid is 5.4's.
private struct RuleWriter: View {
    let inspector: SessionInspector
    let inspection: SessionInspector.Inspection
    let store: TimetableStore
    let appearance: Appearance
    let done: () -> Void

    @State private var draft = SessionInspector.RuleDraft(kind: .not_overlap)
    @State private var siblings: [Chooser.Option] = []

    private var kinds: [Components.Schemas.ConstraintKindRead] { inspector.kinds }
    private var kind: Components.Schemas.ConstraintKindRead? { kinds.first { $0.kind == draft.kind } }

    /// This week's blocks, in reading order, then the course's other sessions. No session twice.
    private var others: [Chooser.Option] {
        let mine = inspection.session.id
        let week = store.blocks.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
            .filter { $0.id != mine }
            .map { Chooser.Option(id: $0.id, name: store.name(ofSession: $0.id) ?? $0.title) }
        let drawn = Set(week.map(\.id))
        return week + siblings.filter { !drawn.contains($0.id) }
    }

    private var sentence: String {
        guard let kind else { return "" }
        let chosen = others.filter { draft.others.contains($0.id) }.map(\.name)
        return RuleSentence.render(
            template: kind.summary_template, params: draft.params,
            targets: ["this session"] + chosen, unnarrowed: kind.unnarrowed
        )
    }

    private var isComplete: Bool {
        guard let kind, !draft.others.isEmpty else { return false }
        return RuleSentence.unfilled(template: kind.summary_template, params: draft.params).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.snug.points) {
            PanelField("Rule", appearance: appearance) {
                ChoiceMenu(
                    label: "Rule",
                    options: kinds.enumerated().map { .init(id: $0.offset, name: $0.element.example) },
                    selected: kinds.firstIndex { $0.kind == draft.kind }, appearance: appearance
                ) { choose(kinds[$0]) }
            }
            PanelField("With", appearance: appearance) {
                ChoicesMenu(
                    label: "With", options: others, selected: draft.others,
                    names: others.filter { draft.others.contains($0.id) }.map(\.name),
                    empty: "Choose sessions", appearance: appearance
                ) { draft.others = $0 }
            }
            ForEach(kind?.params ?? [], id: \.name) { spec in
                PanelField(spec.label, appearance: appearance) {
                    StepField(
                        label: spec.label, value: draft.params[spec.name] ?? spec._default,
                        range: spec.minimum...spec.maximum,
                        shown: "\(draft.params[spec.name] ?? spec._default)", appearance: appearance
                    ) { draft.params[spec.name] = $0 }
                }
            }
            Strength(isHard: draft.isHard, weight: draft.weight, appearance: appearance) {
                draft.isHard = $0
            } weigh: { draft.weight = $0 }

            if !sentence.isEmpty {
                Text(sentence)
                    .font(Typography.body.font.italic())
                    .foregroundStyle(appearance.swiftUI(TextRole.primary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if draft.kind == .precedes {
                // The engine keeps a rule's sessions as a set, so it orders them by when they
                // were made. Saying so beats letting somebody find out from a timetable.
                PanelNote("Runs them in the order they were created, not the order chosen here.",
                          role: .warning, appearance: appearance)
            }
            HStack(spacing: Spacing.snug.points) {
                ActionButton(emphasis: .primary, enabled: isComplete && !inspector.isWorking, appearance: appearance) {
                    Task { if await inspector.write(draft) { done() } }
                } label: { Text("Create") }
                ActionButton(appearance: appearance, action: done) { Text("Cancel") }
            }
        }
        .padding(Spacing.regular.points)
        .background(appearance.swiftUI(SurfaceRole.well),
                    in: RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous))
        .task {
            await inspector.loadKinds()
            if let kind { choose(kind) }
            siblings = await inspector.siblings().map {
                .init(id: $0.id, name: store.name(ofSession: $0.id)
                    ?? "\($0.course?.name ?? "Session") — \($0.kind.rawValue) \($0.occurrence)")
            }
        }
    }

    private func choose(_ kind: Components.Schemas.ConstraintKindRead) {
        draft.kind = kind.kind
        draft.params = Dictionary(uniqueKeysWithValues: (kind.params ?? []).map { ($0.name, $0._default) })
    }
}
