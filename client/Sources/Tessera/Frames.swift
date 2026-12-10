import AppKit
import DesignSystem
import QuartzCore
import SwiftUI

/// `--frames <verbs>` — drive the timetable in a real window and report its frame intervals.
///
///     Tessera --open dept.tessera --screen timetables --frames scroll,zoom,select,subject
///
/// In the family of `--render`, `--capture` and `--screen`, and for the same reason: the
/// alternative is a claim. Nothing in this project had measured a frame rate before 5.1, and
/// NFR-5 is a frame rate.
///
/// **What it measures.** Intervals between the display-link callbacks the main thread manages
/// to service, from `NSView.displayLink(target:selector:)` — the macOS 14 replacement for
/// `CVDisplayLink`, bound to the display the window is actually on. A main thread busy for
/// 30 ms at 60 Hz misses a refresh, and the next interval reads 33 ms. That is a faithful
/// measure of layout and commit cost, which is what SwiftUI grid work is, and blind to a stall
/// that is only on the GPU. It needs no Instruments, no entitlement and no Screen Recording
/// grant.
///
/// **What drives it** is synthetic: one scroll step, zoom step, selection or subject change per
/// frame, every frame. That is harsher than a person — nobody changes subject sixty times a
/// second — and it is still not a person with a trackpad. The output says so in its header.
///
/// **What this machine cannot show** is above its own refresh rate. On a 60 Hz display p50 is
/// 16.67 ms because that is the period, not because that is the ceiling of the work; NFR-5's
/// 120 fps target needs a ProMotion display, and this command is the whole procedure there.
@MainActor
enum Frames {
    enum Verb: String, CaseIterable {
        case scroll, zoom, select, subject
        /// Select three blocks a second rather than sixty. `select` is harsher on the grid and,
        /// because a selection must rest before it is asked about, never fills the panel; this
        /// is the pace at which it fills every time.
        case browse
    }

    /// The verbs asked for, or nil when the flag is absent.
    static var requested: [Verb]? { requested(in: CommandLine.arguments) }

    static func requested(in arguments: [String]) -> [Verb]? {
        guard let index = arguments.firstIndex(of: "--frames") else { return nil }
        let spelled = index + 1 < arguments.count ? arguments[index + 1] : "all"
        if spelled == "all" || spelled.hasPrefix("--") { return Verb.allCases }
        let verbs = spelled.split(separator: ",").compactMap { Verb(rawValue: String($0)) }
        return verbs.isEmpty ? nil : verbs
    }

    /// `--inspect`: run the verbs with the inspector open on a block.
    ///
    /// Its own flag rather than a verb because it is not a thing to do but a state to do the
    /// others in — and the one NFR-5 could be lost to, since every selection change now fills
    /// a panel as well as drawing a ring.
    static var inspects: Bool { requested != nil && CommandLine.arguments.contains("--inspect") }

    /// How many intervals each verb is measured over, after the first ten are discarded.
    static let frames = 600

    /// The view the display link is attached to, registered by `FramesHost`.
    fileprivate static weak var host: NSView?

    static func run(
        _ verbs: [Verb],
        store: TimetableStore,
        inspector: SessionInspector?,
        selection: Binding<WeekBlock.ID?>,
        zoom: Binding<WeekGrid.Zoom>,
        isInspecting: Binding<Bool>
    ) async {
        // An application nobody is looking at is slowed down, and on a machine left alone to
        // measure nobody is. What is being measured is this application, not the nap.
        let awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "measuring frames"
        )
        defer { ProcessInfo.processInfo.endActivity(awake) }

        // Put back at the end: whether the panel is open is remembered, and a measurement is
        // not somebody opening it.
        let wasInspecting = isInspecting.wrappedValue
        isInspecting.wrappedValue = inspector != nil
        // Let the window settle: the first frames after a screen appears are layout, not the
        // verb being measured.
        try? await Task.sleep(for: .seconds(1))
        guard let host, let window = host.window else {
            say("frames: the timetable is not in a window")
            NSApplication.shared.terminate(nil)
            return
        }
        window.setContentSize(NSSize(width: 1_280, height: 800))
        try? await Task.sleep(for: .milliseconds(500))

        let screen = window.screen
        let hertz = screen?.maximumFramesPerSecond ?? 0
        say("frames: \(window.frame.width)×\(window.frame.height) window on a \(hertz) Hz display, "
            + "\(store.pivot.rawValue) pivot, \(store.subjects.count) subjects, "
            + "\(store.blocks.count) blocks in \(store.current?.name ?? "—")")
        if inspector != nil { say("frames: with the inspector open on a block") }
        say("frames: main-thread service intervals under a synthetic drive, one change per frame")
        say(String(format: "%-8@ %7@ %8@ %8@ %8@ %8@ %6@", "verb" as NSString, "frames" as NSString,
                   "fps" as NSString, "p50" as NSString, "p99" as NSString, "worst" as NSString, "late" as NSString))

        for verb in verbs {
            if let inspector {
                // Filled in before the clock starts, so scroll and zoom are measured beside a
                // full panel; `select` then empties and refills it on every frame.
                selection.wrappedValue = store.blocks.first?.id
                await settled(inspector, on: selection.wrappedValue)
            }
            let drive = driver(for: verb, store: store, selection: selection, zoom: zoom, window: window)
            let intervals = await measure(on: host, drive: drive)
            say(report(verb.rawValue, intervals))
            zoom.wrappedValue = .standard
            selection.wrappedValue = nil
            try? await Task.sleep(for: .milliseconds(300))
        }

        // A pivot is a request, not a frame: it is timed as a round trip, decode and redraw.
        for pivot in [TimetableStore.Pivot.instructor, .room, .group] {
            let clock = ContinuousClock()
            let started = clock.now
            await store.select(pivot)
            try? await Task.sleep(for: .zero)
            let elapsed = clock.now - started
            say(String(format: "pivot    %@ in %.1f ms (%d subjects)", pivot.rawValue as NSString,
                       elapsed / .milliseconds(1), store.subjects.count))
        }

        if let inspector { await latencies(store: store, inspector: inspector) }
        isInspecting.wrappedValue = wasInspecting
        NSApplication.shared.terminate(nil)
    }

    /// Until the panel shows this session, or five seconds have passed.
    private static func settled(_ inspector: SessionInspector, on session: WeekBlock.ID?) async {
        for _ in 0..<100 {
            if inspector.inspection?.session.id == session { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// Ten inspections and ten refreshes, round trip and decode: what a person waits for after
    /// selecting a block, and after editing one.
    private static func latencies(store: TimetableStore, inspector: SessionInspector) async {
        let clock = ContinuousClock()
        var read: [Double] = []
        var refreshed: [Double] = []
        for block in store.blocks.prefix(10) {
            // Let go first, so each is an answer rather than the one already held.
            await inspector.inspect(nil)
            let started = clock.now
            await inspector.inspect(block.id)
            read.append((clock.now - started) / .milliseconds(1) - SessionInspector.settling / .milliseconds(1))
        }
        for _ in 0..<10 {
            let started = clock.now
            async let grid: Void = store.refresh()
            async let panel: Void = inspector.reread()
            _ = await (grid, panel)
            refreshed.append((clock.now - started) / .milliseconds(1))
        }
        for (name, times) in [("inspect", read), ("refresh", refreshed)] where !times.isEmpty {
            let sorted = times.sorted()
            say(String(format: "%-8@ median %.0f ms, worst %.0f ms (of %d)", name as NSString,
                       sorted[sorted.count / 2], sorted.last ?? 0, sorted.count))
        }
    }

    /// What changes on each frame.
    private static func driver(
        for verb: Verb,
        store: TimetableStore,
        selection: Binding<WeekBlock.ID?>,
        zoom: Binding<WeekGrid.Zoom>,
        window: NSWindow
    ) -> (Int) -> Void {
        switch verb {
        case .scroll:
            // At the largest zoom, so the week is taller than the window and there is
            // somewhere to scroll; the scroll view is found rather than reached through
            // SwiftUI, because `NSClipView.scroll(to:)` is the path AppKit scrolls by.
            zoom.wrappedValue = WeekGrid.Zoom(rowHeight: WeekGrid.Zoom.rowHeights.last ?? 56)
            var direction: CGFloat = 1
            return { _ in
                guard let scroller = tallestScrollView(in: window.contentView) else { return }
                let clip = scroller.contentView
                let furthest = max(0, (scroller.documentView?.frame.height ?? 0) - clip.bounds.height)
                var y = clip.bounds.origin.y + 12 * direction
                if y >= furthest || y <= 0 { direction.negate(); y = min(max(y, 0), furthest) }
                clip.scroll(to: NSPoint(x: 0, y: y))
                scroller.reflectScrolledClipView(clip)
            }
        case .zoom:
            var direction = 1
            return { _ in
                let current = zoom.wrappedValue
                if direction > 0 && !current.canZoomIn { direction = -1 }
                if direction < 0 && !current.canZoomOut { direction = 1 }
                zoom.wrappedValue = direction > 0 ? current.zoomedIn : current.zoomedOut
            }
        case .select:
            return { frame in
                let ids = store.blocks.map(\.id)
                guard !ids.isEmpty else { return }
                selection.wrappedValue = ids[frame % ids.count]
            }
        case .browse:
            return { frame in
                let ids = store.blocks.map(\.id)
                guard !ids.isEmpty, frame.isMultiple(of: 20) else { return }
                selection.wrappedValue = ids[(frame / 20) % ids.count]
            }
        case .subject:
            let taught = store.subjects.filter { $0.blocks > 0 }.map(\.id)
            return { frame in
                guard !taught.isEmpty else { return }
                store.select(subject: taught[frame % taught.count])
            }
        }
    }

    private static func measure(on view: NSView, drive: @escaping (Int) -> Void) async -> [Double] {
        await withCheckedContinuation { continuation in
            let recorder = Recorder(target: frames + 10, drive: drive) { continuation.resume(returning: $0) }
            let link = view.displayLink(target: recorder, selector: #selector(Recorder.tick(_:)))
            recorder.link = link
            link.add(to: .main, forMode: .common)
        }
    }

    /// Frames, fps, percentiles and late intervals — *late* meaning longer than one and a half
    /// times the shortest interval observed, which on a steady display is one missed refresh.
    static func report(_ name: String, _ intervals: [Double]) -> String {
        guard let shortest = intervals.min(), !intervals.isEmpty else { return "\(name): no frames" }
        let sorted = intervals.sorted()
        func percentile(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let late = intervals.filter { $0 > shortest * 1.5 }.count
        let fps = Double(intervals.count) / (intervals.reduce(0, +) / 1_000)
        return String(format: "%-8@ %7d %8.1f %6.2fms %6.2fms %6.2fms %5.1f%%",
                      name as NSString, intervals.count, fps, percentile(0.5), percentile(0.99),
                      sorted.last ?? 0, Double(late) / Double(intervals.count) * 100)
    }

    private static func tallestScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroller = view as? NSScrollView { found.append(scroller) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    private static func say(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }
}

/// Collects display-link timestamps and drives one change per callback.
@MainActor
private final class Recorder: NSObject {
    let target: Int
    let drive: (Int) -> Void
    let finish: ([Double]) -> Void
    var link: CADisplayLink?
    private var stamps: [CFTimeInterval] = []

    init(target: Int, drive: @escaping (Int) -> Void, finish: @escaping ([Double]) -> Void) {
        self.target = target
        self.drive = drive
        self.finish = finish
    }

    @objc func tick(_ link: CADisplayLink) {
        stamps.append(link.timestamp)
        if stamps.count > target {
            link.invalidate()
            self.link = nil
            // The first ten are the drive starting up, and are discarded.
            let intervals = zip(stamps.dropFirst(), stamps).map { ($0 - $1) * 1_000 }
            finish(Array(intervals.dropFirst(10)))
            return
        }
        drive(stamps.count)
    }
}

/// Registers the view the timetable is drawn in, so `--frames` has a window to measure.
///
/// Costs one empty `NSView` in a normal run; it only records anything when the flag is given.
struct FramesHost: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        if Frames.requested != nil { Frames.host = view }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
