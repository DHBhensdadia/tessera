import Foundation
import Testing

@testable import DesignSystem

/// Course colour, checked rather than judged.
///
/// Clause 8 of phase 5.1's exit test: every course tint carries its text at 4.5:1 in both
/// schemes; identity colours stay apart under deuteranopia and protanopia; and nothing is
/// told by colour alone. The first two are here. The third is structural — a block always
/// draws its course code as text — and is asserted where blocks are built.
struct CourseTintTests {
    @Test(arguments: Appearance.colourRelevant)
    func everyPromisedTextIsLegibleOnEveryFill(_ appearance: Appearance) {
        for tint in CourseTint.all {
            for role in CourseTint.promisedText {
                let ratio = appearance.colour(role).contrast(with: appearance.fill(tint))
                #expect(
                    ratio >= role.minimumContrast,
                    """
                    \(role.rawValue) on course fill \(tint.slot) is \(String(format: "%.2f", ratio)):1 \
                    in \(appearance.scheme.rawValue)\(appearance.increaseContrast ? " with increased contrast" : "")
                    """
                )
            }
        }
    }

    @Test(arguments: Appearance.colourRelevant)
    func everyEdgeStandsOffItsFillAndTheWindow(_ appearance: Appearance) {
        for tint in CourseTint.all {
            let edge = appearance.edge(tint)
            let onFill = edge.contrast(with: appearance.fill(tint))
            let onWindow = edge.contrast(with: appearance.colour(SurfaceRole.base))
            #expect(onFill >= CourseTint.edgeContrast,
                    "edge \(tint.slot) is \(onFill):1 on its fill in \(appearance.scheme.rawValue)")
            #expect(onWindow >= CourseTint.edgeContrast,
                    "edge \(tint.slot) is \(onWindow):1 on the window in \(appearance.scheme.rawValue)")
        }
    }

    /// Every pair, under every kind of vision checked. See `closestCourseEdges` for why it
    /// is every pair rather than neighbouring slots.
    @Test(arguments: Appearance.Scheme.allCases, ColourVision.allCases)
    func everyPairOfEdgesStaysApart(_ scheme: Appearance.Scheme, _ vision: ColourVision) {
        let closest = Appearance(scheme: scheme).closestCourseEdges(seenWith: vision)
        #expect(
            closest.difference >= vision.minimumDifference,
            """
            course edges \(closest.0.slot) and \(closest.1.slot) are ΔE \
            \(String(format: "%.1f", closest.difference)) apart under \(vision.rawValue) in \
            \(scheme.rawValue), below \(vision.minimumDifference)
            """
        )
    }

    /// The violation red stays the loudest red on the screen: no course edge is within reach
    /// of it, so a course never looks like a fault.
    @Test(arguments: Appearance.Scheme.allCases)
    func noCourseLooksLikeAViolation(_ scheme: Appearance.Scheme) {
        let appearance = Appearance(scheme: scheme)
        let critical = appearance.colour(LineRole.critical)
        for tint in CourseTint.all {
            let difference = appearance.edge(tint).difference(from: critical)
            #expect(difference >= ColourVision.typical.minimumDifference,
                    "edge \(tint.slot) is ΔE \(difference) from the critical red in \(scheme.rawValue)")
        }
    }

    /// A fill is quiet: low chroma, so the text and the edge carry the block rather than the
    /// background. Saturated fills are what charts use and what this palette refuses.
    @Test(arguments: Appearance.Scheme.allCases)
    func fillsAreQuietAndEdgesAreNot(_ scheme: Appearance.Scheme) {
        let appearance = Appearance(scheme: scheme)
        for tint in CourseTint.all {
            let fill = appearance.fill(tint).oklab().chroma
            let edge = appearance.edge(tint).oklab().chroma
            #expect(fill <= 0.04, "fill \(tint.slot) has chroma \(fill) in \(scheme.rawValue)")
            // The search's floor was 0.08; rounding to 8-bit channels costs up to 0.0005.
            #expect(edge >= 0.079, "edge \(tint.slot) has chroma \(edge) in \(scheme.rawValue) — it reads as grey")
        }
    }

    /// A course is the same colour family in light and dark, so switching scheme does not
    /// repaint the timetable into a different set of identities.
    @Test func aCourseKeepsItsHueAcrossSchemes() {
        let light = Appearance(scheme: .light)
        let dark = Appearance(scheme: .dark)
        for tint in CourseTint.all {
            let a = light.edge(tint).oklab()
            let b = dark.edge(tint).oklab()
            let difference = abs(atan2(a.b, a.a) - atan2(b.b, b.a)) * 180 / .pi
            #expect(min(difference, 360 - difference) <= 8, "edge \(tint.slot) changes hue by \(difference)° between schemes")
        }
    }

    @Test func thereAreAsManyColoursAsSlots() {
        #expect(Palette.lightCourseFills.count == CourseTint.count)
        #expect(Palette.lightCourseEdges.count == CourseTint.count)
        #expect(Palette.darkCourseFills.count == CourseTint.count)
        #expect(Palette.darkCourseEdges.count == CourseTint.count)
    }

    /// Slots wrap rather than trap: a newer engine with more slots draws repeated colours in
    /// an older client instead of crashing it.
    @Test func anOutOfRangeSlotWraps() {
        #expect(CourseTint(slot: 8) == CourseTint(slot: 0))
        #expect(CourseTint(slot: 13).slot == 5)
        #expect(CourseTint(slot: -1).slot == 7)
    }

    /// The engine and the client agree on how many colours there are.
    ///
    /// The engine colours courses into `TINT_SLOTS`; this palette has `CourseTint.count`.
    /// If the engine moved to twelve, every course past the eighth would wrap onto a colour
    /// a neighbour already has, and no test on either side would notice — so this reads the
    /// engine's source.
    @Test func theEngineColoursIntoExactlyThisManySlots() throws {
        let source = try String(
            contentsOf: NoLiteralsTests.packageRoot.deletingLastPathComponent()
                .appending(path: "tessera/export/grid.py"),
            encoding: .utf8
        )
        let match = try #require(source.firstMatch(of: try Regex(#"(?m)^TINT_SLOTS\s*=\s*(\d+)"#)),
                                 "TINT_SLOTS is no longer declared in tessera/export/grid.py")
        let slots = try #require(match.output[1].substring.flatMap { Int($0) })
        #expect(slots == CourseTint.count)
    }
}

/// The arithmetic behind the separation checks, against published reference values — so
/// a mistyped coefficient fails here rather than producing a palette that quietly passes.
struct VisionTests {
    /// Ottosson's published reference: white is L 1, a 0, b 0; and sRGB red, green and blue
    /// land at their documented coordinates.
    @Test func oklabMatchesItsReference() {
        let white = Colour(hex: 0xFFFFFF).oklab()
        #expect(abs(white.lightness - 1) < 1e-4 && abs(white.a) < 1e-4 && abs(white.b) < 1e-4)

        let references: [(UInt32, Double, Double, Double)] = [
            (0xFF0000, 0.62796, 0.22486, 0.12585),
            (0x00FF00, 0.86644, -0.23389, 0.17950),
            (0x0000FF, 0.45201, -0.03246, -0.31153),
        ]
        for (hex, l, a, b) in references {
            let lab = Colour(hex: hex).oklab()
            #expect(abs(lab.lightness - l) < 1e-3 && abs(lab.a - a) < 1e-3 && abs(lab.b - b) < 1e-3,
                    "\(String(hex, radix: 16)) is \(lab), expected (\(l), \(a), \(b))")
        }
    }

    /// Each simulation row sums to one, which is what keeps a neutral neutral.
    @Test(arguments: [ColourVision.deuteranopia, .protanopia])
    func simulationKeepsGreyGrey(_ vision: ColourVision) throws {
        let matrix = try #require(vision.matrix)
        for row in matrix {
            #expect(abs(row.reduce(0, +) - 1) < 1e-3)
        }
        for grey: UInt32 in [0x000000, 0x777777, 0xFFFFFF] {
            let colour = Colour(hex: grey)
            #expect(colour.difference(from: colour, seenWith: .typical) == 0)
            #expect(colour.oklab(seenWith: vision).distance(to: colour.oklab()) < 0.5,
                    "\(String(grey, radix: 16)) changes under \(vision.rawValue)")
        }
    }

    /// The simulation actually does something. A brick red and a leaf green that anyone with
    /// typical vision tells apart at a glance (ΔE ≈ 31) all but merge for a deuteranope
    /// (≈ 3) and move much closer for a protanope (≈ 18). A simulation that returned its
    /// input would fail both.
    @Test func redAndGreenMoveTogetherUnderBothSimulations() {
        let red = Colour(hex: 0xCC3333)
        let green = Colour(hex: 0x339933)
        let typical = red.difference(from: green)
        #expect(typical > 25)
        #expect(red.difference(from: green, seenWith: .deuteranopia) < 6)
        #expect(red.difference(from: green, seenWith: .protanopia) < typical * 0.7)
        // Blue against yellow is the axis both keep.
        let blue = Colour(hex: 0x0000FF)
        let yellow = Colour(hex: 0xFFFF00)
        #expect(blue.difference(from: yellow, seenWith: .deuteranopia) > 50)
        #expect(blue.difference(from: yellow, seenWith: .protanopia) > 50)
    }

    @Test func distanceIsSymmetricAndScaledByAHundred() {
        let a = Colour(hex: 0x3366CC)
        let b = Colour(hex: 0xCC6633)
        #expect(a.difference(from: b) == b.difference(from: a))
        #expect(abs(Colour(hex: 0x000000).difference(from: Colour(hex: 0xFFFFFF)) - 100) < 0.1)
    }
}
