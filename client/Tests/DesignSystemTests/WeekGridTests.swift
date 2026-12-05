import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

/// Where a week's blocks go — the geometry, as numbers.
///
/// The two defects phase 5.1 found in the engine's projection were both of this kind: a
/// clash that drew one side, and a session starting inside another's span that one reader
/// drew and the other did not. Both were invisible in a solved timetable and in a
/// screenshot of one. So the layout is pure and every case is asserted here, where a
/// regression is a failed expectation rather than a block nobody noticed was missing.
struct WeekLayoutTests {
    /// Monday to Friday, eight hourly slots, lunch at slot-of-day 4.
    private let week = Week(days: 5, slotsPerDay: 8, slotMinutes: 60, dayStartMinute: 9 * 60, breakSlots: [4])

    private func block(_ id: Int, at start: Int, for duration: Int = 1) -> WeekBlock {
        WeekBlock(id: id, start: start, duration: duration, title: "B\(id)", tint: CourseTint(slot: id))
    }

    private func placement(_ id: Int, in layout: WeekLayout) throws -> WeekLayout.Placement {
        try #require(layout.placement(of: id), "block \(id) was not placed")
    }

    @Test func aBlockLandsOnItsDayAndSlot() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 10)])  // Tuesday, slot 2
        let one = try placement(1, in: layout)
        #expect(one.day == 1)
        #expect(one.slotOfDay == 2)
        #expect(one.rows == 1)
        #expect(one.lanes == 1)
    }

    /// Clause 3, first half: a two-hour lab is one block across two rows — not two blocks,
    /// and not one row.
    @Test func aTwoSlotLabIsOneBlockAcrossTwoRows() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 0, for: 2)])
        #expect(layout.placements.count == 1)
        #expect(try placement(1, in: layout).rows == 2)
        #expect(try placement(1, in: layout).unitFrame == CGRect(x: 0, y: 0, width: 1, height: 2))
    }

    /// Clause 4: both sides of a clash are drawn, side by side, and neither covers the other.
    @Test func aClashDrawsBothSides() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 0), block(2, at: 0)])
        let first = try placement(1, in: layout)
        let second = try placement(2, in: layout)

        #expect(layout.placements.count == 2, "both sides of the clash must be placed")
        #expect(first.lanes == 2 && second.lanes == 2)
        #expect(Set([first.lane, second.lane]) == [0, 1])
        #expect(!first.unitFrame.intersects(second.unitFrame), "one side of the clash covers the other")
    }

    /// Clause 3, second half — §1d's exact case: a lab at 09:00 for two hours and a lecture
    /// at 10:00. The lecture is drawn as well, not instead, and the lab keeps its full length.
    @Test func aSessionStartingInsideAnothersSpanIsDrawnAsWell() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 0, for: 2), block(2, at: 1)])
        let lab = try placement(1, in: layout)
        let lecture = try placement(2, in: layout)

        #expect(lab.rows == 2, "the lab was cut short by what starts inside it")
        #expect(lecture.rows == 1)
        #expect(lab.lane == 0, "the longer block, starting first, sits on the left")
        #expect(lecture.lane == 1)
        #expect(!lab.unitFrame.intersects(lecture.unitFrame))
    }

    /// Lanes belong to a cluster, not a day: a clash at 09:00 must not halve 14:00.
    @Test func anOverlapNarrowsOnlyWhatItOverlaps() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 0), block(2, at: 0), block(3, at: 5)])
        #expect(try placement(3, in: layout).lanes == 1)
        #expect(try placement(3, in: layout).unitFrame.width == 1)
    }

    /// Back to back is not overlap. A lecture ending at 10:00 and another starting at 10:00
    /// each get the full width.
    @Test func backToBackIsNotAnOverlap() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 0), block(2, at: 1)])
        #expect(try placement(1, in: layout).lanes == 1)
        #expect(try placement(2, in: layout).lanes == 1)
    }

    /// A lane frees up when its block ends, so three blocks where only two ever overlap at
    /// once need two lanes, not three.
    @Test func aLaneIsReusedOnceItsBlockEnds() throws {
        // 1: 09–11 · 2: 09–10 · 3: 10–11 — 3 fits under 2.
        let layout = WeekLayout(week: week, blocks: [block(1, at: 0, for: 2), block(2, at: 0), block(3, at: 1)])
        #expect(layout.placements.allSatisfy { $0.lanes == 2 })
        let third = try placement(3, in: layout)
        let second = try placement(2, in: layout)
        #expect(third.lane == second.lane)
    }

    /// When more than one lane is free, the leftmost is taken. Any free lane would be valid;
    /// this one keeps a cluster packed to the left and makes the same timetable draw the same
    /// way every time.
    @Test func theLeftmostFreeLaneIsTaken() throws {
        // 1 and 2: 09–10 · 3: 09–12 (longest, so lane 0) · 4: from 10, when lanes 1 and 2 are free.
        let layout = WeekLayout(week: week, blocks: [
            block(1, at: 0), block(2, at: 0), block(3, at: 0, for: 3), block(4, at: 1),
        ])
        #expect(try placement(3, in: layout).lane == 0)
        #expect(try placement(4, in: layout).lane == 1)
    }

    /// No two placed blocks ever share a point, for any arrangement. Property-checked over
    /// random weeks, because the cases above are the ones somebody thought of.
    @Test func noArrangementEverCoversABlock() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let count = Int.random(in: 1...12, using: &generator)
            let blocks = (0..<count).map { id in
                block(id, at: Int.random(in: 0..<week.slotCount, using: &generator),
                      for: Int.random(in: 1...4, using: &generator))
            }
            let layout = WeekLayout(week: week, blocks: blocks)
            #expect(layout.placements.count == count, "every block is placed")
            for (i, a) in layout.placements.enumerated() {
                #expect(a.unitFrame.maxY <= CGFloat(week.slotsPerDay), "a block runs off the end of the day")
                for b in layout.placements[(i + 1)...] {
                    let overlap = a.unitFrame.intersection(b.unitFrame)
                    #expect(overlap.isNull || overlap.width * overlap.height < 1e-9,
                            "blocks \(a.block.id) and \(b.block.id) overlap on screen")
                }
            }
        }
    }

    /// A block that runs past the end of the day is cut at the day, not drawn into the next.
    @Test func aBlockStopsAtTheEndOfItsDay() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 6, for: 4)])  // Monday 15:00, four hours
        #expect(try placement(1, in: layout).rows == 2)
        #expect(try placement(1, in: layout).day == 0)
    }

    /// A block over a break is drawn over it — the break is the grid's, the session is the
    /// timetable's, and hiding the session would hide a fault in it.
    @Test func aBlockOverABreakIsStillDrawn() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 4)])
        #expect(week.isBreak(4))
        #expect(try placement(1, in: layout).slotOfDay == 4)
    }

    /// Reported, never silently dropped.
    @Test func aBlockOutsideTheWeekIsReportedRatherThanLost() {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 0), block(2, at: 40), block(3, at: -1)])
        #expect(layout.placements.map(\.block.id) == [1])
        #expect(layout.outside == [2, 3])
    }

    @Test func anEmptyWeekIsAnEmptyLayout() {
        let layout = WeekLayout(week: week, blocks: [])
        #expect(layout.placements.isEmpty)
        #expect(layout.outside.isEmpty)
        #expect(layout.neighbour(of: nil, offset: 1) == nil)
        #expect(layout.block(at: CGPoint(x: 0.5, y: 0.5)) == nil)
    }

    /// The pointer, the click and the drag all ask this, so it has to agree with the frames.
    @Test func theBlockUnderAPointIsTheOneDrawnThere() throws {
        let layout = WeekLayout(week: week, blocks: [block(1, at: 0), block(2, at: 0), block(3, at: 9, for: 2)])
        #expect(layout.block(at: CGPoint(x: 0.25, y: 0.5)) == 1, "left half of Monday 09:00")
        #expect(layout.block(at: CGPoint(x: 0.75, y: 0.5)) == 2, "right half")
        #expect(layout.block(at: CGPoint(x: 1.5, y: 2.9)) == 3, "the second row of Tuesday's lab")
        #expect(layout.block(at: CGPoint(x: 1.5, y: 3.1)) == nil, "just below it")
        #expect(layout.block(at: CGPoint(x: 0.5, y: 1.5)) == nil, "an empty slot")
    }

    /// Arrow keys walk the week as it is read: Monday before Tuesday, morning before
    /// afternoon, left lane before right.
    @Test func keyboardOrderIsReadingOrder() {
        let layout = WeekLayout(week: week, blocks: [
            block(5, at: 8), block(3, at: 2), block(1, at: 0), block(2, at: 0),
        ])
        #expect(layout.placements.map(\.block.id) == [1, 2, 3, 5])
        #expect(layout.neighbour(of: 2, offset: 1) == 3)
        #expect(layout.neighbour(of: 3, offset: -1) == 2)
        #expect(layout.neighbour(of: 5, offset: 1) == 5, "stops at the end rather than wrapping")
        #expect(layout.neighbour(of: 1, offset: -1) == 1)
        #expect(layout.neighbour(of: nil, offset: 1) == 1, "forward from nothing starts at the first")
        #expect(layout.neighbour(of: nil, offset: -1) == 5, "back from nothing starts at the last")
    }

    /// What VoiceOver says carries what the eye gets: course, when, where, who, the pin, the
    /// broken rules — and that the block shares its time with another.
    @Test func theSpokenDescriptionCarriesEverythingDrawn() throws {
        let broken = WeekBlock(
            id: 1, start: 9, duration: 2, title: "PH101", details: ["Lecture", "LH-101", "Dr S. Menon"],
            tint: CourseTint(slot: 3), isPinned: true, problems: ["room double booked"]
        )
        let layout = WeekLayout(week: week, blocks: [broken, block(2, at: 9)])
        let spoken = layout.spokenDescription(of: try placement(1, in: layout))
        #expect(spoken == "PH101, Tuesday 10:00 to 12:00, Lecture, LH-101, Dr S. Menon, pinned, "
                + "breaks room double booked, overlaps another session")
    }

    /// The shared specimen holds every case it claims to: a clash, an overlap, a pin, a
    /// dimmed block, all eight tints — and nothing outside the week.
    @Test func theSpecimenHasEveryCaseInIt() {
        let layout = WeekLayout(week: WeekSpecimen.week, blocks: WeekSpecimen.blocks)
        #expect(layout.outside.isEmpty)
        #expect(layout.placements.count == WeekSpecimen.blocks.count)
        let clashBroken = WeekSpecimen.clash.allSatisfy { layout.placement(of: $0)?.block.isBroken == true }
        let overlap = layout.placements.contains { $0.lanes > 1 && !$0.block.isBroken }
        let pinned = WeekSpecimen.blocks.contains { $0.isPinned }
        #expect(clashBroken)
        #expect(overlap, "an overlap that is not a clash")
        #expect(pinned)
        #expect(Set(WeekSpecimen.blocks.map(\.tint)) == Set(CourseTint.all))
        #expect(WeekSpecimen.dimmed.isSubset(of: Set(WeekSpecimen.blocks.map(\.id))))
    }
}

/// Zoom in steps, clamped at both ends.
struct WeekGridZoomTests {
    @Test func zoomSnapsToAStep() {
        #expect(WeekGrid.Zoom(rowHeight: 31.4).rowHeight == 32)
        #expect(WeekGrid.Zoom(rowHeight: 2).rowHeight == 18)
        #expect(WeekGrid.Zoom(rowHeight: 400).rowHeight == 56)
    }

    @Test func zoomStepsAndStopsAtBothEnds() {
        var zoom = WeekGrid.Zoom.standard
        var heights: [CGFloat] = [zoom.rowHeight]
        while zoom.canZoomIn {
            zoom = zoom.zoomedIn
            heights.append(zoom.rowHeight)
        }
        #expect(heights == [26, 32, 40, 48, 56])
        #expect(zoom.zoomedIn == zoom, "zooming past the largest step is a no-op")

        while zoom.canZoomOut { zoom = zoom.zoomedOut }
        #expect(zoom.rowHeight == 18)
        #expect(zoom.zoomedOut == zoom)
    }

    /// The steps are increasing and inside the range D10 set: below 18 pt a one-line block
    /// stops fitting, above 56 pt a day stops fitting on a laptop.
    @Test func theStepsAreOrderedAndInRange() {
        let steps = WeekGrid.Zoom.rowHeights
        #expect(steps == steps.sorted())
        #expect(Set(steps).count == steps.count)
        #expect(steps.first == 18 && steps.last == 56)
        #expect(steps.contains(WeekGrid.Zoom.standard.rowHeight))
    }

    /// Hit-testing through the metrics lands on the same block at every zoom: the layout is
    /// in unit coordinates, so zoom must not move anything relative to the pointer.
    @Test func zoomDoesNotMoveABlockFromUnderThePointer() {
        let layout = WeekLayout(week: WeekSpecimen.week, blocks: WeekSpecimen.blocks)
        for height in WeekGrid.Zoom.rowHeights {
            let metrics = GridMetrics(columnWidth: 140, rowHeight: height)
            for placement in layout.placements {
                let frame = metrics.frame(of: placement)
                let centre = CGPoint(x: frame.midX, y: frame.midY)
                #expect(layout.block(at: metrics.unit(centre)) == placement.block.id,
                        "at \(height) pt the centre of \(placement.block.title) hits something else")
            }
        }
    }
}

/// That changing the selection does not re-evaluate the blocks.
///
/// §2.3 of the plan measured the alternative on a wall-sized grid at 77.6 % late frames.
/// At one subject's week the frame rate cannot tell the two apart, so this counts body
/// evaluations instead — a count can fail where a frame rate would not.
@MainActor
@Suite(.serialized)
struct WeekGridIsolationTests {
    @Observable
    final class Model {
        var selection: WeekBlock.ID?
        var hover: WeekBlock.ID?
        var dimmed: Set<WeekBlock.ID> = []
    }

    struct Harness: View {
        @Bindable var model: Model
        var body: some View {
            WeekGrid(
                week: WeekSpecimen.week,
                blocks: WeekSpecimen.blocks,
                selection: $model.selection,
                dimmed: model.dimmed,
                hover: model.hover,
                presentation: .whole,
                appearance: Appearance()
            )
            .frame(width: 800, height: 400)
        }
    }

    /// A window that is never shown, so SwiftUI has somewhere to run updates.
    ///
    /// Then one update that the blocks do not depend on, before anything is counted. The
    /// first update after a view is mounted re-evaluates the block layer once whatever
    /// changed — measured: one evaluation on the first of five selection changes and none
    /// on the other four, and the same for hover. That is SwiftUI settling, not this grid
    /// reading the selection; the regression this suite exists for costs one evaluation
    /// **per change**, and it is the per-change cost the tests below count.
    private func host(_ model: Model) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = NSHostingView(rootView: Harness(model: model))
        settle(window)
        model.hover = 1
        settle(window)
        model.hover = nil
        settle(window)
        return window
    }

    private func settle(_ window: NSWindow) {
        for _ in 0..<5 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    @Test func changingTheSelectionLeavesTheBlocksAlone() {
        let model = Model()
        let window = host(model)
        let blocks = Evaluations.count(.blocks)
        let surface = Evaluations.count(.surface)

        for id in [1, 4, 6, nil, 8] {
            model.selection = id
            settle(window)
        }

        #expect(Evaluations.count(.surface) > surface,
                "the overlay never redrew, so this test proves nothing about the blocks")
        #expect(Evaluations.count(.blocks) == blocks,
                "selection re-evaluated the block layer \(Evaluations.count(.blocks) - blocks) times")
        withExtendedLifetime(window) {}
    }

    @Test func changingTheHoverLeavesTheBlocksAlone() {
        let model = Model()
        let window = host(model)
        let blocks = Evaluations.count(.blocks)
        let surface = Evaluations.count(.surface)

        for id in [2, 3, nil, 9] {
            model.hover = id
            settle(window)
        }

        #expect(Evaluations.count(.surface) > surface)
        #expect(Evaluations.count(.blocks) == blocks)
        withExtendedLifetime(window) {}
    }

    /// The guard on the guard: something the blocks *do* depend on must re-evaluate them,
    /// or the two tests above would pass on a grid that never updates at all.
    @Test func changingWhatIsDimmedRedrawsTheBlocks() {
        let model = Model()
        let window = host(model)
        let blocks = Evaluations.count(.blocks)

        model.dimmed = [1, 2]
        settle(window)

        #expect(Evaluations.count(.blocks) > blocks)
        withExtendedLifetime(window) {}
    }
}
