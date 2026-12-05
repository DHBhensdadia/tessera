import CoreGraphics

/// Which part of the week a zoom leaves where it was.
///
/// Zoom changes row height, so every row below the top moves. Left alone, a scroll view keeps
/// its offset in *points*, and a person zooming in on Thursday afternoon is taken to Tuesday
/// morning — the most common way grid zoom is got wrong, and why D10 names an anchor at all.
///
/// Two anchors, chosen by what started the zoom:
///
/// - **the pointer** — a pinch, or anything else with a location: the slot under it stays
///   under it;
/// - **the top of the visible week** — the keyboard and the toolbar, which have no location:
///   the row at the top stays at the top.
///
/// Pure arithmetic in one coordinate system, so it is a test rather than a screenshot.
/// *Scrolled* is how far the document has moved: zero at rest, when the first row sits just
/// below the pinned day header. *Depth* is a distance below that header, in the viewport.
public struct ZoomAnchor: Equatable, Sendable {
    /// The slot that must not move, fractional: 2.5 is halfway down the third row.
    public let slot: CGFloat
    /// Where it sits below the pinned header, in points. Zero for the top of the week.
    public let depth: CGFloat

    public init(slot: CGFloat, depth: CGFloat) {
        self.slot = slot
        self.depth = depth
    }

    /// The row at the top of what is visible stays at the top.
    public static func top(scrolled: CGFloat, rowHeight: CGFloat) -> ZoomAnchor {
        ZoomAnchor(slot: max(scrolled, 0) / max(rowHeight, 1), depth: 0)
    }

    /// The slot under the pointer stays under it.
    ///
    /// - Parameter pointer: the pointer's height in the *week's* coordinates — its distance
    ///   from the first row's top edge, which is what a gesture on the grid reports.
    public static func pointer(at pointer: CGFloat, scrolled: CGFloat, rowHeight: CGFloat) -> ZoomAnchor {
        ZoomAnchor(slot: max(pointer, 0) / max(rowHeight, 1), depth: pointer - max(scrolled, 0))
    }

    /// How far to scroll at the new row height, clamped to what the document allows.
    ///
    /// A zoom out near the bottom of the week cannot keep the anchor still — there is no
    /// document below the last row to scroll into — so it is held as close as the ends allow
    /// rather than scrolled past them.
    public func scrolled(rowHeight: CGFloat, contentHeight: CGFloat, viewport: CGFloat, header: CGFloat) -> CGFloat {
        let furthest = max(0, header + contentHeight - viewport)
        return min(max(slot * rowHeight - depth, 0), furthest)
    }

    /// The same offset as the `UnitPoint.y` that `ScrollViewProxy.scrollTo` takes against the
    /// whole week, or nil when the week fits and there is nothing to scroll.
    ///
    /// `scrollTo(id, anchor: a)` lines up the point `a` of the target with the point `a` of
    /// the visible rectangle. With the week's content as the target, starting `header` points
    /// into the document, that is `scrolled = header + a × (contentHeight − viewport)` —
    /// solved for `a`. One target for every offset, rather than a marker per row, so the
    /// anchor holds to the point and not merely to the row.
    public func unitPoint(rowHeight: CGFloat, contentHeight: CGFloat, viewport: CGFloat, header: CGFloat) -> CGFloat? {
        let travel = contentHeight - viewport
        guard header + travel > 0, travel != 0 else { return nil }
        let target = scrolled(rowHeight: rowHeight, contentHeight: contentHeight, viewport: viewport, header: header)
        return (target - header) / travel
    }
}
