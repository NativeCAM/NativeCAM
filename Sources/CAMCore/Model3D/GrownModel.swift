import Foundation

/// A model grown by a roughing allowance all round: what an allowance means wherever NativeCAM keeps one off a model
/// (#357). 3D roughing's targets (`Model3DGenerator.roughTargets`), the finish's and rest machining's cutters
/// (`TriangleDropCutter(allowance:)`), rotary roughing's bit and the gouge check all grow by it square to the surface,
/// never only upward. The deviation map's `--against allowance` target uses the same surface (#362), so what roughing
/// correctly leaves on a steep wall doesn't read as material left.
///
/// Its height at a point is the centre of a ball the allowance's radius dropped onto the model there: never lower than
/// the model's height plus the allowance, and higher beside a steep wall.
struct GrownModel {
    let allowance: Double
    private let ball: TriangleDropCutter

    /// nil when there's no allowance (the model itself is the surface) or no triangles.
    init?(triangles: [Double], allowance: Double) {
        guard allowance > 0, let ball = TriangleDropCutter(tool: Self.ball(allowance), allowance: 0, triangles: triangles) else {
            return nil
        }
        self.allowance = allowance
        self.ball = ball
    }

    /// The grown model's height at `p` (design Z); -infinity where the ball touches no triangle.
    func z(at p: Vec2, hint: inout Int32) -> Double { ball.z(at: p, hint: &hint) + allowance }

    /// A ball nose `allowance` in radius: its tip plus its radius is the ball's centre.
    static func ball(_ allowance: Double) -> Tool {
        Tool(number: 0, name: "", shape: .ballNose, diameter: 2 * allowance, fluteLength: 1,
             cutting: CuttingData(spindleRPM: 1, feedRate: 1, plungeRate: 1, stepdown: 1, stepoverFraction: 0.5))
    }
}

/// The same on a rotary blank: the model grown by the allowance all round, as rotary roughing grows its bit
/// (`Rotary3DRoughing`), measured from the axis.
struct GrownRotaryModel {
    let allowance: Double
    private let ball: RotaryDropCutter

    init?(triangles: [Double], allowance: Double) {
        guard allowance > 0, let ball = RotaryDropCutter(tool: GrownModel.ball(allowance), allowance: 0, triangles: triangles) else {
            return nil
        }
        self.allowance = allowance
        self.ball = ball
    }

    /// The grown model's distance from the axis at each (x, angle); -infinity (or less than the allowance) where the
    /// ball touches nothing.
    func radii(_ queries: [(x: Double, angle: Double)]) -> [Double] { ball.tipRadii(queries).map { $0 + allowance } }

    /// A turned profile's radius at `x` grown by `allowance` all round: the farthest a ball that size, rolled along the
    /// profile, has its centre from the axis there. `radius(at:)` gives the profile's radius, nil off it.
    static func profileRadius(at x: Double, allowance a: Double, radius: (Double) -> Double?) -> Double? {
        guard let own = radius(x) else { return nil }
        guard a > 0 else { return own }
        var best = own + a
        let steps = 32
        for k in -steps...steps {
            let dx = a * Double(k) / Double(steps)
            guard let r = radius(x + dx) else { continue }
            best = max(best, r + (a * a - dx * dx).squareRoot())
        }
        return best
    }
}
