import Foundation

/// What a timetable grid draws: one session in one subject's week.
///
/// Knows nothing about the engine. The application turns a `GridCell` into one of these,
/// which keeps the design system free of the generated client and lets the gallery, the
/// snapshot sheets and the tests draw a week with nothing running behind them.
public struct WeekBlock: Identifiable, Hashable, Sendable {
    /// The session. Unique within one subject's week — a session is in a week once.
    public let id: Int
    /// Week-absolute, like every slot the engine sends.
    public let start: Int
    /// In slots. A two-hour lab on a half-hour grid is four.
    public let duration: Int
    /// The course code: the one thing a block always shows, however small it is drawn.
    public let title: String
    /// Everything else worth reading, most important first — kind, room, instructors,
    /// attendees. A block shows as many as fit and drops the rest from the end.
    public let details: [String]
    public let tint: CourseTint
    public let isPinned: Bool
    /// The names of the hard rules this session breaks. Non-empty means it is drawn as a
    /// violation — an outline **and** the words, never colour alone (WCAG 1.4.1).
    public let problems: [String]

    public init(
        id: Int,
        start: Int,
        duration: Int,
        title: String,
        details: [String] = [],
        tint: CourseTint,
        isPinned: Bool = false,
        problems: [String] = []
    ) {
        self.id = id
        self.start = start
        self.duration = max(1, duration)
        self.title = title
        self.details = details
        self.tint = tint
        self.isPinned = isPinned
        self.problems = problems
    }

    public var isBroken: Bool { !problems.isEmpty }
}

/// Where every block of a week goes, decided once, as numbers.
///
/// **Overlap is drawn side by side, never on top.** A week holds more than one session at
/// a time exactly when something is wrong — a clash — or when a session starts inside a
/// longer one's span. Phase 5.1 found the projection that feeds this could draw neither;
/// the fix there was to give a cell a *list* of blocks. Here the same honesty is geometry:
/// blocks that overlap share their day's column in lanes, the way a calendar draws two
/// meetings at once, and each keeps its full duration. Nothing is covered, so nothing can
/// be hidden.
///
/// Lanes are allotted per **cluster** — a run of blocks linked by overlap — rather than per
/// day, so one clash on Monday morning halves Monday morning and leaves Monday afternoon
/// at full width.
///
/// Pure, and in unit coordinates — a column is one day wide and a row is one slot tall —
/// so every question about it is a test rather than a screenshot, and zoom is a
/// multiplication rather than a new layout.
public struct WeekLayout: Equatable, Sendable {
    /// A block, and where it lands.
    public struct Placement: Equatable, Sendable {
        public let block: WeekBlock
        public let day: Int
        public let slotOfDay: Int
        /// How many rows it is drawn across: its duration, cut at the end of the day.
        public let rows: Int
        /// Which lane of its cluster, from the left, and how many lanes the cluster has.
        public let lane: Int
        public let lanes: Int

        /// Its rectangle in unit coordinates: x in days, y in slots.
        public var unitFrame: CGRect {
            let width = 1 / CGFloat(lanes)
            return CGRect(
                x: CGFloat(day) + CGFloat(lane) * width,
                y: CGFloat(slotOfDay),
                width: width,
                height: CGFloat(rows)
            )
        }
    }

    public let week: Week
    /// In reading order: by day, then by start, then left to right.
    public let placements: [Placement]
    /// Blocks that start outside the week — reported rather than dropped, because a block
    /// that silently fails to appear is the defect this layout exists to make impossible.
    public let outside: [WeekBlock.ID]

    public init(week: Week, blocks: [WeekBlock]) {
        self.week = week
        var outside: [WeekBlock.ID] = []
        var byDay: [Int: [WeekBlock]] = [:]
        for block in blocks {
            guard week.contains(block.start) else {
                outside.append(block.id)
                continue
            }
            byDay[week.day(of: block.start), default: []].append(block)
        }
        self.outside = outside
        self.placements = byDay.keys.sorted().flatMap { day in
            Self.lay(byDay[day] ?? [], on: day, in: week)
        }
    }

    /// One day's blocks into lanes.
    ///
    /// Longest first among blocks starting together, so a lab sits to the left of the
    /// lecture that starts with it and reads as the thing the lecture interrupts; then by
    /// id, so the same timetable always draws the same way.
    private static func lay(_ blocks: [WeekBlock], on day: Int, in week: Week) -> [Placement] {
        struct Item {
            let block: WeekBlock
            let start: Int
            let rows: Int
            var end: Int { start + rows }
        }
        let items = blocks.map { block -> Item in
            let start = week.slotOfDay(block.start)
            return Item(block: block, start: start, rows: min(block.duration, week.slotsPerDay - start))
        }.sorted { ($0.start, -$0.rows, $0.block.id) < ($1.start, -$1.rows, $1.block.id) }

        var placed: [Placement] = []
        var cluster: [(item: Item, lane: Int)] = []
        var laneEnds: [Int] = []
        var clusterEnd = Int.min

        func close() {
            for (item, lane) in cluster {
                placed.append(Placement(
                    block: item.block, day: day, slotOfDay: item.start,
                    rows: item.rows, lane: lane, lanes: laneEnds.count
                ))
            }
            cluster = []
            laneEnds = []
        }

        for item in items {
            if item.start >= clusterEnd { close() }
            if let free = laneEnds.firstIndex(where: { $0 <= item.start }) {
                laneEnds[free] = item.end
                cluster.append((item, free))
            } else {
                laneEnds.append(item.end)
                cluster.append((item, laneEnds.count - 1))
            }
            clusterEnd = max(clusterEnd, item.end)
        }
        close()
        return placed.sorted { ($0.slotOfDay, $0.lane) < ($1.slotOfDay, $1.lane) }
    }

    /// The block under a point given in unit coordinates, if any.
    ///
    /// One answer for the pointer, the click and — in 5.4 — the drag, so the three cannot
    /// disagree about which block is where.
    public func block(at point: CGPoint) -> WeekBlock.ID? {
        placements.first { $0.unitFrame.contains(point) }?.block.id
    }

    public func placement(of id: WeekBlock.ID) -> Placement? {
        placements.first { $0.block.id == id }
    }

    /// The block `offset` steps from `id` in reading order, stopping at either end.
    ///
    /// With nothing selected, moving forward starts at the first block and moving back at
    /// the last — the arrow key does something rather than nothing.
    public func neighbour(of id: WeekBlock.ID?, offset: Int) -> WeekBlock.ID? {
        guard !placements.isEmpty else { return nil }
        guard let id, let index = placements.firstIndex(where: { $0.block.id == id }) else {
            return offset >= 0 ? placements.first?.block.id : placements.last?.block.id
        }
        let target = min(max(index + offset, 0), placements.count - 1)
        return placements[target].block.id
    }

    /// What VoiceOver says for a block: everything the eye gets, in words.
    ///
    /// The colour is deliberately absent. It carries nothing the course code does not, and
    /// "teal" read aloud would be noise.
    public func spokenDescription(of placement: Placement) -> String {
        let block = placement.block
        let from = week.label(forSlotOfDay: placement.slotOfDay)
        let to = week.label(forSlotOfDay: placement.slotOfDay + placement.rows)
        var parts = [block.title, "\(week.spokenName(ofDay: placement.day)) \(from) to \(to)"]
        parts += block.details
        if block.isPinned { parts.append("pinned") }
        if block.isBroken { parts.append("breaks " + block.problems.joined(separator: ", ")) }
        if placement.lanes > 1 { parts.append("overlaps another session") }
        return parts.joined(separator: ", ")
    }
}
