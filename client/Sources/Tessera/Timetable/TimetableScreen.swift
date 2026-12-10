import DesignSystem
import EngineClient
import SwiftUI

/// One timetable: the header that says how good it is, and one subject's week under it.
///
/// The pane, not a list-and-inspector. The other data screens use `EntityWorkspace`; this one
/// does not, because the grid is the widest thing in the application and the candidates it
/// would list live in the sidebar, where P7 Act 3 puts them with their scores (D9).
///
/// **Selecting a block does not open the inspector.** A block can be selected by pointer or by
/// keyboard — arrow keys walk the week in reading order, Escape clears — and somebody doing
/// that is reading the week, which should not narrow underneath them. Return, ⌥⌘I, a
/// double-click or the toolbar opens it (5.2 D7); after that it follows the selection.
///
/// **This body never reads the selection or the inspector.** Both change far more often than
/// anything drawn here, and reading either would re-evaluate the header and lay the week out
/// again to draw the same picture. Only the panel reads them.
struct TimetableScreen: View {
    @Binding var zoom: WeekGrid.Zoom
    @Binding var isInspecting: Bool
    let appearance: Appearance
    private let go: (InspectorPanel.Going) -> Void
    /// Told what the timetable costs now, for the sidebar to show beside its name.
    private let scored: (Int) -> Void

    @State private var store: TimetableStore
    @State private var inspector: SessionInspector
    @State private var selection: WeekBlock.ID?
    @State private var showsBreakdown: Bool

    @Environment(\.isRenderingOffscreen) private var offscreen

    init(
        connection: EngineConnection,
        timetable: TimetableStore.Candidate,
        zoom: Binding<WeekGrid.Zoom>,
        isInspecting: Binding<Bool>,
        appearance: Appearance,
        go: @escaping (InspectorPanel.Going) -> Void,
        scored: @escaping (Int) -> Void
    ) {
        _zoom = zoom
        _isInspecting = isInspecting
        self.appearance = appearance
        self.go = go
        self.scored = scored
        _store = State(initialValue: TimetableStore(connection: connection, timetable: timetable))
        _inspector = State(initialValue: SessionInspector(
            connection: connection, timetable: timetable.id, term: timetable.term_id
        ))
        _showsBreakdown = State(initialValue: false)
    }

    /// A screen around a store that has already loaded — for `--render`, where `.task` never
    /// fires. The breakdown is open, because a picture cannot click it open; the inspector is
    /// open if one has been loaded.
    init(
        loaded store: TimetableStore,
        inspecting inspector: SessionInspector? = nil,
        selection: WeekBlock.ID? = nil,
        appearance: Appearance
    ) {
        _zoom = .constant(.standard)
        _isInspecting = .constant(inspector != nil)
        self.appearance = appearance
        go = { _ in }
        scored = { _ in }
        _store = State(initialValue: store)
        _inspector = State(initialValue: inspector ?? SessionInspector(
            connection: store.connection, timetable: store.timetable.id, term: store.timetable.term_id
        ))
        _selection = State(initialValue: selection)
        _showsBreakdown = State(initialValue: true)
    }

    var body: some View {
        if offscreen {
            // `ImageRenderer` draws no window furniture, and an inspector is some.
            HStack(alignment: .top, spacing: 0) {
                reader
                if isInspecting {
                    panel
                        .frame(width: InspectorPanel.width.ideal)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(appearance.swiftUI(LineRole.border)).frame(width: 1)
                        }
                }
            }
        } else {
            reader
                .inspector(isPresented: $isInspecting) {
                    panel.inspectorColumnWidth(
                        min: InspectorPanel.width.least,
                        ideal: InspectorPanel.width.ideal,
                        max: InspectorPanel.width.most
                    )
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button { isInspecting.toggle() } label: {
                            Label("Inspector", systemImage: "sidebar.right")
                        }
                        .help("Hide or show the inspector (⌥⌘I)")
                        .keyboardShortcut("i", modifiers: [.option, .command])
                    }
                }
        }
    }

    private var panel: some View {
        InspectorPanel(
            inspector: inspector, store: store, selection: $selection,
            isOpen: isInspecting, go: go, appearance: appearance
        )
    }

    private var reader: some View {
        VStack(spacing: 0) {
            GridHeader(store: store, zoom: $zoom, showsBreakdown: $showsBreakdown, appearance: appearance)
            ForEach(warnings, id: \.self) { warning in
                NoticeBar(text: warning, appearance: appearance) {}
            }
            if let notice = store.notice {
                NoticeBar(text: notice, appearance: appearance) { store.notice = nil }
            }
            week
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task {
            inspector.onEdit = { await refresh() }
            if store.week == nil { await store.load() }
            if let verbs = Frames.requested {
                await Frames.run(
                    verbs, store: store, inspector: Frames.inspects ? inspector : nil,
                    selection: $selection, zoom: $zoom, isInspecting: $isInspecting
                )
            }
        }
        .onChange(of: store.report?.penalty, initial: true) { _, penalty in
            if let penalty { scored(penalty) }
        }
        // A selection belongs to the week it was made in. Carried to another subject's week
        // it would select a session that is not on screen, or a different one with the same id.
        .onChange(of: store.subject) { selection = nil }
        .onChange(of: store.pivot) { selection = nil }
    }

    /// Read the timetable again after an edit, and let go of a block the edit took off this
    /// week — an instructor swapped for another, on the first one's week. The panel never
    /// describes a session that is not on screen, so it says where it went instead.
    private func refresh() async {
        await store.refresh()
        guard let edited = selection, !store.blocks.contains(where: { $0.id == edited }) else { return }
        selection = nil
        store.notice = "\(store.name(ofSession: edited) ?? "That session") is no longer on this week."
    }

    @ViewBuilder
    private var week: some View {
        if let week = store.week, !store.columns.isEmpty {
            WeekGrid(
                week: week,
                blocks: store.blocks,
                selection: $selection,
                zoom: $zoom,
                dimmed: store.dimmed,
                presentation: offscreen ? .whole : .scrolling,
                appearance: appearance
            )
            .background(FramesHost())
            .onKeyPress(.return) { openOnSelection() }
            // Beside the grid's own tap rather than instead of it: the first click of the two
            // is the one that selects.
            .simultaneousGesture(TapGesture(count: 2).onEnded { _ = openOnSelection() })
        } else if store.isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.notice == nil {
            EmptyState(
                symbol: "calendar",
                title: "Nothing to read",
                explanation: "This timetable has no groups, instructors or rooms with teaching in them.",
                appearance: appearance
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func openOnSelection() -> KeyPress.Result {
        guard selection != nil else { return .ignored }
        isInspecting = true
        return .handled
    }

    /// Things that are true and would otherwise be invisible.
    private var warnings: [String] {
        var said: [String] = []
        let missing = store.violationsNotDrawn
        if !missing.isEmpty {
            said.append(
                "\(missing.count) session\(missing.count == 1 ? "" : "s") the validator reports as broken "
                    + "\(missing.count == 1 ? "is" : "are") on no \(store.pivot.noun)'s week. Read by room to see "
                    + "every placement."
            )
        }
        if let week = store.week {
            let outside = WeekLayout(week: week, blocks: store.blocks).outside
            if !outside.isEmpty {
                said.append(
                    "\(outside.count) session\(outside.count == 1 ? " starts" : "s start") outside the teaching week "
                        + "and cannot be drawn: \(store.blocks.filter { outside.contains($0.id) }.map(\.title).joined(separator: ", "))."
                )
            }
        }
        return said
    }
}
