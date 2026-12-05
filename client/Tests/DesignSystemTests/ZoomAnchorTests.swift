import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

/// That zooming leaves the part of the week being looked at where it was.
struct ZoomAnchorTests {
    @Test func theTopRowStaysAtTheTop() {
        // Scrolled three and a half rows down at 40 pt; at 26 pt the same slot is 91 pt down.
        let anchor = ZoomAnchor.top(scrolled: 140, rowHeight: 40)
        #expect(anchor.slot == 3.5)
        #expect(anchor.scrolled(rowHeight: 26, contentHeight: 26 * 20, viewport: 300, header: 28) == 91)
    }

    @Test func theSlotUnderThePointerStaysUnderIt() {
        // The pointer is 200 pt into the week, which is 120 pt below the header while
        // scrolled by 80. After zooming to 56 pt rows that slot is 280 pt in, so the week
        // has to scroll 160 for it to be 120 pt below the header again.
        let anchor = ZoomAnchor.pointer(at: 200, scrolled: 80, rowHeight: 40)
        #expect(anchor.slot == 5)
        #expect(anchor.depth == 120)
        #expect(anchor.scrolled(rowHeight: 56, contentHeight: 56 * 20, viewport: 400, header: 28) == 160)
    }

    @Test func theAnchorNeverScrollsPastTheEnds() {
        // Near the bottom, zooming out: there is no document below the last row.
        let low = ZoomAnchor.top(scrolled: 900, rowHeight: 56)
        #expect(low.scrolled(rowHeight: 18, contentHeight: 18 * 20, viewport: 300, header: 28) == 88)
        // Zooming out under a pointer at rest would want a negative offset: the slot 100 pt
        // down at 56 pt rows is 32 pt down at 18, and cannot be pulled back down to 100.
        let high = ZoomAnchor.pointer(at: 100, scrolled: 0, rowHeight: 56)
        #expect(high.scrolled(rowHeight: 18, contentHeight: 18 * 20, viewport: 300, header: 28) == 0)
    }

    @Test func aWeekThatFitsHasNothingToScroll() {
        let anchor = ZoomAnchor.top(scrolled: 0, rowHeight: 18)
        #expect(anchor.unitPoint(rowHeight: 18, contentHeight: 180, viewport: 600, header: 28) == nil)
    }

    /// The conversion `scrollTo` needs, checked by turning it back into an offset.
    @Test func theUnitPointLandsOnTheOffset() throws {
        let anchor = ZoomAnchor.pointer(at: 300, scrolled: 120, rowHeight: 32)
        let contentHeight: CGFloat = 48 * 20
        let unit = try #require(anchor.unitPoint(rowHeight: 48, contentHeight: contentHeight, viewport: 360, header: 28))
        let landed = 28 + unit * (contentHeight - 360)
        #expect(abs(landed - anchor.scrolled(rowHeight: 48, contentHeight: contentHeight, viewport: 360, header: 28)) < 0.001)
    }
}

/// The same promise, through a real scroll view: the arithmetic above is only half of it,
/// and the half that can be wired up wrong is the other one.
@MainActor
@Suite(.serialized)
struct WeekGridZoomAnchorTests {
    @Observable
    final class Model {
        var zoom = WeekGrid.Zoom(rowHeight: 56)
    }

    struct Harness: View {
        @Bindable var model: Model
        var body: some View {
            WeekGrid(
                week: WeekSpecimen.week,
                blocks: WeekSpecimen.blocks,
                zoom: $model.zoom,
                appearance: Appearance()
            )
            .frame(width: 600, height: 200)
        }
    }

    private func settle(_ window: NSWindow) {
        for _ in 0..<8 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView { return found }
        for child in view.subviews {
            if let found = scrollView(in: child) { return found }
        }
        return nil
    }

    /// Three rows down at 56 pt, then zoomed from the keyboard to 32 pt: the row that was at
    /// the top must still be at the top, 96 pt down.
    ///
    /// The three wrong answers are all different numbers, which is what makes this a guard:
    /// keeping the offset in points clamps to 116, anchoring to the top of the document gives
    /// 0, and anchoring to the wrong slot gives anything else.
    @Test func aKeyboardZoomKeepsTheTopRow() throws {
        let model = Model()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 200),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = NSHostingView(rootView: Harness(model: model))
        settle(window)

        let scroller = try #require(scrollView(in: window.contentView!), "no NSScrollView under the grid")
        scroller.contentView.scroll(to: NSPoint(x: 0, y: 3 * 56))
        scroller.reflectScrolledClipView(scroller.contentView)
        settle(window)
        #expect(abs(scroller.contentView.bounds.origin.y - 168) < 1, "the setup did not scroll")

        model.zoom = WeekGrid.Zoom(rowHeight: 32)
        settle(window)

        let landed = scroller.contentView.bounds.origin.y
        #expect(abs(landed - 96) < 1, "zooming to 32 pt left the week scrolled to \(landed), not 96")
        withExtendedLifetime(window) {}
    }
}
