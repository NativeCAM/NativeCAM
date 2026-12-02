import Foundation
import Testing
@testable import CAMCore

/// #176 PR 3: the app's 3D preview before cutting shows a Turned Profile's surface on the blank
/// (`RotaryModelPreview.surface`). The turning's stubs reach past the blank's corners, so the preview holds every ray
/// to the blank's own surface: a square bar's pommel stays square, and the turned part shows at the profile's radius.
struct TurnedProfilePreviewTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/turned-profile", isDirectory: true)

    static func load(_ name: String) throws -> Project {
        try Project.decode(Data(contentsOf: fixtures.appendingPathComponent(name + ".nativecam")))
    }

    static func turning(_ p: Project) -> (CAMOperation, TurningParams)? {
        p.operations.lazy.compactMap { op in if case let .turning(t) = op.kind { (op, t) } else { nil } }.first
    }

    @Test(arguments: ["baluster-round", "table-leg-square-pommel", "candlestick-mm"])
    func thePreviewShowsTheTurnedPartWithinTheBlank(_ name: String) throws {
        let p = try Self.load(name)
        let (op, params) = try #require(Self.turning(p))
        guard case let .success(s) = TurningGenerator.surface(op: op, params: params, shapes: p.shapes(for: op), stock: p.stock,
                                                              machine: p.machine) else {
            Issue.record("\(name) turns")
            return
        }
        let g = try #require(RotaryModelPreview.surface(p), "\(name) has a preview")
        var outside: [String] = [], off: [String] = []
        for j in 0..<g.rows {
            for i in 0..<g.columns {
                let r = Double(g.radii[j * g.columns + i]), blank = Double(g.initial[j])
                let x = g.originX + Double(i) * g.cellSize
                if r > blank + 1e-4 { outside.append("x \(x) row \(j): \(r) > \(blank)") }
                // Well inside the profile's ends (clear of its steps), the ray stops at the turned surface: no nearer the
                // axis than the profile, and no farther than its envelope and the circumscribed facets allow.
                // (A span drawn on the blank's faces shows the blank itself: `theSquarePommelShowsSquare`.)
                guard x > s.profile.minX + 2, x < s.profile.maxX - 2,
                      !s.profile.surfaceSpans.contains(where: { x > $0.lowerBound - 1 && x < $0.upperBound + 1 }) else { continue }
                let lo = s.profile.points.filter { abs($0.x - x) <= g.cellSize }.map(\.y).min()
                    ?? Self.radius(s.profile.points, at: x)
                let hi = min(blank, Self.radius(s.profile.envelope, at: x) * 1.02 + 0.05)
                let near = s.profile.points.contains { abs($0.x - x) < 1 }
                if !near, r < lo - 0.01 || r > hi { off.append("x \(x) row \(j): \(r) not in \(lo)...\(hi)") }
            }
        }
        #expect(outside.isEmpty, "\(name): \(outside.prefix(5))")
        #expect(off.isEmpty, "\(name): \(off.prefix(5))")
    }

    /// The square pommel drawn on the bar's faces shows as the square bar itself: at its corners the preview reaches the
    /// corner, not the round stub past it.
    @Test func theSquarePommelShowsSquare() throws {
        let p = try Self.load("table-leg-square-pommel")
        let (op, params) = try #require(Self.turning(p))
        guard case let .success(s) = TurningGenerator.surface(op: op, params: params, shapes: p.shapes(for: op), stock: p.stock,
                                                              machine: p.machine), let span = s.profile.surfaceSpans.first else {
            Issue.record("the leg turns, with a span left square")
            return
        }
        let g = try #require(RotaryModelPreview.surface(p))
        let i = Int(((span.lowerBound + span.upperBound) / 2 - g.originX) / g.cellSize)
        for j in 0..<g.rows {
            #expect(abs(Double(g.radii[j * g.columns + i]) - Double(g.initial[j])) < 1e-3, "row \(j)")
        }
    }

    static func radius(_ pts: [Vec2], at x: Double) -> Double {
        guard let k = pts.indices.dropFirst().first(where: { pts[$0].x >= x }) else { return pts.last?.y ?? 0 }
        let a = pts[k - 1], b = pts[k]
        return b.x - a.x < 1e-9 ? max(a.y, b.y) : a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
    }
}
