/// A week with every case the grid has to draw in it, and nothing running behind it.
///
/// Shared by the gallery, the snapshot sheets and the tests because each of them needs the
/// same awkward week, and three hand-written copies would drift into three weeks that each
/// leave out a different case. Every block is here for a reason, given beside it.
public enum WeekSpecimen {
    /// Five days, nine hourly slots from 09:00, lunch at 13:00.
    public static let week = Week(days: 5, slotsPerDay: 9, slotMinutes: 60, dayStartMinute: 9 * 60, breakSlots: [4])

    /// The two blocks of the clash, and the block that is dimmed.
    public static let clash: Set<WeekBlock.ID> = [4, 5]
    public static let dimmed: Set<WeekBlock.ID> = [9]

    public static let blocks: [WeekBlock] = [
        // A plain one-hour lecture.
        WeekBlock(id: 1, start: 0, duration: 1, title: "CS101", details: ["Lecture", "LH-101", "Dr M. Shah"],
                  tint: CourseTint(slot: 0)),
        // A two-hour lab with a tutorial starting inside it: drawn as well, not instead.
        WeekBlock(id: 2, start: 1, duration: 2, title: "CS110", details: ["Lab", "Computer Lab 1", "Prof A. Iyer"],
                  tint: CourseTint(slot: 1)),
        WeekBlock(id: 3, start: 2, duration: 1, title: "MA102", details: ["Tutorial", "SR-4", "Dr K. Rao"],
                  tint: CourseTint(slot: 2)),
        // A clash: two sessions in one room at one time, both sides marked.
        WeekBlock(id: 4, start: 9, duration: 1, title: "PH101", details: ["Lecture", "LH-101", "Dr S. Menon"],
                  tint: CourseTint(slot: 3), problems: ["room double booked"]),
        WeekBlock(id: 5, start: 9, duration: 1, title: "EE201", details: ["Lecture", "LH-101", "Dr P. Nair"],
                  tint: CourseTint(slot: 4), problems: ["room double booked"]),
        // Pinned, and long enough to show its details.
        WeekBlock(id: 6, start: 14, duration: 2, title: "CH101", details: ["Lab", "Chem Lab", "Dr R. Das", "CSE-A"],
                  tint: CourseTint(slot: 5), isPinned: true),
        WeekBlock(id: 7, start: 19, duration: 1, title: "BI101", details: ["Lecture", "LH-102", "Dr L. Fernandes"],
                  tint: CourseTint(slot: 6)),
        // A three-hour block on Thursday morning.
        WeekBlock(id: 8, start: 27, duration: 3, title: "EC201", details: ["Lab", "Electronics Lab", "Dr V. Pillai", "ECE-B"],
                  tint: CourseTint(slot: 7)),
        // Dimmed by a filter, still in its place.
        WeekBlock(id: 9, start: 24, duration: 1, title: "HS101", details: ["Seminar", "SR-2", "Dr N. Joshi"],
                  tint: CourseTint(slot: 2)),
        // The same course on another day wears the same colour.
        WeekBlock(id: 10, start: 42, duration: 1, title: "CS101", details: ["Lecture", "LH-101", "Dr M. Shah"],
                  tint: CourseTint(slot: 0)),
    ]
}
