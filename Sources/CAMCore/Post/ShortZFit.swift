import Foundation

/// How a fixed program is fitted to a short Z axis (#237, #253), shared by the acceptance test and the chip-load ladder.
///
/// `GCodeCheck` refuses a program whose Z span plus the bit's stickout is more than the machine's Z travel. Rather than
/// be refused, a program that parks high clears and parks `clearance` above the material instead, and expects a shorter
/// stickout (no shorter than `shortest`) and, if need be, thinner scrap, so the scrap, the clearance and the bit fit under
/// the Z travel. The check itself is never changed: a machine the fitted program still doesn't fit is refused it.
public struct ShortZFit: Hashable, Sendable {
    /// Clearance above the material, mm; the park is at this height too.
    public var clearance: Double
    /// The stickout the program expects, mm: the bit's own when it fits, else shorter.
    public var stickout: Double
    /// The scrap's thickness, mm.
    public var thickness: Double

    /// Clearance and park on a short Z axis, mm.
    public static let shortClearance = 5.0
    /// The shortest stickout it sets, mm: shorter leaves too little bit to hold a 1/4" end mill's flutes clear of the nut.
    public static let shortestStickout = 20.0

    /// The fit, or nil when parking at `park` with `stickout` already fits `machine`'s Z travel. `depth` is the deepest
    /// cut, mm below the material's top; `thickness` the scrap's, which is lowered no further than `thinnest`. Lengths
    /// are rounded down to whole millimetres, or sixteenths of an inch on an inch machine.
    public static func fit(machine: MachineProfile, park: Double, depth: Double, stickout: Double, thickness: Double,
                           thinnest: Double = 1, shortest: Double = shortestStickout) -> ShortZFit? {
        let travel = machine.travel.z
        // The program's Z span with the bit's stickout, as `GCodeCheck.envelope` measures it.
        guard park + depth + stickout > travel + 1e-3 else { return nil }
        func floored(_ mm: Double) -> Double {
            machine.outputUnits == .inch ? (mm / (1.0 / 16).inch).rounded(.down) * (1.0 / 16).inch : mm.rounded(.down)
        }
        let room = travel - shortClearance
        let s = floored(min(stickout, max(shortest, room - thickness)))
        return ShortZFit(clearance: shortClearance, stickout: s, thickness: max(thinnest, min(thickness, floored(room - s))))
    }
}
