import Foundation
import Testing
@testable import CAMCore

/// #329: a refusal printed "-0.0000 in", and the Turned Profile inspector's range row read as if the table leg's turned
/// part started at its square pommel.
struct MessageFormatTests {
    /// A length that rounds to zero has no minus sign, in either unit and at any number of places; one that doesn't keeps
    /// it.
    @Test func aLengthThatRoundsToZeroHasNoMinusSign() {
        #expect(LengthUnit.inch.format(-1e-7) == "0.0000")
        #expect(LengthUnit.mm.format(-0.0004) == "0.000")
        #expect(LengthUnit.inch.format(-0.0001 * 25.4 * 0.4, decimals: 4) == "0.0000")
        #expect(LengthUnit.mm.format(-0.0) == "0.000")
        #expect(LengthUnit.fixed(-0.00004, decimals: 4) == "0.0000")
        #expect(LengthUnit.fixed(-0.0001, decimals: 4) == "-0.0001")
        #expect(LengthUnit.mm.format(-1.5) == "-1.500")
        #expect(LengthUnit.inch.format(25.4) == "1.0000")
    }

    static func surface(_ name: String) throws -> TurningGenerator.Surface {
        let p = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("turned-profile/\(name).nativecam")))
        let op = p.operations[0]
        guard case let .turning(params) = op.kind,
              case let .success(s) = TurningGenerator.surface(op: op, params: params, shapes: p.shapes(for: op), stock: p.stock,
                                                              machine: p.machine) else {
            throw TurnedProfile.Refusal(message: "\(name) doesn't turn")
        }
        return s
    }

    /// The table leg is turned from the end of its square pommel, not from the pommel's start.
    @Test func theTableLegIsTurnedFromThePommelsEnd() throws {
        let s = try Self.surface("table-leg-square-pommel")
        let pommel = try #require(s.profile.surfaceSpans.first)
        let turned = s.profile.turnedStretches
        #expect(abs(pommel.lowerBound - s.profile.minX) < 1e-6)
        #expect(turned.count == 1)
        #expect(abs((turned.first?.lowerBound ?? 0) - pommel.upperBound) < 1e-6, "\(turned)")
        #expect(abs((turned.last?.upperBound ?? 0) - s.profile.maxX) < 1e-6)
    }

    /// With nothing drawn on the surface, the whole profile is turned.
    @Test func aBalusterIsTurnedEndToEnd() throws {
        let s = try Self.surface("baluster-round")
        #expect(s.profile.surfaceSpans.isEmpty)
        #expect(s.profile.turnedStretches.count == 1)
        #expect(s.profile.turnedStretches.first.map { abs($0.lowerBound - s.profile.minX) < 1e-6 && abs($0.upperBound - s.profile.maxX) < 1e-6 } == true)
    }
}
