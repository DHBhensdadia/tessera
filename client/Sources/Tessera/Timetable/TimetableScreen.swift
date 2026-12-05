import DesignSystem
import EngineClient
import SwiftUI

/// One timetable: the header that says how good it is, and one subject's week under it.
///
/// The pane, not a list-and-inspector. The other data screens use `EntityWorkspace`; this one
/// does not, because the grid is the widest thing in the application and the candidates it
/// would list live in the sidebar, where P7 Act 3 puts them with their scores (D9).
///
/// **Selection is drawn here; what it opens is 5.2's.** A block can be selected by pointer or
/// by keyboard — arrow keys walk the week in reading order, Escape clears — and VoiceOver
/// reads the selected block's course, room, instructors and time. Building that now, before
/// a drag gesture shares the grid with it, is the cheap order (D12).
struct TimetableScreen: View {
    @Binding var zoom: WeekGrid.Zoom
    let appearance: Appearance

    @State private var store: TimetableStore
    @State private var selection: WeekBlock.ID?
    @State private var showsBreakdown: Bool

    @Environment(\.isRenderingOffscreen) private var offscreen

    init(
        connection: EngineConnection,
        timetable: TimetableStore.Candidate,
        zoom: Binding<WeekGrid.Zoom>,
        appearance: Appearance
    ) {
        _zoom = zoom
        self.appearance = appearance
        _store = State(initialValue: TimetableStore(connection: connection, timetable: timetable))
        _showsBreakdown = State(initialValue: false)
    }

    /// A screen around a store that has already loaded — for `--render`, where `.task` never
    /// fires. The breakdown is open, because a picture cannot click it open.
    init(loaded store: TimetableStore, selection: WeekBlock.ID? = nil, appearance: Appearance) {
        _zoom = .constant(.standard)
        self.appearance = appearance
        _store = State(initialValue: store)
        _selection = State(initialValue: selection)
        _showsBreakdown = State(initialValue: true)
    }

    var body: some View {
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
            if store.week == nil { await store.load() }
            if let verbs = Frames.requested {
                await Frames.run(verbs, store: store, selection: $selection, zoom: $zoom)
            }
        }
        // A selection belongs to the week it was made in. Carried to another subject's week
        // it would select a session that is not on screen, or a different one with the same id.
        .onChange(of: store.subject) { selection = nil }
        .onChange(of: store.pivot) { selection = nil }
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
