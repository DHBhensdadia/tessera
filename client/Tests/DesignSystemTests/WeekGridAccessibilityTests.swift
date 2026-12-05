import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

/// What VoiceOver is offered, read from the accessibility tree AppKit actually builds.
///
/// The label is tested elsewhere as a string. This reads the **tree**: the elements a screen
/// reader walks, from a grid hosted in a real window. It catches what a string test cannot —
/// a block announced twice because the drawn block and the surface's element are both exposed,
/// a block missing because an element was hidden or merged into its container, the selection
/// marked on the wrong element, or a dimmed block that sounds like every other. It does not
/// prove how the speech sounds.
///
/// **SwiftUI builds no tree until an assistive client asks for one.** Hosted in a test, the
/// hosting view reports no children at all. Setting the application's enhanced-user-interface
/// attribute is what VoiceOver and Accessibility Inspector do on attaching, and with it set the
/// tree appears. The nodes are SwiftUI's own private class, which answers the accessibility
/// selectors without being typed as conforming, so they are read through `AnyObject`.
@MainActor
struct WeekGridAccessibilityTests {
    struct Element {
        let role: String
        let label: String
        let isSelected: Bool
        let children: [Element]
    }

    private static func read(_ node: Any, depth: Int = 0) -> Element {
        let object = node as AnyObject
        let children = depth < 12 ? ((object.accessibilityChildren?() ?? nil) ?? []) : []
        return Element(
            role: (object.accessibilityRole?() ?? nil)?.rawValue ?? "",
            label: (object.accessibilityLabel?() ?? nil) ?? "",
            isSelected: object.isAccessibilitySelected?() ?? false,
            children: children.map { read($0, depth: depth + 1) }
        )
    }

    private static func flatten(_ element: Element) -> [Element] {
        [element] + element.children.flatMap(flatten)
    }

    /// The grid as VoiceOver finds it, in a window large enough that nothing scrolls.
    private func tree(selection: WeekBlock.ID? = nil, dimmed: Set<WeekBlock.ID> = []) -> [Element] {
        let app = NSApplication.shared
        let enhance = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        if app.responds(to: enhance) { app.perform(enhance, with: NSNumber(value: true)) }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = NSHostingView(rootView:
            WeekGrid(
                week: WeekSpecimen.week,
                blocks: WeekSpecimen.blocks,
                selection: .constant(selection),
                zoom: .constant(.standard),
                dimmed: dimmed,
                presentation: .whole,
                appearance: Appearance()
            )
            .frame(width: 900, height: 700)
        )
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<12 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        return Self.flatten(Self.read(window.contentView!))
    }

    private var layout: WeekLayout { WeekLayout(week: WeekSpecimen.week, blocks: WeekSpecimen.blocks) }

    @Test func everyBlockIsOneButtonInsideTheWeekInReadingOrder() throws {
        let found = tree()
        let week = try #require(found.first { $0.label == "Timetable week" }, "no element named the week: \(found.map(\.label))")
        let expected = layout.placements.map { layout.spokenDescription(of: $0) }

        #expect(week.children.map(\.label) == expected)
        #expect(week.children.allSatisfy { $0.role == NSAccessibility.Role.button.rawValue })
        // Course codes on their own anywhere in the tree would mean the drawn blocks leaked in
        // beside the surface's elements: every session read twice, the second time in less.
        let codes = Set(WeekSpecimen.blocks.map(\.title))
        let bare = found.filter { codes.contains($0.label) }.map(\.label)
        #expect(bare.isEmpty, "drawn blocks are exposed as well: \(bare)")
    }

    @Test func theSelectedBlockAndOnlyItIsMarkedSelected() throws {
        let target = try #require(WeekSpecimen.blocks.dropFirst(3).first)
        let placement = try #require(layout.placements.first { $0.block.id == target.id })
        let selected = tree(selection: target.id).filter(\.isSelected).map(\.label)
        #expect(selected == [layout.spokenDescription(of: placement)])
    }

    @Test func aDimmedBlockSaysTheFilterPassedItBy() throws {
        let target = try #require(WeekSpecimen.blocks.first)
        let found = tree(dimmed: [target.id])
        let placement = try #require(layout.placements.first { $0.block.id == target.id })
        let spoken = layout.spokenDescription(of: placement)
        #expect(found.contains { $0.label == spoken + ", does not match the filter" })
        let others = found.filter { $0.role == NSAccessibility.Role.button.rawValue && $0.label.hasSuffix("does not match the filter") }
        #expect(others.count == 1, "\(others.count) blocks say they are dimmed; one is")
    }
}
