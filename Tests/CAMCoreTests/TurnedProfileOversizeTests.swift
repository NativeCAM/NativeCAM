import Foundation
import Testing
@testable import CAMCore

/// #324: a Turned Profile's finish passed 0.06 mm over the corners of a square pommel left uncut (and over the stubs),
/// so a real bar only a hundredth of an inch oversize had its "uncut" corners shaved. The projects under
/// `Fixtures/turned-profile-oversize/` are generated as entered (a 2.000 in blank), and every feed move of every toolpath
/// is held against the same blank 2.010 in across: nothing may touch it where the turning leaves it uncut.
struct TurnedProfileOversizeTests {
    static let fixtures = GoldenPostTests.fixtures.appendingPathComponent("turned-profile-oversize")

    /// How much bigger across the blank on the machine is than the one entered: 0.010 in.
    static let oversize = 0.010 * 25.4

    static func load(_ name: String) throws -> Project {
        try Project.decode(Data(contentsOf: fixtures.appendingPathComponent(name + ".nativecam")))
    }

    /// The stretches along the blank the turning leaves uncut: the stubs outside the profile and the spans drawn on the
    /// blank's surface.
    static func uncut(_ p: Project) throws -> [ClosedRange<Double>] {
        let op = p.operations[0]
        guard case let .turning(params) = op.kind, let blank = p.stock.rotary,
              case let .success(s) = TurningGenerator.surface(op: op, params: params, shapes: p.shapes(for: op), stock: p.stock,
                                                              machine: p.machine) else {
            throw TurnedProfile.Refusal(message: "not a turning that turns")
        }
        return [0...s.profile.minX, s.profile.maxX...blank.length] + s.profile.surfaceSpans
    }

    /// The least clearance between the cutter at each feed sample and the extra stock an oversize blank has over the uncut
    /// stretches: the band from the entered blank's outer radius (a square bar's corners) out to the oversize one's.
    /// Negative is a cut. (Beside a stub's end wall, below the entered blank, the bit cuts the profile's shoulder: that's
    /// the turning's own cut, the same on any blank, so only the band counts.)
    static func leastClearance(_ job: JobResult, _ p: Project, zones: [ClosedRange<Double>])
        -> (cut: (mm: Double, x: Double, tool: String), over: (mm: Double, x: Double, tool: String)) {
        guard let blank = p.stock.rotary else { return ((.infinity, 0, ""), (.infinity, 0, "")) }
        var big = blank
        big.diameter += oversize
        let lo = blank.outerRadius, hi = big.outerRadius
        var worst = (mm: Double.infinity, x: 0.0, tool: "")
        // Over an uncut stretch (the tip above it), how far the tip is above the oversize blank's outer radius.
        var over = (mm: Double.infinity, x: 0.0, tool: "")
        for tp in job.toolpaths where !tp.isEmpty {
            let R = tp.tool.radius, ball = tp.tool.shape == .ballNose
            for s in TurnedProfileTests.tipSamples(tp, sheetRadius: blank.topRadius) {
                for z in zones {
                    let dx = max(0, z.lowerBound - s.x, s.x - z.upperBound)
                    let d: Double
                    if ball {
                        // The ball's centre is R above its tip: its distance to the band, less R.
                        let c = s.r + R, dr = max(0, lo - c, c - hi)
                        d = (dx * dx + dr * dr).squareRoot() - R
                    } else {
                        // A flat end's bottom is a disc of radius R at the tip, square to the radius: over the band's
                        // stretch, its height above the band's top.
                        d = dx >= R - 1e-6 ? .infinity : s.r - hi
                    }
                    if d < worst.mm { worst = (d, s.x, "T\(tp.tool.number)") }
                    if dx == 0, s.r - hi < over.mm { over = (s.r - hi, s.x, "T\(tp.tool.number)") }
                }
            }
        }
        return (worst, over)
    }

    @Test(arguments: ["table-leg-pommel-2010", "baluster-2010"])
    func nothingTouchesAnOversizeBlankWhereTheTurningLeavesItUncut(_ name: String) throws {
        let p = try Self.load(name)
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(name): \(job.issues.filter { $0.severity == .error }.map(\.message))")
        let (cut, over) = Self.leastClearance(job, p, zones: try Self.uncut(p))
        // No bit cuts into the extra stock (touching a stub's end face, the part's shoulder, is the turning's own cut)...
        #expect(cut.mm > -0.001, "\(name): \(cut.tool) cuts \(-cut.mm) mm into the oversize blank at x \(cut.x)")
        // ...and over an uncut stretch, every pass is well clear of it: the stubs and spans are `aboveStock` past the
        // blank as entered, and the oversize takes some of that.
        #expect(over.mm > 1.5, "\(name): \(over.tool) passes \(over.mm) mm over the oversize blank at x \(over.x)")
    }

    /// The square pommel's note says how far clear the bit passes, so the user knows how much oversize is safe.
    @Test func theNoteSaysHowFarClearTheBitPasses() throws {
        let job = CAMEngine.generate(try Self.load("table-leg-pommel-2010"))
        #expect(job.issues.contains { $0.message.hasPrefix("Left uncut from") && $0.message.contains("0.1000 in clear of the blank's corners") },
                "\(job.issues.map(\.message))")
    }
}
