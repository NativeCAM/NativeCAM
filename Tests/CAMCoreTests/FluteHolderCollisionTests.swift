import Foundation
import Testing
@testable import CAMCore

/// #412: on a flat job the holder collision check (#169) checks flutes that follow a 3D model, against the model and
/// against the stock after a 3D toolpath, as it checks 3D toolpaths. Before, it checked only kinds that are `is3D`, so a
/// collet nut coming down beside a deep model-following flute onto taller relief went unreported.
struct FluteHolderCollisionTests {
    typealias H = HolderCollisionCatalogTests

    /// `HolderCollisionCatalogTests.deepRelief` (a conical pit 25 mm deep in high ground), finished at a stickout that
    /// clears, then a flute across the pit's middle that follows the model 1 mm deep with the 1/4" ball at 5/8" out. The
    /// flute runs down the pit's cone, so the 35 mm collet nut comes down onto the ground beside it.
    static func flutedPit(stickout: Double) throws -> Project {
        let short = H.deepRelief("Fluted pit")
        let fix = try #require(H.errors(CAMEngine.generate(short)).compactMap(H.stickoutFix).max())
        var finisher = H.ball
        finisher.stickout = fix
        var p = H.deepRelief("Fluted pit", finisher: finisher)
        let line = DesignShape(id: H.id(50), name: "Flute line", kind: .paths([Polyline([Vec2(-40, 0), Vec2(40, 0)], closed: false)]),
                               position: H.pitCentre)
        p.shapes.append(line)
        var ball = H.ball
        ball.stickout = stickout
        ball.number = 17   // its own number: the finisher is the same bit at another stickout
        p.operations.append(CAMOperation(id: H.id(51), name: "Flute pit",
                                         kind: .fluting(FlutingParams(depth: 1, passDepth: 1, surfaceModelID: H.id(2))),
                                         shapeIDs: [line.id], tool: ball))
        return p
    }

    static func saved(_ name: String, make: () throws -> Project) throws -> Project {
        let url = H.edgeCases.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) { try make().encoded().write(to: url) }
        return try Project.decode(Data(contentsOf: url))
    }

    @Test func theNutBesideAModelFollowingFluteIsReported() throws {
        let p = try Self.saved("flute-beside-relief") { try Self.flutedPit(stickout: H.ball.stickout) }
        let job = CAMEngine.generate(p)
        let finish = H.errors(job).filter { $0.operation == "Finish pit" }
        #expect(finish.isEmpty, "\(finish.map(\.message))")
        let nut = H.errors(job).filter { $0.operation == "Flute pit" && $0.message.contains("The collet nut") }
        #expect(nut.contains { $0.message.contains("would hit the model") }, "\(job.issues.map(\.message))")
        #expect(nut.allSatisfy { H.stickoutFix($0) != nil })
    }

    /// At the stickout it suggests, the flute clears: the setup sheet's minimum covers it.
    @Test func atTheSuggestedStickoutTheFluteClears() throws {
        let short = try Self.flutedPit(stickout: H.ball.stickout)
        let fix = try #require(H.errors(CAMEngine.generate(short)).filter { $0.operation == "Flute pit" }.compactMap(H.stickoutFix).max())
        let job = CAMEngine.generate(try Self.flutedPit(stickout: fix))
        #expect(H.holderIssues(job).filter { $0.operation == "Flute pit" }.isEmpty, "\(job.issues.map(\.message))")
    }
}
