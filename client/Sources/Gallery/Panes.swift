import DesignSystem
import SwiftUI

/// Colour, type and shape — with the measured contrast beside every role, so the numbers
/// the suite asserts are visible rather than only asserted.
struct FoundationsPane: View {
    let appearance: Appearance

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ContentSection("Colour", appearance: appearance) {
                VStack(spacing: 0) {
                    ForEach(roles, id: \.self) { role in
                        HStack {
                            Text("The quick brown fox")
                                .font(Typography.body.font)
                                .foregroundStyle(appearance.swiftUI(role))
                            Spacer()
                            Text(role.rawValue)
                                .font(Typography.caption.font)
                                .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                            Text(ratio(role))
                                .font(Typography.data.font)
                                .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                                .frame(width: 68, alignment: .trailing)
                        }
                        .padding(.vertical, Spacing.snug.points)
                    }
                }
            }
            .id(Entry.colour)

            ContentSection("Course colour", appearance: appearance) {
                CourseColourSpecimen(appearance: appearance)
            }
            .id(Entry.courseColour)

            ContentSection("Type", appearance: appearance) {
                VStack(alignment: .leading, spacing: Spacing.regular.points) {
                    ForEach(Typography.allCases, id: \.self) { style in
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.loose.points) {
                            Text(style == .data ? "09:30  LH-201  60" : "Autumn 2026–27")
                                .font(style.font)
                                .foregroundStyle(appearance.swiftUI(TextRole.primary))
                            Spacer()
                            Text(style.rawValue)
                                .font(Typography.caption.font)
                                .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                        }
                    }
                }
            }
            .id(Entry.type)

            ContentSection("Shape", appearance: appearance) {
                HStack(spacing: Spacing.loose.points) {
                    ForEach(Radius.allCases, id: \.self) { radius in
                        VStack(spacing: Spacing.snug.points) {
                            RoundedRectangle(cornerRadius: radius.points, style: .continuous)
                                .fill(appearance.swiftUI(SurfaceRole.well))
                                .frame(width: 82, height: 48)
                            Text("\(radius.rawValue) \(Int(radius.points))")
                                .font(Typography.data.font)
                                .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                        }
                    }
                }
            }
            .id(Entry.shape)
        }
    }

    private var roles: [TextRole] { [.primary, .secondary, .tertiary, .positive, .warning, .critical, .info] }

    private func ratio(_ role: TextRole) -> String {
        let value = appearance.colour(role).contrast(with: appearance.colour(SurfaceRole.base))
        return String(format: "%.2f:1", value)
    }
}

/// Every control, in every state — and, in the first row, controls that are actually live,
/// because a specimen of a hover state proves the colour and not that anything can reach it.
struct ComponentsPane: View {
    let appearance: Appearance
    @State private var roomName = "LH-201"
    @State private var seats = "forty"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ContentSection("Buttons", appearance: appearance) {
                VStack(alignment: .leading, spacing: Spacing.regular.points) {
                    HStack(spacing: Spacing.snug.points) {
                        ForEach(Emphasis.allCases, id: \.self) { emphasis in
                            ActionButton(emphasis: emphasis, appearance: appearance) {
                                Text("live — point at me")
                            }
                        }
                    }
                    Rule(appearance: appearance)
                        .padding(.vertical, Spacing.snug.points)
                    ForEach(Emphasis.allCases, id: \.self) { emphasis in
                        HStack(spacing: Spacing.snug.points) {
                            ForEach(ControlState.allCases, id: \.self) { state in
                                ActionButton(emphasis: emphasis, state: state, appearance: appearance) {
                                    Text(state.rawValue)
                                }
                            }
                        }
                    }
                }
            }
            .id(Entry.buttons)

            ContentSection("Fields", appearance: appearance) {
                HStack(alignment: .top, spacing: Spacing.loose.points) {
                    Field(label: "Room name", placeholder: "LH-201", value: $roomName, appearance: appearance)
                    Field(
                        label: "Seats",
                        placeholder: "60",
                        value: $seats,
                        problem: "That is not a number of seats.",
                        appearance: appearance
                    )
                }
            }
            .id(Entry.fields)

            ContentSection("Empty states", appearance: appearance) {
                EmptyState(
                    symbol: "rectangle.3.group",
                    title: "No rooms yet",
                    explanation: "Import a spreadsheet, or add the first one by hand.",
                    appearance: appearance
                )
                .frame(maxWidth: .infinity)
            }
            .id(Entry.empty)
        }
    }
}

/// A table, a list, and the badges — the shapes the application spends its time showing.
struct DataPane: View {
    let appearance: Appearance
    @State private var selected: String? = "Computer Lab 1"
    /// Wednesday afternoon, so the specimen opens with something to look at and something
    /// to drag away.
    @State private var blockedSlots: Set<Int> = [21, 22, 23]
    @State private var selectedSession: WeekBlock.ID? = 6
    @State private var zoom = WeekGrid.Zoom.standard

    // Numeric columns go last. A right-aligned figure followed by a left-aligned word
    // reads as one field — "60 published" — however much space is between them, because
    // the two are marching toward each other. Visible only once it was rendered.
    private let columns = [
        Column("Room"),
        Column("Location", width: 200),
        Column("Status", width: 120),
        Column("Seats", numeric: true, width: 56),
    ]

    private var rows: [DataRow] {
        [
            ("LH-201", "Block A", "60", "published"),
            ("Computer Lab 1", "Block C", "70", "over capacity"),
            ("Chemistry Lab", "Block B", "40", "draft"),
            ("Seminar Hall", "Block A", "120", "clash"),
        ].map { name, place, seats, status in
            DataRow(id: name, cells: [name, place, status, seats], isSelected: selected == name)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ContentSection("Rooms", appearance: appearance) {
                DataTable(columns: columns, rows: rows, appearance: appearance) { selected = $0 }
                    .padding(.horizontal, -Spacing.regular.points)
            }
            .id(Entry.tables)

            ContentSection("List rows", appearance: appearance) {
                VStack(spacing: 0) {
                    Row("Dr Meera Shah", detail: "Computer Science · 12 hours", value: "12",
                        isSelected: true, appearance: appearance)
                    Row("Prof A. Iyer", detail: "Mathematics · 8 hours", value: "8",
                        appearance: appearance)
                    Row("Dr K. Rao", detail: "Physics · 10 hours", value: "10",
                        appearance: appearance)
                }
            }
            .id(Entry.rows)

            ContentSection("Badges", appearance: appearance) {
                HStack(spacing: Spacing.snug.points) {
                    ForEach(Badge.Tone.allCases, id: \.self) { tone in
                        Badge(tone.rawValue, tone: tone, appearance: appearance)
                    }
                }
            }
            .id(Entry.badges)

            // The one component that is a *gesture* rather than a control, so the specimen
            // is live: a still picture of it says nothing about whether dragging across a
            // range works, and that is the whole feature.
            ContentSection("Availability", appearance: appearance) {
                AvailabilityGrid(
                    week: .init(
                        days: 5,
                        slotsPerDay: 8,
                        slotMinutes: 60,
                        dayStartMinute: 9 * 60,
                        breakSlots: [4]
                    ),
                    blocked: blockedSlots,
                    appearance: appearance,
                    block: { blockedSlots.formUnion($0) },
                    free: { blockedSlots.subtract($0) }
                )
            }
            .id(Entry.availability)

            // Live: selection, hover, the arrow keys and pinch all work here, against a
            // week that has a clash, an overlap, a pin and a dimmed block in it.
            ContentSection("Timetable week", showsRule: false, appearance: appearance) {
                VStack(alignment: .leading, spacing: Spacing.regular.points) {
                    HStack(spacing: Spacing.snug.points) {
                        ActionButton(enabled: zoom.canZoomOut, appearance: appearance, action: { zoom = zoom.zoomedOut }) {
                            Text("Zoom out")
                        }
                        ActionButton(enabled: zoom.canZoomIn, appearance: appearance, action: { zoom = zoom.zoomedIn }) {
                            Text("Zoom in")
                        }
                        Text("\(Int(zoom.rowHeight)) pt rows")
                            .font(Typography.data.font)
                            .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                    }
                    WeekGrid(
                        week: WeekSpecimen.week,
                        blocks: WeekSpecimen.blocks,
                        selection: $selectedSession,
                        zoom: $zoom,
                        dimmed: WeekSpecimen.dimmed,
                        presentation: .whole,
                        appearance: appearance
                    )
                }
            }
            .id(Entry.timetable)
        }
    }
}

/// The eight course tints as blocks, with the numbers the suite asserts beside them.
struct CourseColourSpecimen: View {
    let appearance: Appearance

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.regular.points) {
            HStack(spacing: Spacing.snug.points) {
                ForEach(CourseTint.all, id: \.self) { tint in
                    HStack(spacing: 0) {
                        Rectangle().fill(appearance.swiftUIEdge(tint)).frame(width: 3)
                        VStack(alignment: .leading, spacing: Spacing.hairline.points) {
                            Text("CS10\(tint.slot)")
                                .font(Typography.caption.font.weight(.semibold))
                                .foregroundStyle(appearance.swiftUI(TextRole.primary))
                            Text(ratio(tint))
                                .font(Typography.caption.font.monospacedDigit())
                                .foregroundStyle(appearance.swiftUI(TextRole.secondary))
                        }
                        .padding(.horizontal, Spacing.tight.points)
                        .padding(.vertical, Spacing.tight.points)
                        Spacer(minLength: 0)
                    }
                    .background(appearance.swiftUIFill(tint))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous))
                }
            }
            Text(separation)
                .font(Typography.caption.font.monospacedDigit())
                .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
        }
    }

    /// The weakest promised text on this fill.
    private func ratio(_ tint: CourseTint) -> String {
        let worst = CourseTint.promisedText
            .map { appearance.colour($0).contrast(with: appearance.fill(tint)) }
            .min() ?? 0
        return String(format: "%.1f:1", worst)
    }

    private var separation: String {
        let parts = ColourVision.allCases.map { vision in
            String(format: "%@ ΔE %.1f", vision.rawValue, appearance.closestCourseEdges(seenWith: vision).difference)
        }
        return "closest pair of edges — " + parts.joined(separator: " · ")
    }
}
