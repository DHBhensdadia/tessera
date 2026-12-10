import DesignSystem
import SwiftUI

/// A fact about the session: what it is called, and what it is.
///
/// Read by VoiceOver as one thing, because it is one — *Attends, CSE Year 1* — where a label
/// and a value swept past separately are two fragments.
struct PanelFact<Value: View>: View {
    let label: String
    let appearance: Appearance
    let value: Value

    init(_ label: String, appearance: Appearance, @ViewBuilder value: () -> Value) {
        self.label = label
        self.appearance = appearance
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.snug.points) {
            PanelLabel(label, appearance: appearance)
            value
                .font(Typography.body.font)
                .foregroundStyle(appearance.swiftUI(TextRole.primary))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A field of the session that can be changed, and how it differs from its pattern.
///
/// The label is hidden from VoiceOver because the control beside it carries the same words;
/// left visible, every field would be announced twice.
struct PanelField<Control: View>: View {
    let label: String
    /// What the pattern says, when the session says something else.
    let pattern: String?
    let appearance: Appearance
    let control: Control

    init(
        _ label: String, pattern: String? = nil, appearance: Appearance,
        @ViewBuilder control: () -> Control
    ) {
        self.label = label
        self.pattern = pattern
        self.appearance = appearance
        self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hairline.points) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.snug.points) {
                PanelLabel(label, appearance: appearance).accessibilityHidden(true)
                control.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let pattern {
                Text("Pattern: \(pattern)")
                    .font(Typography.caption.font)
                    .foregroundStyle(appearance.swiftUI(TextRole.info))
                    .padding(.leading, PanelLabel.width + Spacing.snug.points)
            }
        }
    }
}

struct PanelLabel: View {
    static let width: CGFloat = 78

    let text: String
    let appearance: Appearance

    init(_ text: String, appearance: Appearance) {
        self.text = text
        self.appearance = appearance
    }

    var body: some View {
        Text(text)
            .font(Typography.caption.font)
            .foregroundStyle(appearance.swiftUI(TextRole.secondary))
            .frame(width: Self.width, alignment: .leading)
    }
}

/// A quieter sentence under something.
struct PanelNote: View {
    let text: String
    var role: TextRole = .tertiary
    let appearance: Appearance

    init(_ text: String, role: TextRole = .tertiary, appearance: Appearance) {
        self.text = text
        self.role = role
        self.appearance = appearance
    }

    var body: some View {
        Text(text)
            .font(Typography.caption.font)
            .foregroundStyle(appearance.swiftUI(role))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A word that goes somewhere or does something small.
struct PanelLink: View {
    let title: String
    let appearance: Appearance
    let action: () -> Void

    init(_ title: String, appearance: Appearance, action: @escaping () -> Void) {
        self.title = title
        self.appearance = appearance
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typography.caption.font)
                .foregroundStyle(appearance.swiftUI(TextRole.info))
                .multilineTextAlignment(.leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The outside of every control in the panel: a value in a well, and a mark saying what
/// pressing it does.
///
/// Plain buttons rather than system pickers, for the header's two reasons (`GridHeader`):
/// they belong to this design system, and `--render` draws them. A third is particular to
/// these lists — the ceiling has a thousand instructors, and a menu of a thousand names is a
/// scroll-wheel exercise where a search box is three letters.
private struct ControlFace: View {
    let text: String
    let isPlaceholder: Bool
    let appearance: Appearance

    var body: some View {
        HStack(spacing: Spacing.snug.points) {
            Text(text)
                .font(Typography.body.font)
                .foregroundStyle(appearance.swiftUI(isPlaceholder ? TextRole.tertiary : TextRole.primary))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(Typography.caption.font)
                .foregroundStyle(appearance.swiftUI(TextRole.secondary))
        }
        .padding(.horizontal, Spacing.snug.points)
        .padding(.vertical, Spacing.tight.points)
        .background(appearance.swiftUI(SurfaceRole.well), in: shape)
        .overlay(shape.strokeBorder(appearance.swiftUI(LineRole.border), lineWidth: 1))
        .contentShape(.rect)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous)
    }
}

/// One of a list, with a search box once the list is long enough to want one.
struct ChoiceMenu: View {
    let label: String
    let options: [Chooser.Option]
    let selected: Int?
    /// What to say when nothing is chosen, or when what is chosen is not in the list yet.
    var fallback = "None"
    let appearance: Appearance
    let choose: (Int) -> Void

    @State private var isOpen = false

    private var value: String { options.first { $0.id == selected }?.name ?? fallback }

    var body: some View {
        Button { isOpen.toggle() } label: {
            ControlFace(text: value, isPlaceholder: selected == nil, appearance: appearance)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            OptionList(options: options, chosen: selected.map { [$0] } ?? [], appearance: appearance) {
                isOpen = false
                if $0 != selected { choose($0) }
            }
        }
    }
}

/// Any number of a list. Commits when the list closes, not on each tick: an edit is a dry run
/// and a write, and swapping one instructor for another passes through neither and both.
struct ChoicesMenu: View {
    let label: String
    let options: [Chooser.Option]
    let selected: Set<Int>
    /// The names of what is selected, as the engine gave them — so the control reads correctly
    /// before the list of everything else has arrived.
    let names: [String]
    var empty = "None"
    let appearance: Appearance
    let choose: (Set<Int>) -> Void

    @State private var isOpen = false
    @State private var draft: Set<Int> = []

    private var value: String { names.isEmpty ? empty : names.joined(separator: ", ") }

    var body: some View {
        Button { isOpen.toggle() } label: {
            ControlFace(text: value, isPlaceholder: names.isEmpty, appearance: appearance)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            OptionList(options: options, chosen: draft, appearance: appearance) { id in
                draft.formSymmetricDifference([id])
            }
        }
        .onChange(of: isOpen) { _, open in
            if open { draft = selected } else if draft != selected { choose(draft) }
        }
    }
}

/// The list itself, searchable past the length a person can take in at a glance.
struct OptionList: View {
    let options: [Chooser.Option]
    let chosen: Set<Int>
    let appearance: Appearance
    let pick: (Int) -> Void

    @State private var search = ""

    private static let searchable = 8
    private static let rowHeight: CGFloat = 26

    private var shown: [Chooser.Option] {
        search.isEmpty ? options : options.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.snug.points) {
            if options.count > Self.searchable {
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if let first = shown.first { pick(first.id) } }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { option in
                        OptionRow(option: option, isChosen: chosen.contains(option.id), appearance: appearance) {
                            pick(option.id)
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(options.count) * Self.rowHeight, 280))
            if options.isEmpty {
                PanelNote("Nothing to choose from.", appearance: appearance)
            }
        }
        .padding(Spacing.regular.points)
        .frame(width: 260)
        // A list is open because its control could be pressed, so everything in it can be.
        // Left to inherit, one opened after an edit sometimes kept the *disabled* that its
        // control had while the edit was out, and showed choices none of which did anything.
        .environment(\.isEnabled, true)
    }
}

/// One line of a list of choices, ticked or not.
struct OptionRow: View {
    let option: Chooser.Option
    let isChosen: Bool
    let appearance: Appearance
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            HStack(spacing: Spacing.snug.points) {
                Image(systemName: "checkmark")
                    .font(Typography.caption.font)
                    .opacity(isChosen ? 1 : 0)
                Text(option.name)
                    .font(Typography.body.font.weight(isChosen ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.tight.points)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// A small whole number, changed a step at a time.
struct StepField: View {
    let label: String
    let value: Int
    let range: ClosedRange<Int>
    /// The value as a person reads it — *1 h 30 min*, *5 · medium*.
    let shown: String
    let appearance: Appearance
    let change: (Int) -> Void

    var body: some View {
        HStack(spacing: Spacing.snug.points) {
            button("minus", to: value - 1)
            Text(shown)
                .font(Typography.body.font.monospacedDigit())
                .foregroundStyle(appearance.swiftUI(TextRole.primary))
            button("plus", to: value + 1)
        }
        // Heard as the system's own stepper. An adjustable action on a plain element works and
        // is announced as *unknown*, which is what the accessibility tree calls it on the Mac.
        .accessibilityRepresentation {
            SwiftUI.Stepper(value: Binding(get: { value }, set: { step(to: $0) }), in: range) { Text(label) }
                .accessibilityLabel(label)
                .accessibilityValue(shown)
        }
    }

    private func step(to next: Int) {
        if range.contains(next) { change(next) }
    }

    private func button(_ symbol: String, to next: Int) -> some View {
        Button { step(to: next) } label: {
            Image(systemName: symbol)
                .font(Typography.caption.font)
                .frame(width: 22, height: 22)
                .background(appearance.swiftUI(SurfaceRole.well), in: shape)
                .overlay(shape.strokeBorder(appearance.swiftUI(LineRole.border), lineWidth: 1))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(appearance.swiftUI(range.contains(next) ? TextRole.primary : TextRole.tertiary))
        .disabled(!range.contains(next))
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous)
    }
}

/// A whole number that is typed, because it might be thirty.
///
/// Commits on return or on leaving the field (3.4 D3). Anything that is not a whole number is
/// put back rather than sent: there is no half-finished state for the engine to judge.
struct NumberBox: View {
    let label: String
    let value: Int
    let appearance: Appearance
    let change: (Int) -> Void

    @Environment(\.isRenderingOffscreen) private var offscreen
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if offscreen {
                Text("\(value)")
            } else {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onChange(of: isFocused) { _, focused in if !focused { commit() } }
                    .onChange(of: value, initial: true) { text = String(value) }
                    .accessibilityLabel(label)
            }
        }
        .font(Typography.data.font)
        .foregroundStyle(appearance.swiftUI(TextRole.primary))
        .padding(.horizontal, Spacing.snug.points)
        .padding(.vertical, Spacing.tight.points)
        .frame(width: 52, alignment: .leading)
        .background(appearance.swiftUI(SurfaceRole.well),
                    in: RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous))
    }

    private func commit() {
        guard case .success(let typed) = NumberEntry.count(text), typed > 0 else {
            text = String(value)
            return
        }
        if typed != value { change(typed) }
    }
}
