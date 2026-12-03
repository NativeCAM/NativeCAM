import Foundation
import Testing
@testable import CAMCore

/// `--against allowance` compares with the model grown by the roughing allowance all round, as 3D roughing leaves it
/// since #357, not the model raised by it (#362). Fixtures: `rough3d-allowance/pin-*` (a pin with walls 8 mm high over
/// 1 mm, roughed with a 0.5 mm allowance).
struct DeviationAllowanceTests {
    static let pin = Vec2(40, 30)

    /// The pin's steep walls: the target there is the grown model, above the model's height plus the allowance, so less
    /// of the 0.5 mm the roughing correctly leaves square to them reads as left. Nothing reads as a gouge.
    @Test(arguments: ["pin-offset", "pin-raster"])
    func theRoughedPinsWallsAreNotLeft(_ name: String) throws {
        let p = try InvariantSweep.project("rough3d-allowance/\(name).nativecam")
        let c = try DeviationTests.compare(p, against: .allowance(0.5))
        #expect(c.summary.gouges.isEmpty)
        // The pin's steep walls (not the floor at its foot, which a flat bit's corner can't reach): measured against the
        // model raised by the allowance (the old target), more of them read as left than against the grown model. They
        // still carry the grid's margin the rough keeps (`Model3DGenerator.wallMargin`), so not all are within.
        let model = try DeviationTests.compare(p, against: .model)
        var walls = 0, leftGrown = 0, leftRaised = 0
        for i in c.target.z.indices where c.target.kind[i] == .model && c.target.cosine[i] < 0.3 {
            let col = i % c.target.columns, row = i / c.target.columns
            guard c.target.center(col, row).distance(to: Self.pin) < 3 else { continue }
            walls += 1
            let h = max(c.grid.heights[i], c.grid.floorZ), cosine = Double(c.target.cosine[i])
            if Double(h - c.target.z[i]) * cosine > c.map.tolerance { leftGrown += 1 }
            if Double(h - min(0, model.target.z[i] + 0.5)) * cosine > c.map.tolerance { leftRaised += 1 }
        }
        #expect(walls > 10)
        #expect(leftGrown < leftRaised, "\(leftGrown) wall cells left against the grown model, \(leftRaised) against the raised one, of \(walls)")
        // Every cell: the target is the grown model, never below the model's own height plus the allowance.
        var raised = 0
        for i in c.target.z.indices where c.target.kind[i] == .model && model.target.kind[i] == .model {
            #expect(c.target.z[i] >= min(0, model.target.z[i] + 0.5) - 1e-4)
            if c.target.z[i] > min(0, model.target.z[i] + 0.5) + 0.05 { raised += 1 }
        }
        #expect(raised > 0, "no cell beside the pin's walls is above the model plus the allowance")
    }

    /// The control: against the model itself the target is the model, whatever the allowance (no grown surface), and
    /// with no allowance nothing is grown.
    @Test func againstTheModelNothingIsGrown() throws {
        let p = try InvariantSweep.project("rough3d-allowance/pin-no-allowance.nativecam")
        let model = try DeviationTests.compare(p, against: .model)
        let zero = try DeviationTests.compare(p, against: .allowance(0))
        #expect(model.target.z == zero.target.z)
        #expect(GrownModel(triangles: [0, 0, 0, 1, 0, 0, 0, 1, 0], allowance: 0) == nil)
    }

    /// The grown model on a flat face is the face plus the allowance, and beside a step the ball's centre: higher than
    /// the raised face within the allowance of the step, never lower anywhere.
    @Test func theGrownModelIsTheModelGrownAllRound() throws {
        // A 10 × 10 square at z = 0 with a 2 × 10 strip at z = 5 along x 4…6 (as triangles, tops only).
        func quad(_ x0: Double, _ x1: Double, _ z: Double) -> [Double] {
            [x0, 0, z, x1, 0, z, x1, 10, z, x0, 0, z, x1, 10, z, x0, 10, z]
        }
        let tris = quad(0, 4, 0) + quad(4, 6, 5) + quad(6, 10, 0)
        let grown = try #require(GrownModel(triangles: tris, allowance: 1))
        var hint: Int32 = -1
        #expect(abs(grown.z(at: Vec2(1, 5), hint: &hint) - 1) < 1e-9)        // flat: raised by the allowance
        #expect(abs(grown.z(at: Vec2(5, 5), hint: &hint) - 6) < 1e-9)        // on the strip
        let beside = grown.z(at: Vec2(3.5, 5), hint: &hint)                  // half the allowance from the step
        #expect(abs(beside - (5 + (1 - 0.25).squareRoot())) < 1e-6, "\(beside)")
        #expect(abs(grown.z(at: Vec2(2.9, 5), hint: &hint) - 1) < 1e-9)      // past the allowance: the face's again
    }

    /// A turned profile grown all round: a step from radius 10 to 20 at x = 0 is rounded by the allowance, a flat stretch
    /// raised by it.
    @Test func aTurnedProfileIsGrownAllRound() {
        let step: (Double) -> Double? = { x in abs(x) > 50 ? nil : (x < 0 ? 10 : 20) }
        #expect(GrownRotaryModel.profileRadius(at: -20, allowance: 1, radius: step) == 11)
        let near = GrownRotaryModel.profileRadius(at: -0.5, allowance: 1, radius: step) ?? 0
        #expect(abs(near - (20 + (1 - 0.25).squareRoot())) < 0.05, "\(near)")
        #expect(GrownRotaryModel.profileRadius(at: 20, allowance: 1, radius: step) == 21)
        #expect(GrownRotaryModel.profileRadius(at: 60, allowance: 1, radius: step) == nil)
        #expect(GrownRotaryModel.profileRadius(at: -20, allowance: 0, radius: step) == 10)
    }
}
