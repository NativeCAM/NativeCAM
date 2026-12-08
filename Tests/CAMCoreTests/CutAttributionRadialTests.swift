import Foundation
import Testing
@testable import CAMCore

/// #400: on a wrapped job a gouge is named on the toolpath whose bit reaches lowest round the axis, measured with the
/// simulation's own geometry, not its radius on the unrolled sheet.
struct CutAttributionRadialTests {
    /// `edge-roundover` (a 1-1/2" roundover on Ø76) with a 1/4" profile round the panel at −0.5 mm allowance, 18 mm deep:
    /// the profile makes the gouge, in either order. Before #400, run after the roundover it was blamed on the roundover.
    @Test(arguments: ["edge-roundover-deep-profile", "edge-roundover-deep-profile-first"])
    func aWrappedGougeIsNamedOnTheToolpathThatMadeIt(_ name: String) throws {
        let p = try RotaryDeviationTests.copy("deviation/wrapped/" + name)
        let c = try RotaryDeviationTests.compare(p)
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(c.report.hasGouge && g.toolpath == "Deep profile", "\(name): \(g)")
        #expect(g.conflict == nil, "\(name): a gouge the profile made isn't a design conflict: \(g)")
    }

    /// The attribution's ray geometry is the simulator's: stamping one move and reading the cell back gives the depth the
    /// attribution measures there, round the axis, and deeper than the sheet distance alone says for a ball nose at depth.
    @Test func theRadialReachMatchesTheSimulator() throws {
        let p = try RotaryDeviationTests.copy("deviation/wrapped/edge-roundover")
        let ball = Tool(number: 9, name: "Ball", shape: .ballNose, diameter: 12.7, fluteLength: 30,
                        cutting: CuttingData(spindleRPM: 16000, feedRate: 2000, plungeRate: 500, stepdown: 3, stepoverFraction: 0.4))
        let R = p.stock.rotary!.diameter / 2
        var sim = RadialSimulator(stock: p.stock, cellSize: 0.2)
        let y0 = sim.grid.centerY
        let a = Vec3(150, y0, -15), b = Vec3(160, y0, -15)
        sim.cutLine(from: a, to: b, tool: ball)
        // A cell round the blank from the move, beyond where the sheet distance puts the ball's edge at that depth.
        let x = 155.0, angle = 7.0 * .pi / 180
        let q = Vec2(x, y0 + angle * R)
        let simulated = Double(try #require(sim.grid.radius(at: x, angle: angle))) - R
        let radial = try #require(CutAttribution.radialLowest(ball, from: a, to: b, at: q, radius: R))
        #expect(abs(radial - simulated) < 0.25, "radial \(radial), simulated \(simulated)")
        let flat = CutAttribution.lowest(ball, from: a, to: b, at: q)
        #expect(flat == nil || flat! > radial + 0.5, "the sheet distance under-reads the reach: flat \(String(describing: flat)), radial \(radial)")
    }
}
