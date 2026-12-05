import SwiftUI

/// What a colour is *for*, never what it looks like.
///
/// `TextRole.secondary` rather than `warmGrey`. The names survive a rebrand, they read
/// correctly in both schemes, and — the practical part — they make the accessibility
/// branches expressible in one place instead of at every call site.
public enum TextRole: String, CaseIterable, Sendable {
    case primary, secondary, tertiary
    case onAccent
    case positive, warning, critical, info

    /// The contrast this role promises against any surface it is paired with.
    ///
    /// WCAG 2.1 asks 4.5:1 for body text and 3:1 for large text. Everything here is
    /// declared as body text: a "large text only" role would need every call site to
    /// honour that, and nothing enforces it, so the weaker promise would be a promise
    /// in name only.
    public var minimumContrast: Double { 4.5 }
}

/// The planes content sits on.
///
/// Three values, not three heights. `raised` and `sunken` were named for a z-position
/// they no longer have — with elevation gone from content (3.1c D1), the only thing
/// separating one plane from another is its *value*, and the names now say so.
public enum SurfaceRole: String, CaseIterable, Sendable {
    /// The window itself.
    case base
    /// A pane or bounded object sitting on the window: a sidebar, a rail, a table.
    case panel
    /// A well — a field, or anything the eye should read as set into the surface rather
    /// than laid on top of it.
    case well
    /// The plane under the pointer.
    case hover
    /// The plane under whatever is currently chosen.
    ///
    /// Separate from `well` because they move in different directions. A well is *deeper*
    /// than the surface in both schemes; a selection has to **separate** from it, which
    /// means darker in light and lighter in dark. Drawing a selection with `well` looked
    /// right in light and inverted in dark, where the chosen row came out darker than
    /// everything around it.
    case selection
    /// A filled control — the one surface that is a colour rather than a neutral.
    case accent
    /// The same control under the pointer, and while being pressed. Separate roles rather
    /// than an opacity applied to `accent`, because a translucent control changes its
    /// contrast against whatever is behind it while its label stays put.
    case accentHover
    case accentPressed
}

/// Lines: separators, control outlines, the focus ring.
public enum LineRole: String, CaseIterable, Sendable {
    case border, borderStrong, focusRing
    /// The outline of a control the user must fix before going on.
    ///
    /// Separate from `borderStrong` because a field that failed validation was drawing a
    /// heavier *neutral* outline, which on screen reads as emphasis — the same emphasis
    /// focus uses — rather than as a fault. The message underneath was the only thing
    /// that carried the meaning, and a message is easy to look past.
    ///
    /// The outline is never the *only* signal: the explanation below the field says what
    /// is wrong in words, so nothing here depends on distinguishing red (WCAG 1.4.1).
    case critical

    /// A control's visual boundary must reach 3:1 against what is adjacent (WCAG 2.1
    /// "Non-text Contrast"). A hairline separator between two rows of the same list is
    /// decoration and is exempt — which is exactly why `border` and `borderStrong` are
    /// two roles rather than one with an opacity applied by eye.
    public var minimumContrast: Double? {
        switch self {
        case .border: nil
        case .borderStrong, .focusRing, .critical: 3.0
        }
    }
}

/// Which of eight colours a course wears in a timetable.
///
/// The one place this design system spends colour on *identity* rather than on state, and
/// the reason it is allowed to is that course identity **is** meaning — the second thing a
/// person reads in a block, after when it is. What it may not do is take the register the
/// violation red uses, or make the text in a block harder to read. So each tint is two
/// colours with two different jobs:
///
/// - a **fill**, low in chroma, that every promised text role stays legible on;
/// - an **edge**, saturated, that carries the hue at full strength in a bar down the
///   block's leading side.
///
/// The slot comes from the engine, which colours courses so that two sharing a week never
/// share a slot while eight colours allow it (`tessera/export/grid.py`, `TINT_SLOTS`). Out of
/// range wraps rather than traps: a newer engine with more slots should draw repeated colours
/// in an older client, not crash it. A test reads `TINT_SLOTS` from the engine's source and
/// fails if the two counts part.
///
/// **Nothing depends on telling two tints apart.** A block always carries its course code
/// in text, so a repeated colour — which a week of thirteen courses must have — costs a
/// glance and loses nothing (WCAG 1.4.1).
public struct CourseTint: Hashable, Sendable {
    public static let count = 8

    public let slot: Int

    public init(slot: Int) {
        self.slot = ((slot % Self.count) + Self.count) % Self.count
    }

    public static var all: [CourseTint] { (0..<count).map(CourseTint.init(slot:)) }

    /// The text a block draws on its fill: the course code, the details beneath it, and
    /// the names of the rules it breaks. Each is promised at `TextRole.minimumContrast`.
    public static let promisedText: [TextRole] = [.primary, .secondary, .critical]

    /// The edge against the fill it sits on. WCAG's 3:1 for a graphical object, though the
    /// edge is never the only signal — it is held to it so the bar reads as a colour and
    /// not as a smudge.
    public static let edgeContrast = 3.0
}
