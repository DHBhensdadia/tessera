import SwiftUI

/// One subject's week of teaching — a group's, an instructor's or a room's — as a grid of
/// days by slots with a block for every session.
///
/// ## How it is built, and why
///
/// **A view per block, over one drawn background.** The blocks are real views because they
/// are what a person points at, what VoiceOver reads, and what 5.4 will drag. The rules and
/// break hatching behind them are one `Canvas` because they are none of those things, and a
/// view per empty cell would be a hundred and fifty views whose only job is a hairline.
/// Measured in 5.1's plan (§2.1–2.2): every realistic week holds 60 fps either way; one
/// canvas for everything scrolls with 7 % late frames and cannot be hit-tested.
///
/// **Transient state is drawn above the grid, and the grid's own body never reads it.**
/// Hover, selection — and in later phases drag and drop-target tinting — live in
/// `Surface`, a layer above the blocks. Measured on a wall-sized grid, selection read by
/// every cell made 77.6 % of frames late; lifted into an overlay, the block layer is not
/// re-evaluated at all when only the selection changes. One subject's week does not need
/// the discipline yet; 5.4, which moves a block every frame, will, and it is free now. A
/// test counts block-layer evaluations to keep it that way.
///
/// What does the work is that the block layer is never *given* the selection. Its
/// `.equatable()` is not load-bearing today — removed, the count test still passes,
/// because SwiftUI already skips a view whose inputs compare equal field by field. It is
/// there for 5.4: the first closure handed to the blocks makes field-by-field comparison
/// fail open, and the explicit `==` is what keeps them skipped then.
///
/// **One gesture over the whole grid**, the same reasoning as `AvailabilityGrid` and #16:
/// the pointer, the click and the drag are answered by `WeekLayout.block(at:)`, so they
/// cannot disagree about which block is where.
///
/// **Zoom is row height**, in discrete steps — a grid at 31.4 pt rows is a grid with
/// fractional hairlines. Column width follows the pane, so there is no horizontal scroll
/// and the clock column never leaves the screen; the day header pins while the week
/// scrolls under it.
public struct WeekGrid: View {
    /// Row height, in steps.
    public struct Zoom: Hashable, Sendable {
        /// 18 pt is the smallest row a one-line block still fits in; 56 pt is roughly where
        /// a teaching day stops fitting on a laptop screen.
        public static let rowHeights: [CGFloat] = [18, 22, 26, 32, 40, 48, 56]
        public static let standard = Zoom(rowHeight: 26)

        public let rowHeight: CGFloat

        /// Snapped to the nearest step, so a height remembered from a different step list
        /// still lands on a real one.
        public init(rowHeight: CGFloat) {
            self.rowHeight = Self.rowHeights.min { abs($0 - rowHeight) < abs($1 - rowHeight) } ?? 26
        }

        private var index: Int { Self.rowHeights.firstIndex(of: rowHeight) ?? 0 }
        public var canZoomIn: Bool { index < Self.rowHeights.count - 1 }
        public var canZoomOut: Bool { index > 0 }
        public var zoomedIn: Zoom { Zoom(rowHeight: Self.rowHeights[min(index + 1, Self.rowHeights.count - 1)]) }
        public var zoomedOut: Zoom { Zoom(rowHeight: Self.rowHeights[max(index - 1, 0)]) }
    }

    /// Scrolling in a window, or the whole week at full height.
    ///
    /// `ImageRenderer` draws a `ScrollView` as nothing, so anything rendering the grid into
    /// a bitmap — the snapshot sheets, `--render` — asks for the whole week.
    public enum Presentation: Sendable {
        case scrolling
        case whole
    }

    let layout: WeekLayout
    @Binding private var selection: WeekBlock.ID?
    @Binding private var zoom: Zoom
    private let dimmed: Set<WeekBlock.ID>
    private let pinnedHover: WeekBlock.ID?
    private let presentation: Presentation
    private let appearance: Appearance

    /// - Parameters:
    ///   - dimmed: blocks a filter does not match. They stay where they are — a timetable
    ///     that hides a session shows free time that is not free — and are drawn quietly.
    ///   - hover: draw this block as hovered whatever the pointer is doing. For specimens,
    ///     the way `ControlState` pins a button's state.
    public init(
        week: Week,
        blocks: [WeekBlock],
        selection: Binding<WeekBlock.ID?> = .constant(nil),
        zoom: Binding<Zoom> = .constant(.standard),
        dimmed: Set<WeekBlock.ID> = [],
        hover: WeekBlock.ID? = nil,
        presentation: Presentation = .scrolling,
        appearance: Appearance
    ) {
        self.layout = WeekLayout(week: week, blocks: blocks)
        self._selection = selection
        self._zoom = zoom
        self.dimmed = dimmed
        self.pinnedHover = hover
        self.presentation = presentation
        self.appearance = appearance
    }

    static let clockWidth: CGFloat = 52
    static let headerHeight: CGFloat = 28
    static let contentID = "week-content"
    nonisolated static let scrollSpace = "week-scroll"

    /// Where the week is scrolled to and where a pinch began — what a zoom needs to keep its
    /// anchor still. A reference held in state, not observed state: it is written on every
    /// frame of a scroll and read only when the zoom changes, and an observed value would
    /// re-evaluate this whole view for every one of those frames.
    @State private var tracker = ScrollTracker()

    /// Scroll so that the zoom's anchor is where it was before the rows changed height.
    ///
    /// Keyboard and toolbar zooms leave nothing in `tracker.pointer`, and anchor to the top of
    /// what is visible; a pinch records where it started, and anchors there.
    private func anchor(zoomingFrom old: Zoom, to new: Zoom, with scroller: ScrollViewProxy) {
        let scrolled = Self.headerHeight - tracker.contentTop
        let anchor = tracker.pointer.map {
            ZoomAnchor.pointer(at: $0, scrolled: scrolled, rowHeight: old.rowHeight)
        } ?? .top(scrolled: scrolled, rowHeight: old.rowHeight)
        tracker.pointer = nil
        guard let unit = anchor.unitPoint(
            rowHeight: new.rowHeight,
            contentHeight: CGFloat(week.slotsPerDay) * new.rowHeight,
            viewport: tracker.viewport,
            header: Self.headerHeight
        ) else { return }
        scroller.scrollTo(Self.contentID, anchor: UnitPoint(x: 0, y: unit))
    }

    private var week: Week { layout.week }

    public var body: some View {
        Group {
            switch presentation {
            case .scrolling:
                ScrollViewReader { scroller in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            SwiftUI.Section {
                                content
                                    .id(Self.contentID)
                                    // Written into a plain reference rather than state: it
                                    // changes on every frame of a scroll, and only a zoom
                                    // ever reads it.
                                    .onGeometryChange(for: CGFloat.self) { proxy in
                                        proxy.frame(in: .named(Self.scrollSpace)).minY
                                    } action: { tracker.contentTop = $0 }
                            } header: {
                                header
                            }
                        }
                    }
                    .coordinateSpace(.named(Self.scrollSpace))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tracker.viewport = $0 }
                    // Keyboard selection can move to a block below the fold; following it
                    // is the difference between navigating and selecting blind.
                    .onChange(of: selection) { _, id in
                        guard let id else { return }
                        withAnimation(Motion.panel.animation(appearance)) { scroller.scrollTo(id) }
                    }
                    .onChange(of: zoom) { old, new in
                        anchor(zoomingFrom: old, to: new, with: scroller)
                    }
                }
            case .whole:
                VStack(spacing: 0) {
                    header
                    content
                }
            }
        }
        .background(appearance.swiftUI(SurfaceRole.base))
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.rightArrow, .downArrow, .leftArrow, .upArrow, .escape]) { press in
            switch press.key {
            case .escape: selection = nil
            case .rightArrow, .downArrow: selection = layout.neighbour(of: selection, offset: 1)
            default: selection = layout.neighbour(of: selection, offset: -1)
            }
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timetable week")
    }

    private var header: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.clockWidth)
            ForEach(0..<week.days, id: \.self) { day in
                SwiftUI.Text(week.name(ofDay: day))
                    .font(Typography.caption.font.weight(.semibold))
                    .foregroundStyle(appearance.swiftUI(TextRole.secondary))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: Self.headerHeight)
        .background(appearance.swiftUI(SurfaceRole.base))
        .overlay(alignment: .bottom) {
            Rectangle().fill(appearance.swiftUI(LineRole.border)).frame(height: 1)
        }
        .accessibilityHidden(true)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(0..<week.slotsPerDay, id: \.self) { index in
                    SwiftUI.Text(week.label(forSlotOfDay: index))
                        .font(Typography.caption.font.monospacedDigit())
                        .foregroundStyle(appearance.swiftUI(TextRole.tertiary))
                        .padding(.trailing, Spacing.snug.points)
                        .padding(.top, Spacing.hairline.points)
                        .frame(width: Self.clockWidth, height: zoom.rowHeight, alignment: .topTrailing)
                }
            }
            .accessibilityHidden(true)

            GeometryReader { geometry in
                let metrics = GridMetrics(
                    columnWidth: geometry.size.width / CGFloat(week.days),
                    rowHeight: zoom.rowHeight
                )
                ZStack(alignment: .topLeading) {
                    WeekBackground(week: week, metrics: metrics, appearance: appearance)
                    BlockLayer(layout: layout, metrics: metrics, dimmed: dimmed, appearance: appearance)
                        .equatable()
                    Surface(
                        layout: layout,
                        metrics: metrics,
                        selection: $selection,
                        zoom: $zoom,
                        pinnedHover: pinnedHover,
                        dimmed: dimmed,
                        tracker: tracker,
                        appearance: appearance
                    )
                }
            }
            .frame(height: CGFloat(week.slotsPerDay) * zoom.rowHeight)
        }
    }
}

/// Unit coordinates to points and back. Everything that turns the layout into pixels goes
/// through here, so the drawing and the hit-testing share one conversion.
struct GridMetrics: Equatable, Sendable {
    let columnWidth: CGFloat
    let rowHeight: CGFloat

    /// The gap left around every block, so two blocks side by side read as two.
    static let gutter: CGFloat = 1

    func frame(of placement: WeekLayout.Placement) -> CGRect {
        let unit = placement.unitFrame
        return CGRect(
            x: unit.minX * columnWidth,
            y: unit.minY * rowHeight,
            width: unit.width * columnWidth,
            height: unit.height * rowHeight
        ).insetBy(dx: Self.gutter, dy: Self.gutter)
    }

    func unit(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x / max(columnWidth, 1), y: point.y / max(rowHeight, 1))
    }
}

/// The rules and the breaks: everything behind the blocks, in one draw.
private struct WeekBackground: View {
    let week: Week
    let metrics: GridMetrics
    let appearance: Appearance

    var body: some View {
        Canvas { context, size in
            let rule = GraphicsContext.Shading.color(appearance.swiftUI(LineRole.border))

            // Breaks first, so the rules are drawn over them. Hatched rather than tinted: a
            // break is not a state anybody chose, it is time the grid does not offer, and
            // it must not read as a session to a colourblind eye or in greyscale.
            for index in week.breakSlots.sorted() where index < week.slotsPerDay {
                let band = CGRect(
                    x: 0, y: CGFloat(index) * metrics.rowHeight,
                    width: size.width, height: metrics.rowHeight
                )
                context.fill(Path(band), with: .color(appearance.swiftUI(SurfaceRole.well)))
                var hatching = Path()
                var x = band.minX - band.height
                while x < band.maxX {
                    hatching.move(to: CGPoint(x: x, y: band.maxY))
                    hatching.addLine(to: CGPoint(x: x + band.height, y: band.minY))
                    x += 6
                }
                context.drawLayer { layer in
                    layer.clip(to: Path(band))
                    layer.stroke(hatching, with: rule, lineWidth: 1)
                }
            }

            var lines = Path()
            for row in 1...week.slotsPerDay {
                let y = CGFloat(row) * metrics.rowHeight - 0.5
                lines.move(to: CGPoint(x: 0, y: y))
                lines.addLine(to: CGPoint(x: size.width, y: y))
            }
            for day in 0..<week.days {
                let x = CGFloat(day) * metrics.columnWidth + 0.5
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(lines, with: rule, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

/// Every block, and nothing that changes while a person is merely pointing.
///
/// `Equatable` so that what decides whether it redraws is written down rather than left to
/// SwiftUI's field-by-field comparison — see the note on `WeekGrid` for why that matters
/// once a closure arrives.
struct BlockLayer: View, Equatable {
    let layout: WeekLayout
    let metrics: GridMetrics
    let dimmed: Set<WeekBlock.ID>
    let appearance: Appearance

    /// `nonisolated` because `View` is main-actor isolated and `Equatable` is not; without it
    /// Swift 6 diagnoses the conformance as crossing isolation.
    nonisolated static func == (lhs: BlockLayer, rhs: BlockLayer) -> Bool {
        lhs.layout == rhs.layout && lhs.metrics == rhs.metrics
            && lhs.dimmed == rhs.dimmed && lhs.appearance == rhs.appearance
    }

    var body: some View {
        let _ = Evaluations.record(.blocks)
        ZStack(alignment: .topLeading) {
            ForEach(layout.placements, id: \.block.id) { placement in
                let frame = metrics.frame(of: placement)
                BlockView(
                    block: placement.block,
                    height: frame.height,
                    isDimmed: dimmed.contains(placement.block.id),
                    appearance: appearance
                )
                .frame(width: max(frame.width, 0), height: max(frame.height, 0))
                .offset(x: frame.minX, y: frame.minY)
            }
        }
        // Read by VoiceOver through `Surface`, which knows the selection. Exposing these
        // too would announce every block twice.
        .accessibilityHidden(true)
    }
}

/// One session: a quiet fill, a saturated edge, and as much text as fits.
private struct BlockView: View {
    let block: WeekBlock
    let height: CGFloat
    let isDimmed: Bool
    let appearance: Appearance

    static let edgeWidth: CGFloat = 3
    /// The height of one caption line, for deciding how many lines fit.
    static let lineHeight: CGFloat = 15

    private var capacity: Int {
        max(1, Int((height - 2 * Spacing.hairline.points) / Self.lineHeight))
    }

    /// The lines under the title, in the order they are given up when space runs out:
    /// the broken rules before the details, because a clash is the thing to see.
    private var lines: [(text: String, role: TextRole)] {
        var lines: [(String, TextRole)] = []
        if block.isBroken { lines.append((block.problems.joined(separator: " · "), .critical)) }
        lines += block.details.map { ($0, isDimmed ? .tertiary : .secondary) }
        return Array(lines.prefix(capacity - 1))
    }

    /// The title, and — when it is the only line that fits — the first detail after it.
    ///
    /// Decided looking at a department-sized term, as 5.1 part 2 asked: a one-hour block on an
    /// hourly grid at the standard zoom has one line, and `CS101` alone answers *what* and not
    /// *where*. `CS101 · LH-101` answers both, and the code stays first, so a narrow column
    /// truncates the room before it touches the course.
    private var title: String {
        guard capacity == 1, let first = block.details.first else { return block.title }
        return "\(block.title) · \(first)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous)
        HStack(spacing: 0) {
            Rectangle()
                .fill(isDimmed ? appearance.swiftUI(LineRole.border) : appearance.swiftUIEdge(block.tint))
                .frame(width: Self.edgeWidth)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Spacing.tight.points) {
                    SwiftUI.Text(title)
                        .font(Typography.caption.font.weight(.semibold))
                        .foregroundStyle(appearance.swiftUI(isDimmed ? TextRole.tertiary : TextRole.primary))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if block.isPinned {
                        Image(systemName: "pin.fill")
                            .font(Typography.caption.font)
                            .imageScale(.small)
                            .foregroundStyle(appearance.swiftUI(TextRole.secondary))
                    }
                    if block.isBroken {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(Typography.caption.font)
                            .imageScale(.small)
                            .foregroundStyle(appearance.swiftUI(TextRole.critical))
                    }
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    SwiftUI.Text(line.text)
                        .font(Typography.caption.font)
                        .foregroundStyle(appearance.swiftUI(line.role))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, Spacing.tight.points)
            .padding(.vertical, Spacing.hairline.points)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(isDimmed ? appearance.swiftUI(SurfaceRole.well) : appearance.swiftUIFill(block.tint))
        .clipShape(shape)
        .overlay {
            // Dimming never quiets a violation: a filter that hid a clash would be a
            // timetable that lies about whether it works.
            if block.isBroken {
                shape.strokeBorder(appearance.swiftUI(LineRole.critical), lineWidth: 1.5)
            }
        }
    }
}

/// The layer a person actually touches: hover, selection, the click, the pinch, and the
/// accessibility elements — everything that changes at pointer speed, kept out of the
/// block layer's body.
private struct Surface: View {
    let layout: WeekLayout
    let metrics: GridMetrics
    @Binding var selection: WeekBlock.ID?
    @Binding var zoom: WeekGrid.Zoom
    let pinnedHover: WeekBlock.ID?
    /// Said aloud, because it is shown: a dimmed block is one the filter does not match, and
    /// a person who cannot see the dimming would otherwise hear every block as a match.
    let dimmed: Set<WeekBlock.ID>
    let tracker: ScrollTracker
    let appearance: Appearance

    @State private var hovered: WeekBlock.ID?
    /// Pinch is accumulated and spent in whole steps, so one gesture can travel more than
    /// one step and a small one travels none.
    @State private var pinch: CGFloat = 1

    private var shownHover: WeekBlock.ID? { pinnedHover ?? hovered }

    var body: some View {
        let _ = Evaluations.record(.surface)
        ZStack(alignment: .topLeading) {
            Color.clear

            if let id = shownHover, id != selection, let placement = layout.placement(of: id) {
                ring(placement, colour: appearance.swiftUI(LineRole.borderStrong), width: 1)
            }
            if let id = selection, let placement = layout.placement(of: id) {
                ring(placement, colour: appearance.swiftUI(LineRole.focusRing), width: 2)
            }

            ForEach(layout.placements, id: \.block.id) { placement in
                let frame = metrics.frame(of: placement)
                let id = placement.block.id
                Color.clear
                    .frame(width: max(frame.width, 0), height: max(frame.height, 0))
                    .offset(x: frame.minX, y: frame.minY)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(
                        layout.spokenDescription(of: placement)
                            + (dimmed.contains(id) ? ", does not match the filter" : "")
                    )
                    .accessibilityAddTraits(selection == id ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { selection = id }
                    .id(id)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = layout.block(at: metrics.unit(point))
            case .ended: hovered = nil
            }
        }
        .onTapGesture(coordinateSpace: .local) { point in
            selection = layout.block(at: metrics.unit(point))
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    let step: CGFloat = 1.25
                    let ratio = value.magnification / pinch
                    if ratio >= step, zoom.canZoomIn {
                        tracker.pointer = value.startLocation.y
                        zoom = zoom.zoomedIn
                        pinch = value.magnification
                    } else if ratio <= 1 / step, zoom.canZoomOut {
                        tracker.pointer = value.startLocation.y
                        zoom = zoom.zoomedOut
                        pinch = value.magnification
                    }
                }
                .onEnded { _ in pinch = 1 }
        )
    }

    private func ring(_ placement: WeekLayout.Placement, colour: Color, width: CGFloat) -> some View {
        let frame = metrics.frame(of: placement).insetBy(dx: -width / 2, dy: -width / 2)
        return RoundedRectangle(cornerRadius: Radius.control.points, style: .continuous)
            .strokeBorder(colour, lineWidth: width)
            .frame(width: max(frame.width, 0), height: max(frame.height, 0))
            .offset(x: frame.minX, y: frame.minY)
            .allowsHitTesting(false)
    }
}

/// What a zoom needs to know about the scroll view, kept out of observed state.
@MainActor
final class ScrollTracker {
    /// Where the week's first row is, in the scroll view's own coordinates. `headerHeight`
    /// at rest; smaller as the week scrolls up under the pinned header.
    var contentTop: CGFloat = WeekGrid.headerHeight
    var viewport: CGFloat = 0
    /// Where the pinch that is changing the zoom began, in the week's coordinates. Set just
    /// before the zoom changes and spent by it; nil means the zoom came from somewhere with
    /// no location.
    var pointer: CGFloat?
}

/// How many times each layer's body has run — the instrument behind the guard that
/// selection does not re-evaluate the blocks.
///
/// A frame-rate assertion could not be that guard: one subject's week holds 60 fps whether
/// or not the blocks are re-evaluated, so a regression would not move the number. A count
/// can fail. Compiled into debug builds only; in a release build `record` is empty.
@MainActor
enum Evaluations {
    enum Layer { case blocks, surface }

    #if DEBUG
    private(set) static var counts: [Layer: Int] = [:]
    static func record(_ layer: Layer) { counts[layer, default: 0] += 1 }
    static func count(_ layer: Layer) -> Int { counts[layer, default: 0] }
    #else
    static func record(_ layer: Layer) {}
    #endif
}
