import AppKit
import SwiftUI

/// A view in a real window, read and driven the way assistive software reads and drives one.
///
/// `WeekGridAccessibilityTests` explains why the tree has to be asked for. This adds the other
/// half: elements can be **pressed** and keys **typed**, so a test can do what a person with
/// VoiceOver does — find the thing by its name, act on it, and hear what changed — without a
/// pointer, a permission grant or anybody's screen being taken over.
///
/// **Not clicks.** A synthetic double-click on the timetable ends the test process **with status
/// 0** and no summary: a run that stopped halfway and reports success. Reproduced every time,
/// cause not found. `scripts/swift-test.sh` is what would notice another.
@MainActor
final class HostedWindow {
    /// One element of the accessibility tree.
    struct Element {
        let role: String
        let label: String
        let value: String
        let isSelected: Bool
        let isEnabled: Bool
        let node: AnyObject
        let children: [Element]

        /// What VoiceOver would say it is.
        var spoken: String { [label, value].filter { !$0.isEmpty }.joined(separator: ": ") }

        @MainActor @discardableResult func press() -> Bool { node.accessibilityPerformPress?() ?? false }
        @MainActor @discardableResult func increment() -> Bool { node.accessibilityPerformIncrement?() ?? false }
        @MainActor @discardableResult func decrement() -> Bool { node.accessibilityPerformDecrement?() ?? false }
    }

    /// Says it is key without taking the keyboard from whoever is running the tests.
    private final class Window: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    let window: NSWindow

    init(_ view: some View, width: CGFloat, height: CGFloat) {
        let app = NSApplication.shared
        let enhance = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        if app.responds(to: enhance) { app.perform(enhance, with: NSNumber(value: true)) }
        window = Window(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width, height: height))
        window.orderFrontRegardless()
    }

    /// Take it down, and whatever it has open with it.
    ///
    /// Hiding it is not enough. A popover left open keeps its window alive after the test is
    /// over, with a whole screen in it that still draws, and the count of those drawings is
    /// one number for the process.
    func close() {
        for child in window.childWindows ?? [] {
            window.removeChildWindow(child)
            child.close()
        }
        window.contentView = nil
        window.close()
    }

    /// Let the view catch up: layout, tasks, and anything asked of the stub engine.
    ///
    /// Counted in turns of the main thread as well as in seconds, here and in `until`. Other
    /// tests hold that thread for seconds at a time, and time that passes while it is held is
    /// time in which nothing here could have happened.
    func settle(_ seconds: TimeInterval = 0.4) async {
        await until(seconds) { false }
    }

    /// Wait for something to become true, so a slow machine is slow rather than wrong.
    @discardableResult
    func until(_ seconds: TimeInterval = 5, _ isTrue: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        var turns = Int(seconds / 0.02)
        while turns > 0 || Date() < end {
            window.contentView?.layoutSubtreeIfNeeded()
            if isTrue() { return true }
            try? await Task.sleep(for: .milliseconds(20))
            turns -= 1
        }
        return isTrue()
    }

    var elements: [Element] {
        window.contentView.map(Self.elements(in:)) ?? []
    }

    /// Everything in some other view — a popover is a window of its own.
    static func elements(in view: NSView) -> [Element] { flatten(read(view)) }

    func element(_ label: String) -> Element? { elements.first { $0.label == label } }

    /// Everything that would be said, in order.
    var spoken: [String] { elements.map(\.spoken).filter { !$0.isEmpty } }

    func says(_ words: String) -> Bool { spoken.contains { $0.contains(words) } }

    /// A shortcut, offered to the window the way the keyboard offers one.
    @discardableResult
    func shortcut(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return false }
        return window.performKeyEquivalent(with: event)
    }

    /// Type a key at whatever has the focus.
    func type(_ characters: String, code: UInt16) {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) else { continue }
            window.sendEvent(event)
        }
    }

    private static func read(_ node: Any, depth: Int = 0) -> Element {
        let object = node as AnyObject
        let children = depth < 40 ? ((object.accessibilityChildren?() ?? nil) ?? []) : []
        // Asked for by selector: a value is text for one element and a number for the next, and
        // Swift, left to choose an overload, promises text and crashes on the number.
        let asksForValue = Selector(("accessibilityValue"))
        let value = object.responds(to: asksForValue)
            ? object.perform(asksForValue)?.takeUnretainedValue().description ?? "" : ""
        return Element(
            role: (object.accessibilityRole?() ?? nil)?.rawValue ?? "",
            label: (object.accessibilityLabel?() ?? nil) ?? "",
            // The description is what VoiceOver says when there is one: *1 h*, of a stepper at 2.
            value: (object.accessibilityValueDescription?() ?? nil) ?? value,
            isSelected: object.isAccessibilitySelected?() ?? false,
            isEnabled: object.isAccessibilityEnabled?() ?? true,
            node: object,
            children: children.map { read($0, depth: depth + 1) }
        )
    }

    private static func flatten(_ element: Element) -> [Element] {
        [element] + element.children.flatMap(flatten)
    }
}
