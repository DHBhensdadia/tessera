import Foundation

/// The shape of a teaching week. Everything needed to draw one, and nothing about who owns
/// it or what is taught in it.
///
/// Two grids draw a week — availability, where a cell is the thing being painted, and the
/// timetable, where a session is — and they used to be heading for two week models that
/// differed in nothing. This is the one, lifted out of `AvailabilityGrid` when the second
/// grid arrived rather than after the two had drifted.
///
/// **Slots are week-absolute integers** (#6), which is what the engine stores and what the
/// solver reads: `day × slotsPerDay + slotOfDay`. Breaks are the exception and are
/// *slot-of-day* indices, because a lunch break recurs at the same time every day — storing
/// the week-absolute form would make "move lunch by half an hour" a rewrite of every day.
/// The two coordinate systems meet here and nowhere else.
public struct Week: Hashable, Sendable {
    public let days: Int
    public let slotsPerDay: Int
    public let slotMinutes: Int
    public let dayStartMinute: Int
    /// Slot-of-day indices, per the note above.
    public let breakSlots: Set<Int>

    /// Degenerate input is clamped rather than trusted: a week of zero days is not a
    /// rendering problem, it is a division by zero.
    public init(
        days: Int,
        slotsPerDay: Int,
        slotMinutes: Int,
        dayStartMinute: Int,
        breakSlots: Set<Int> = []
    ) {
        self.days = max(1, days)
        self.slotsPerDay = max(1, slotsPerDay)
        self.slotMinutes = max(1, slotMinutes)
        self.dayStartMinute = dayStartMinute
        self.breakSlots = breakSlots
    }

    /// How many slots the week has, breaks included.
    public var slotCount: Int { days * slotsPerDay }

    public func slot(day: Int, of slotOfDay: Int) -> Int { day * slotsPerDay + slotOfDay }
    public func day(of slot: Int) -> Int { slot / slotsPerDay }
    public func slotOfDay(_ slot: Int) -> Int { slot % slotsPerDay }
    public func isBreak(_ slot: Int) -> Bool { breakSlots.contains(slotOfDay(slot)) }
    /// Whether a week-absolute slot is inside this week at all.
    public func contains(_ slot: Int) -> Bool { (0..<slotCount).contains(slot) }

    /// The clock time a slot-of-day starts at, as a person reads it.
    ///
    /// Also answers *when does it end*: the end of a run is the start of the slot after it,
    /// so `label(forSlotOfDay: slotsPerDay)` is the close of the day and is allowed.
    public func label(forSlotOfDay index: Int) -> String {
        let minute = dayStartMinute + index * slotMinutes
        return String(format: "%02d:%02d", (minute / 60) % 24, minute % 60)
    }

    /// Monday first, however many days the grid has. A `TimeGrid` is a count of teaching
    /// days rather than a set of weekdays (#126 records the divergence from P7's mock), so
    /// five days is Monday to Friday and there is no way to express Mon/Wed/Fri.
    public func name(ofDay day: Int) -> String {
        Self.shortNames[min(max(day, 0), Self.shortNames.count - 1)]
    }

    /// The same, spelled out — for VoiceOver, which reads "Mon" as a word.
    public func spokenName(ofDay day: Int) -> String {
        Self.spokenNames[min(max(day, 0), Self.spokenNames.count - 1)]
    }

    private static let shortNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private static let spokenNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
}
