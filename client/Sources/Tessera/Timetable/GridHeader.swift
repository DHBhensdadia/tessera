import DesignSystem
import SwiftUI

/// Everything above the week: which timetable, how good it is, whose week, and how to read it.
///
/// Console parity (#152) is the floor, and it is a list: penalty, placed, unplaced, hard
/// violations, the score by rule, the three pivots and the subject. All of it is here.
///
/// The controls are drawn from plain buttons rather than system pickers and toggles. Partly
/// for the look — a segmented choice is a `Panel`-shaped object in this design system, not a
/// system bezel — and partly because `--render` draws this screen offscreen, where a system
/// control renders as a yellow *cannot draw* placeholder (notes/verifying-screens.md). A
/// header photographed as five placeholders is a header nobody has looked at.
///
/// **Each row stacks when it does not fit.** With the sidebar and the inspector both open at
/// the window's smallest, there are about 350 points here, and a row of chips that has run out
/// of room does not overflow — it wraps *Conflicts* three letters at a time.
struct GridHeader: View {
    let store: TimetableStore
    @Binding var zoom: WeekGrid.Zoom
    @Binding var showsBreakdown: Bool
    let appearance: Appearance

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.regular.points) {
            title
            figures
            if showsBreakdown, !store.breakdown.isEmpty { breakdown }
            reading
        }
        .padding(.horizontal, Spacing.page.points)
        .padding(.vertical, Spacing.section.points)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rule(appearance: appearance) }
    }

    // MARK: - Which timetable

    private var title: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.regular.points) {
                name
                Spacer(minLength: Spacing.regular.points)
                pivots
            }
            VStack(alignment: .leading, spacing: Spacing.snug.points) {
                name
                pivots
            }
        }
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.regular.points) {
            Text(store.timetable.name)
                .font(Typography.title.font)
                .foregroundStyle(appearance.swiftUI(TextRole.primary))
                .lineLimit(1)
            Badge(store.timetable.status.rawValue.capitalized,
                  tone: store.timetable.status == .published ? .positive : .neutral,
                  appearance: appearance)
                .fixedSize()
        }
    }

    private var pivots: some View {
        SegmentedChoice(
            options: TimetableStore.Pivot.allCases,
            selected: store.pivot,
            label: \.title,
            appearance: appearance
        ) { pivot in Task { await store.select(pivot) } }
        .fixedSize()
        .accessibilityLabel("Read by")
    }

    // MARK: - How good it is

    private var figures: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.loose.points) {
                cost
                counts
                Spacer(minLength: 0)
                breakdownSwitch
            }
            VStack(alignment: .leading, spacing: Spacing.tight.points) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.loose.points) { cost }
                HStack(alignment: .firstTextBaseline, spacing: Spacing.loose.points) { counts }
                breakdownSwitch
            }
        }
    }

    @ViewBuilder private var cost: some View {
        // The validator's reading of what it costs *now*, which is what the breakdown under
        // it adds up to. The solver's figure is what it cost when solved; the two part as
        // soon as anybody edits the timetable, and showing one over the other's breakdown
        // is a sum that does not add up. The console made that mistake; this says both.
        let now = store.report?.penalty ?? store.timetable.penalty
        Figure(value: now.map(Self.number) ?? "—", caption: "penalty", appearance: appearance)
        if let solved = store.timetable.penalty, let now, solved != now {
            Text("\(Self.number(solved)) when solved")
                .font(Typography.caption.font)
                .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                .help("The penalty the solver reported. The timetable has changed since, and the validator reads it differently now.")
        }
    }

    @ViewBuilder private var counts: some View {
        Figure(value: Self.number(store.timetable.assignment_count ?? 0), caption: "placed", appearance: appearance)
        if let unplaced = store.timetable.unplaced_count, unplaced > 0 {
            // A term twenty sessions short draws a complete-looking week; this is the one
            // place that says otherwise, so it is the critical colour and a word.
            Figure(value: Self.number(unplaced), caption: "unplaced", tone: .critical, appearance: appearance)
        }
        if let hard = store.hardViolations {
            Figure(value: Self.number(hard), caption: hard == 1 ? "hard violation" : "hard violations",
                   tone: hard > 0 ? .critical : .neutral, appearance: appearance)
                .help("Counted by the validator now, not claimed by the solver")
        }
    }

    @ViewBuilder private var breakdownSwitch: some View {
        if !store.breakdown.isEmpty {
            Button(showsBreakdown ? "Hide score breakdown" : "Score breakdown") { showsBreakdown.toggle() }
                .buttonStyle(.plain)
                .font(Typography.caption.font)
                .foregroundStyle(appearance.swiftUI(TextRole.secondary))
        }
    }

    /// The score by rule, costliest first — the validator's reading, like the console's table.
    private var breakdown: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 220), spacing: Spacing.loose.points, alignment: .leading)],
            alignment: .leading,
            spacing: Spacing.tight.points
        ) {
            ForEach(store.breakdown, id: \.rule) { line in
                HStack(spacing: Spacing.snug.points) {
                    Text(line.rule)
                        .font(Typography.caption.font)
                        .foregroundStyle(appearance.swiftUI(TextRole.secondary))
                    Spacer(minLength: Spacing.snug.points)
                    Text(Self.number(line.cost))
                        .font(Typography.caption.font.monospacedDigit())
                        .foregroundStyle(appearance.swiftUI(TextRole.primary))
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: - Whose week, and how to read it

    private var reading: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Spacing.regular.points) {
                SubjectPicker(store: store, appearance: appearance)
                weekNotes
                Spacer(minLength: Spacing.regular.points)
                filters
                zoomControls
            }
            VStack(alignment: .leading, spacing: Spacing.snug.points) {
                SubjectPicker(store: store, appearance: appearance)
                HStack(spacing: Spacing.regular.points) { weekNotes }
                HStack(alignment: .center, spacing: Spacing.regular.points) {
                    filters
                    zoomControls
                }
            }
            VStack(alignment: .leading, spacing: Spacing.snug.points) {
                SubjectPicker(store: store, appearance: appearance)
                HStack(spacing: Spacing.regular.points) { weekNotes }
                filters
                zoomControls
            }
        }
    }

    /// What is true of the week on screen: its clashes, and the colours it had to share.
    @ViewBuilder
    private var weekNotes: some View {
        if let current = store.current {
            if current.blocks == 0 {
                Text("Nothing is scheduled")
                    .font(Typography.caption.font)
                    .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
            }
            if current.clashes > 0 {
                Label(current.clashes == 1 ? "1 clash" : "\(current.clashes) clashes",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(Typography.caption.font)
                    .foregroundStyle(appearance.swiftUI(TextRole.critical))
            }
            if store.tintRepeats > 0 {
                // Eight colours cannot separate a week of thirteen courses. Said once, plainly,
                // so a repeated colour is a known limit rather than a puzzle.
                Text(store.tintRepeats == 1 ? "1 course shares a colour" : "\(store.tintRepeats) courses share a colour")
                    .font(Typography.caption.font)
                    .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                    .help("Eight course colours cannot separate a week with more than eight courses. Every block carries its code.")
            }
        }
    }

    private var filters: some View {
        HStack(spacing: Spacing.snug.points) {
            @Bindable var store = store
            Chip("Conflicts", symbol: "exclamationmark.triangle", isOn: $store.filters.conflictsOnly, appearance: appearance)
            Chip("Pinned", symbol: "pin", isOn: $store.filters.pinnedOnly, appearance: appearance)
            CoursePicker(store: store, appearance: appearance)
            if store.filters.isActive {
                // Dimmed, never hidden, and the count says how many — D11.
                Text("\(store.dimmed.count) dimmed")
                    .font(Typography.caption.font.monospacedDigit())
                    .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
            }
        }
    }

    /// ⌘−, ⌘= and ⌘0, the shortcuts every zooming application on the Mac uses.
    private var zoomControls: some View {
        HStack(spacing: Spacing.tight.points) {
            Button {
                zoom = zoom.zoomedOut
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(!zoom.canZoomOut)
            .help("Zoom out (⌘−)")
            Button {
                zoom = .standard
            } label: {
                Text("\(Int((zoom.rowHeight / WeekGrid.Zoom.standard.rowHeight * 100).rounded()))%")
                    .font(Typography.caption.font.monospacedDigit())
                    .frame(minWidth: 36)
            }
            .keyboardShortcut("0", modifiers: .command)
            .help("Actual size (⌘0)")
            Button {
                zoom = zoom.zoomedIn
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(!zoom.canZoomIn)
            .help("Zoom in (⌘=)")
        }
        .buttonStyle(.plain)
        .foregroundStyle(appearance.swiftUI(TextRole.secondary))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom")
    }

    static func number(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }
}

/// A value over a caption — the console's figure row.
private struct Figure: View {
    let value: String
    let caption: String
    var tone: Badge.Tone = .neutral
    let appearance: Appearance

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight.points) {
            Text(value)
                .font(Typography.heading.font.monospacedDigit())
                .foregroundStyle(appearance.swiftUI(tone == .critical ? TextRole.critical : TextRole.primary))
            Text(caption)
                .font(Typography.caption.font)
                .foregroundStyle(appearance.swiftUI(TextRole.secondary))
        }
        .accessibilityElement(children: .combine)
    }
}

/// One of a few, as a bounded object: the design system's segmented control.
struct SegmentedChoice<Option: Hashable & Identifiable>: View {
    let options: [Option]
    let selected: Option
    let label: KeyPath<Option, String>
    let appearance: Appearance
    let choose: (Option) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isSelected = option == selected
                Button { choose(option) } label: {
                    Text(option[keyPath: label])
                        .font(Typography.caption.font.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(appearance.swiftUI(isSelected ? TextRole.primary : TextRole.secondary))
                        .padding(.horizontal, Spacing.regular.points)
                        .padding(.vertical, Spacing.tight.points)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous)
                                    .fill(appearance.swiftUI(SurfaceRole.selection))
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(Spacing.hairline.points)
        .background(appearance.swiftUI(SurfaceRole.well), in: RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous)
            .strokeBorder(appearance.swiftUI(LineRole.border), lineWidth: 1))
    }
}

/// A filter that is on or off, saying which in its weight as well as its fill.
private struct Chip: View {
    let title: String
    let symbol: String
    @Binding var isOn: Bool
    let appearance: Appearance

    init(_ title: String, symbol: String, isOn: Binding<Bool>, appearance: Appearance) {
        self.title = title
        self.symbol = symbol
        self._isOn = isOn
        self.appearance = appearance
    }

    var body: some View {
        Button { isOn.toggle() } label: {
            Label(title, systemImage: isOn ? symbol + ".fill" : symbol)
                .lineLimit(1)
                .fixedSize()
                .font(Typography.caption.font.weight(isOn ? .semibold : .regular))
                .foregroundStyle(appearance.swiftUI(isOn ? TextRole.primary : TextRole.secondary))
                .padding(.horizontal, Spacing.regular.points)
                .padding(.vertical, Spacing.tight.points)
                .background(appearance.swiftUI(isOn ? SurfaceRole.selection : SurfaceRole.well), in: Capsule())
                .overlay(Capsule().strokeBorder(appearance.swiftUI(LineRole.border), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) only")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Whose week: a searchable list rather than a menu.
///
/// Necessary rather than nice. The ceiling has a thousand instructors, and a menu of a
/// thousand names is a scroll wheel exercise. It defaults to subjects with teaching in them —
/// the rooms nobody used and the instructors with nothing this term are one switch away,
/// not the first thing offered.
struct SubjectPicker: View {
    let store: TimetableStore
    let appearance: Appearance

    @State private var isOpen = false
    @State private var search = ""
    @State private var onlyTaught = true

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: Spacing.snug.points) {
                Text(store.current?.name ?? "Choose a \(store.pivot.noun)")
                    .font(Typography.heading.font)
                    .foregroundStyle(appearance.swiftUI(TextRole.primary))
                if let current = store.current {
                    Text(current.blocks == 1 ? "1 session" : "\(current.blocks) sessions")
                        .font(Typography.caption.font.monospacedDigit())
                        .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(Typography.caption.font)
                    .foregroundStyle(appearance.swiftUI(TextRole.secondary))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut("l", modifiers: .command)
        .help("Choose whose week to read (⌘L)")
        .accessibilityLabel("\(store.pivot.noun.capitalized): \(store.current?.name ?? "none")")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { list }
    }

    private var shown: [TimetableStore.Subject] {
        store.subjects.filter { subject in
            (!onlyTaught || subject.blocks > 0)
                && (search.isEmpty || subject.name.localizedCaseInsensitiveContains(search))
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: Spacing.snug.points) {
            TextField("Search \(store.pivot.title.lowercased())", text: $search)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if let first = shown.first { choose(first) }
                }
            Toggle("Only with teaching", isOn: $onlyTaught)
                .toggleStyle(.checkbox)
                .font(Typography.caption.font)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { subject in
                        Button { choose(subject) } label: {
                            HStack {
                                Text(subject.name)
                                    .font(Typography.body.font.weight(subject.id == store.subject ? .semibold : .regular))
                                Spacer()
                                if subject.clashes > 0 {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(appearance.swiftUI(TextRole.critical))
                                        .accessibilityLabel("has clashes")
                                }
                                Text("\(subject.blocks)")
                                    .font(Typography.data.font)
                                    .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                            }
                            .padding(.vertical, Spacing.tight.points)
                            .padding(.horizontal, Spacing.snug.points)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(subject.id == store.subject ? .isSelected : [])
                    }
                }
            }
            .frame(height: 320)
            Text("\(shown.count) of \(store.subjects.count) \(store.pivot.title.lowercased())")
                .font(Typography.caption.font)
                .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
        }
        .padding(Spacing.regular.points)
        .frame(width: 300)
    }

    private func choose(_ subject: TimetableStore.Subject) {
        store.select(subject: subject.id)
        isOpen = false
        search = ""
    }
}

/// The course filter: one course of the week, or all of them.
///
/// A popover rather than a `Menu` for the same reason as the subject picker beside it — and so
/// that `--render` draws the control rather than a placeholder.
private struct CoursePicker: View {
    let store: TimetableStore
    let appearance: Appearance

    @State private var isOpen = false

    var body: some View {
        let chosen = store.filters.course
        Button { isOpen.toggle() } label: {
            Label(chosen ?? "Course", systemImage: "line.3.horizontal.decrease")
                .lineLimit(1)
                // A course's own name may be cut short; the word saying what this is may not.
                .fixedSize(horizontal: chosen == nil, vertical: true)
                .font(Typography.caption.font.weight(chosen == nil ? .regular : .semibold))
                .foregroundStyle(appearance.swiftUI(chosen == nil ? TextRole.secondary : TextRole.primary))
                .padding(.horizontal, Spacing.regular.points)
                .padding(.vertical, Spacing.tight.points)
                .background(appearance.swiftUI(chosen == nil ? SurfaceRole.well : SurfaceRole.selection), in: Capsule())
                .overlay(Capsule().strokeBorder(appearance.swiftUI(LineRole.border), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(store.courses.isEmpty)
        .accessibilityLabel(chosen.map { "Course filter, \($0)" } ?? "Course filter, every course")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                row("Every course", isChosen: chosen == nil) { store.filters.course = nil }
                Rule(appearance: appearance)
                ForEach(store.courses, id: \.self) { code in
                    row(code, isChosen: chosen == code) { store.filters.course = code }
                }
            }
            .padding(.vertical, Spacing.snug.points)
            .frame(width: 220)
        }
    }

    private func row(_ title: String, isChosen: Bool, choose: @escaping () -> Void) -> some View {
        Button {
            choose()
            isOpen = false
        } label: {
            HStack {
                Text(title).font(Typography.body.font.weight(isChosen ? .semibold : .regular))
                Spacer()
                if isChosen { Image(systemName: "checkmark") }
            }
            .padding(.vertical, Spacing.tight.points)
            .padding(.horizontal, Spacing.regular.points)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
