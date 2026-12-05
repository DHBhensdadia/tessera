import Foundation

/// How different two colours look — to typical vision, and to the two common forms of
/// colour blindness — as arithmetic.
///
/// `Colour.contrast(with:)` answers *can this be read*. It cannot answer *can these two be
/// told apart*: two hues of identical luminance have a contrast of 1:1 and are perfectly
/// distinct to most people. Course colours need the second question answered, and answered
/// for the one man in twelve whose eyes merge red and green, so this sits beside the
/// contrast code and is the same kind of code — plain numbers, runnable on a runner with no
/// display.
///
/// ## The method, and why each piece
///
/// - **OKLab** for distance. Euclidean distance in OKLab tracks perceived difference far
///   better than distance in sRGB, where the same numeric step is a large change in blue
///   and an invisible one in green. Distances are reported ×100, so the thresholds are
///   readable as whole numbers.
/// - **Machado, Oliveira & Fernandes (2009)**, severity 1.0, applied in linear RGB, to
///   simulate deuteranopia and protanopia. The thresholds below are calibrated to this
///   model, so the model is part of the standard rather than an implementation detail —
///   swapping in another simulation moves borderline pairs.
/// - **ΔE ≥ 8 under both simulations and ≥ 15 for typical vision** — the thresholds the
///   data-visualisation method uses for categorical colour, which transfer because the
///   question is the same one: can a reader tell series A from series B.
///
/// Tritanopia is not checked. It affects roughly one person in ten thousand, against one in
/// twelve men for the red–green forms, and a palette that also separated under it would
/// have to give up something the other three checks need.
public enum ColourVision: String, CaseIterable, Sendable {
    case typical
    case deuteranopia
    case protanopia

    /// The separation a pair of identity colours must keep under this kind of vision.
    public var minimumDifference: Double {
        switch self {
        case .typical: 15
        case .deuteranopia, .protanopia: 8
        }
    }

    /// The colour as this kind of vision perceives it, as linear-light RGB.
    func perceive(_ colour: Colour) -> (red: Double, green: Double, blue: Double) {
        let linear = colour.linear
        guard let matrix else { return linear }
        func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
        return (
            clamp(matrix[0][0] * linear.red + matrix[0][1] * linear.green + matrix[0][2] * linear.blue),
            clamp(matrix[1][0] * linear.red + matrix[1][1] * linear.green + matrix[1][2] * linear.blue),
            clamp(matrix[2][0] * linear.red + matrix[2][1] * linear.green + matrix[2][2] * linear.blue)
        )
    }

    /// Machado et al. (2009), Table 1, severity 1.0. Each row sums to 1, which is what
    /// keeps a neutral grey grey — a property a test asserts, because a mistyped digit
    /// here would tint every simulated colour and still produce plausible distances.
    var matrix: [[Double]]? {
        switch self {
        case .typical:
            nil
        case .protanopia:
            [[0.152286, 1.052583, -0.204868],
             [0.114503, 0.786281, 0.099216],
             [-0.003882, -0.048116, 1.051998]]
        case .deuteranopia:
            [[0.367322, 0.860646, -0.227968],
             [0.280085, 0.672501, 0.047413],
             [-0.011820, 0.042940, 0.968881]]
        }
    }
}

/// A colour in Björn Ottosson's OKLab: lightness, and two opponent axes — `a` from green to
/// red, `b` from blue to yellow.
public struct OKLab: Equatable, Sendable {
    public let lightness: Double
    public let a: Double
    public let b: Double

    /// From linear-light sRGB, using the published matrices.
    init(linear red: Double, _ green: Double, _ blue: Double) {
        let l = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let m = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let s = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    }

    /// How saturated: the distance from the neutral axis. OKLCH's `C`.
    public var chroma: Double { (a * a + b * b).squareRoot() }

    /// Euclidean distance, ×100.
    public func distance(to other: OKLab) -> Double {
        let dl = lightness - other.lightness
        let da = a - other.a
        let db = b - other.b
        return 100 * (dl * dl + da * da + db * db).squareRoot()
    }
}

extension Colour {
    /// The channels with the sRGB transfer function removed.
    ///
    /// The exact sRGB threshold, `0.04045`, rather than the `0.03928` WCAG's luminance
    /// formula inherited from an early draft of the standard. The two differ by less than a
    /// unit in the last place of an 8-bit channel; the luminance code keeps WCAG's so that
    /// its ratios match every contrast checker, and this keeps the standard's so that its
    /// distances match every OKLab implementation.
    var linear: (red: Double, green: Double, blue: Double) {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return (linear(red), linear(green), linear(blue))
    }

    /// This colour in OKLab, as seen with the given kind of vision.
    public func oklab(seenWith vision: ColourVision = .typical) -> OKLab {
        let seen = vision.perceive(self)
        return OKLab(linear: seen.red, seen.green, seen.blue)
    }

    /// How far apart two colours look, as OKLab ΔE ×100. Order does not matter.
    public func difference(from other: Colour, seenWith vision: ColourVision = .typical) -> Double {
        oklab(seenWith: vision).distance(to: other.oklab(seenWith: vision))
    }
}

extension Appearance {
    /// The two course edges that look most alike under this kind of vision, and how far
    /// apart they are.
    ///
    /// **Every pair, not neighbouring slots.** A chart can order its series so that only
    /// adjacent ones need to differ; a timetable cannot, because any two courses can share a
    /// week, and any two that do are drawn side by side in a clash or one above the other on
    /// a day. So the worst pair over all twenty-eight is the number that matters.
    public func closestCourseEdges(seenWith vision: ColourVision) -> (CourseTint, CourseTint, difference: Double) {
        var closest = (CourseTint(slot: 0), CourseTint(slot: 1), difference: Double.infinity)
        for first in CourseTint.all {
            for second in CourseTint.all where second.slot > first.slot {
                let difference = edge(first).difference(from: edge(second), seenWith: vision)
                if difference < closest.difference { closest = (first, second, difference) }
            }
        }
        return closest
    }
}
