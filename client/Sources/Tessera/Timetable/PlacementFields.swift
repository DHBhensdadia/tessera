import DesignSystem
import EngineClient
import SwiftUI

/// Where a block is, and moving it without a drag.
///
/// Required rather than convenient: a timetable that can only be edited by dragging cannot be
/// edited from a keyboard or by VoiceOver (WCAG 2.5.7, plan 5.2 §2.3). It is also the one
/// write path 5.4's drop will use, so what is refused here is refused there in the same words.
///
/// **Day, start and room are one move**, made by one button. Committed field by field, going
/// from Monday 9 to Tuesday 14 would stop at Tuesday 9 on the way, and be refused whenever
/// something was already there — a place nobody asked to go.
struct PlacementFields: View {
    let inspector: SessionInspector
    let placement: Components.Schemas.SessionInspection.placementPayload
    let week: Week
    /// Why this timetable's placements cannot be changed, or nil if they can.
    let lockedBecause: String?
    let nameOf: (Int) -> String?
    let appearance: Appearance

    @State private var start: Int
    @State private var room: Int?

    /// Build with an identity made of the placement, so a move that lands starts these again
    /// from where the block now is — and one that is refused keeps what was tried.
    init(
        inspector: SessionInspector,
        placement: Components.Schemas.SessionInspection.placementPayload,
        week: Week,
        lockedBecause: String?,
        nameOf: @escaping (Int) -> String?,
        appearance: Appearance
    ) {
        self.inspector = inspector
        self.placement = placement
        self.week = week
        self.lockedBecause = lockedBecause
        self.nameOf = nameOf
        self.appearance = appearance
        _start = State(initialValue: placement.start_slot)
        _room = State(initialValue: placement.room?.id)
    }

    private var isMoved: Bool { start != placement.start_slot || room != placement.room?.id }

    private var days: [Chooser.Option] {
        (0..<week.days).map { .init(id: $0, name: week.spokenName(ofDay: $0)) }
    }

    /// Every slot of the day, breaks included and named. Whether a session may start in one is
    /// the engine's to say, like every other refusal here.
    private var times: [Chooser.Option] {
        (0..<week.slotsPerDay).map {
            .init(id: $0, name: week.label(forSlotOfDay: $0) + (week.isBreak($0) ? " (break)" : ""))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.snug.points) {
            Group {
                PanelField("Day", appearance: appearance) {
                    ChoiceMenu(label: "Day", options: days, selected: week.day(of: start), appearance: appearance) {
                        attempt(week.slot(day: $0, of: week.slotOfDay(start)), room)
                    }
                }
                PanelField("Starts", appearance: appearance) {
                    ChoiceMenu(label: "Starts", options: times, selected: week.slotOfDay(start), appearance: appearance) {
                        attempt(week.slot(day: week.day(of: start), of: $0), room)
                    }
                }
                PanelFact("Ends", appearance: appearance) { Text(ends) }
                PanelField("Room", appearance: appearance) {
                    ChoiceMenu(
                        label: "Room", options: inspector.rooms, selected: room,
                        fallback: placement.room?.name ?? "No room", appearance: appearance
                    ) { attempt(start, $0) }
                }
            }
            .disabled(lockedBecause != nil || inspector.isWorking)

            if isMoved {
                HStack(spacing: Spacing.snug.points) {
                    ActionButton(emphasis: .primary, enabled: !inspector.isWorking, appearance: appearance) {
                        Task { await inspector.move(start: start, room: room) }
                    } label: { Text("Move here") }
                    ActionButton(appearance: appearance) {
                        start = placement.start_slot
                        room = placement.room?.id
                        inspector.dismiss(.position)
                    } label: { Text("Put back") }
                }
            }
            Aftermath(.position, of: inspector, nameOf: nameOf, appearance: appearance)

            PanelField("Pinned", appearance: appearance) {
                Button { Task { await inspector.pin(!placement.is_pinned) } } label: {
                    Label(placement.is_pinned ? "Pinned — unpin" : "Not pinned — pin here",
                          systemImage: placement.is_pinned ? "pin.fill" : "pin")
                        .font(Typography.body.font)
                        .foregroundStyle(appearance.swiftUI(lockedBecause == nil ? TextRole.info : TextRole.tertiary))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(lockedBecause != nil || inspector.isWorking)
                .accessibilityLabel("Pinned")
                .accessibilityValue(placement.is_pinned ? "yes" : "no")
                .accessibilityHint("A pinned block is left where it is when the timetable is generated again")
            }
            Aftermath(.pin, of: inspector, nameOf: nameOf, appearance: appearance)
            if let lockedBecause { PanelNote(lockedBecause, appearance: appearance) }
        }
    }

    /// When it finishes, from wherever it is being tried: the end of the last slot it occupies.
    private var ends: String {
        let slots = max(1, (placement.end_slot ?? 0) - placement.start_slot)
        return week.label(forSlotOfDay: week.slotOfDay(start) + slots)
    }

    private func attempt(_ start: Int, _ room: Int?) {
        self.start = start
        self.room = room
        // The refusal was of the last position tried, and this is another.
        inspector.dismiss(.position)
    }
}

/// What came of an edit, under the thing that was edited: why it was refused, or what it would
/// break and whether to make it anyway.
struct Aftermath: View {
    let field: SessionInspector.Field
    let inspector: SessionInspector
    let nameOf: (Int) -> String?
    let appearance: Appearance

    init(
        _ field: SessionInspector.Field, of inspector: SessionInspector,
        nameOf: @escaping (Int) -> String?, appearance: Appearance
    ) {
        self.field = field
        self.inspector = inspector
        self.nameOf = nameOf
        self.appearance = appearance
    }

    var body: some View {
        if let refusal = inspector.refusals[field] {
            VStack(alignment: .leading, spacing: Spacing.tight.points) {
                ForEach(Array(refusal.lines.enumerated()), id: \.offset) { _, line in
                    Grievance(message: line.message, other: line.other.flatMap(nameOf), appearance: appearance)
                }
            }
        }
        if let pending = inspector.pending, pending.field == field {
            confirmation(pending)
        }
    }

    private func confirmation(_ pending: SessionInspector.Pending) -> some View {
        VStack(alignment: .leading, spacing: Spacing.snug.points) {
            PanelNote(
                pending.count == 1 ? "This would break a hard rule:" : "This would break \(pending.count) hard rules:",
                role: .primary, appearance: appearance
            )
            ForEach(pending.consequences, id: \.timetable.id) { consequence in
                VStack(alignment: .leading, spacing: Spacing.tight.points) {
                    SectionLabel(consequence.timetable.name ?? "Timetable \(consequence.timetable.id)", appearance: appearance)
                    ForEach(Array((consequence.added ?? []).enumerated()), id: \.offset) { _, added in
                        Grievance(
                            message: added.message,
                            other: added.conflicting_session_id.flatMap(nameOf),
                            appearance: appearance
                        )
                    }
                }
            }
            HStack(spacing: Spacing.snug.points) {
                ActionButton(emphasis: .destructive, enabled: !inspector.isWorking, appearance: appearance) {
                    Task { await inspector.confirm() }
                } label: { Text("Change anyway") }
                ActionButton(appearance: appearance, action: inspector.cancel) { Text("Cancel") }
            }
        }
        .padding(Spacing.regular.points)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.swiftUI(SurfaceRole.well),
                    in: RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous)
            .strokeBorder(appearance.swiftUI(LineRole.critical), lineWidth: 1))
        .onAppear {
            // It opens under a control the focus has just left, so somebody who cannot see
            // the panel would otherwise be waiting on an edit that is waiting on them.
            AccessibilityNotification.Announcement(
                "This change would break \(pending.count) hard rule\(pending.count == 1 ? "" : "s"). Change anyway, or cancel."
            ).post()
        }
    }
}

/// One thing that is wrong: the engine's sentence, and who is on the other side of it.
struct Grievance: View {
    let message: String
    let other: String?
    let appearance: Appearance

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.snug.points) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Typography.caption.font)
                .foregroundStyle(appearance.swiftUI(TextRole.critical))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.hairline.points) {
                Text(message)
                    .font(Typography.caption.font)
                    .foregroundStyle(appearance.swiftUI(TextRole.critical))
                    .fixedSize(horizontal: false, vertical: true)
                if let other {
                    Text("With \(other)")
                        .font(Typography.caption.font)
                        .foregroundStyle(appearance.swiftUI(TextRole.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
