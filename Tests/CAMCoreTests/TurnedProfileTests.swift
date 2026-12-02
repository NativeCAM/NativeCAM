import Foundation
import Testing
@testable import CAMCore

/// #176: a Turned Profile, a half-profile drawn along a rotary blank, turned into a surface of revolution and cut with
/// 3D rotary roughing and finishing. Every cutting point is checked against the exact radius the drawn profile allows
/// (the cutter's silhouette dropped on it), the clearances to the chuck's jaws and the tailstock, and the refusals.
/// Edge cases are saved projects under `Fixtures/turned-profile/` (see its README).
struct TurnedProfileTests {
    static let edgeCases = GoldenPostTests.fixtures.appendingPathComponent("turned-profile")

    static func edgeCase(_ name: String, make: () -> Project) throws -> Project {
        let url = edgeCases.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: edgeCases, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "176C0000-0000-4000-8000-%012d", n))! }

    static let lib = ToolLibrary.starter
    static let endMill = lib.tool(number: 1)!   // 1/4" upcut end mill
    static let ball = lib.tool(number: 7)!      // 1/4" ball nose

    // MARK: Profiles (x along the blank, radius; inches unless named)

    /// A baluster on a 2" round blank: a collar, a bead, a cove, a long taper, a bead and an end collar, from X 2" to 11".
    static func balusterInches() -> [Vec2] {
        var p: [Vec2] = []
        func add(_ x: Double, _ r: Double) { p.append(Vec2(x, r)) }
        add(2.0, 0.9); add(2.6, 0.9); add(2.6, 0.6)
        for i in 1...30 { let x = 2.6 + 0.6 * Double(i) / 30; add(x, 0.6 + max(0, 0.09 - (x - 2.9) * (x - 2.9)).squareRoot()) }
        add(3.2, 0.9)
        for i in 1...40 { let x = 3.2 + 0.8 * Double(i) / 40; add(x, 0.9 - max(0, 0.16 - (x - 3.6) * (x - 3.6)).squareRoot()) }
        add(4.0, 0.8); add(9.5, 0.45)
        for i in 1...30 { let x = 9.5 + 0.6 * Double(i) / 30; add(x, 0.45 + max(0, 0.09 - (x - 9.8) * (x - 9.8)).squareRoot()) }
        add(10.1, 0.7); add(11.0, 0.7)
        return p
    }

    /// A table leg on a 2" square bar: a square pommel drawn on the faces from 1.5" to 4.3", a collar, a bead and a taper
    /// to 9".
    static func tableLegInches() -> [Vec2] {
        var p: [Vec2] = [Vec2(1.5, 1.0), Vec2(4.3, 1.0), Vec2(4.3, 0.8), Vec2(4.6, 0.8), Vec2(4.6, 0.6)]
        for i in 1...24 { let x = 4.6 + 0.4 * Double(i) / 24; p.append(Vec2(x, 0.6 + max(0, 0.04 - (x - 4.8) * (x - 4.8)).squareRoot())) }
        p += [Vec2(5.0, 0.75), Vec2(9.0, 0.5)]
        return p
    }

    /// A candlestick on a 50 mm round blank, in mm: a base, a cove and a stem with a drip ring, from 45 to 180 mm.
    static func candlestickMM() -> [Vec2] {
        var p: [Vec2] = [Vec2(45, 23), Vec2(60, 23)]
        for i in 1...30 { let x = 60 + 20 * Double(i) / 30; p.append(Vec2(x, 23 - max(0, 100 - (x - 70) * (x - 70)).squareRoot())) }
        p += [Vec2(80, 14), Vec2(160, 11), Vec2(160, 18), Vec2(170, 18), Vec2(170, 12), Vec2(180, 12)]
        return p
    }

    /// The profile as an open vector on the side view: sheet Y = the blank's centreline + radius.
    static func profileShape(_ pts: [Vec2], stock: Stock, id: UUID, name: String = "Profile", closed: Bool = false) -> DesignShape {
        let axis = stock.height / 2
        return DesignShape(id: id, name: name, kind: .paths([Polyline(pts.map { Vec2($0.x, axis + $0.y) }, closed: closed)]),
                           position: Vec2(0, 0))
    }

    static func job(_ name: String, shape: RotaryStock.Shape = .cylinder, diameter: Double = 2.inch, length: Double = 12.inch,
                    grip: Double? = 1.inch, units: LengthUnit = .inch, profile: [Vec2], scale: Double = 25.4,
                    rough: Bool = true, finish: RotaryFinishParams = TurningParams.defaultFinish,
                    chuck: Double? = nil, tailstock: Double? = nil, noTailstock: Bool = false,
                    extraShapes: (Stock) -> [DesignShape] = { _ in [] }) -> Project {
        var stock = Stock(materialName: "Poplar", materialKind: .softwood)
        stock.setRotary(RotaryStock(shape: shape, diameter: diameter, length: length, chuckGrip: grip))
        var machine = MachineProfile.avidPRO6060
        machine.rotary = RotaryAxis()
        if noTailstock { machine.rotary?.fixtures = RotaryFixtures(noTailstock: true) }
        machine.outputUnits = units
        let pts = profile.map { Vec2($0.x * scale, $0.y * scale) }
        let shape = profileShape(pts, stock: stock, id: id(1))
        let op = CAMOperation(id: id(2), name: name, kind: .turning(TurningParams(
            profileID: shape.id, roughing: rough ? TurningRoughing(tool: endMill) : nil, finish: finish,
            chuckClearance: chuck, tailstockClearance: tailstock)), shapeIDs: [shape.id], tool: ball)
        return Project(name: name, displayUnits: units, stock: stock, machine: machine, shapes: [shape] + extraShapes(stock), operations: [op])
    }

    static func baluster() -> Project { job("Baluster", profile: balusterInches()) }

    static func errors(_ job: JobResult) -> [JobIssue] { job.issues.filter { $0.severity == .error } }

    // MARK: The oracle

    /// The drawn profile's radius at `x`, or the blank's face radius past its ends (the stubs).
    /// The part's radius at `x`: the drawn profile, and nothing past its ends (the stubs there are waste, parted off by
    /// hand; the simulation checks they're left whole).
    static func drawn(_ profile: TurnedProfile, _ x: Double, blank: RotaryStock) -> Double {
        profile.radius(at: x) ?? -.infinity
    }

    /// How far a ball nose of radius `R` with its tip at (x, r) stays outside the part, square to its surface (negative =
    /// a gouge that deep): the ball's centre's distance to the part's outline (the profile and its two end faces down to
    /// the axis), less R; minus that distance plus R when the centre is inside the part.
    static func ballClearance(_ profile: TurnedProfile, x: Double, r: Double, R: Double) -> Double {
        let c = Vec2(x, r + R)
        var outline = [Vec2(profile.minX, 0)] + profile.points + [Vec2(profile.maxX, 0)]
        var d = Double.infinity
        for i in 1..<outline.count {
            let a = outline[i - 1], b = outline[i], ab = b - a
            let l2 = ab.dot(ab)
            let t = l2 < 1e-18 ? 0 : min(1, max(0, (c - a).dot(ab) / l2))
            d = min(d, (c - (a + ab * t)).length)
        }
        let inside = c.x >= profile.minX && c.x <= profile.maxX && (profile.radius(at: c.x) ?? -.infinity) > c.y
        return inside ? -(d + R) : d - R
    }

    /// The lowest the tip of a radial cutter of radius `R` (ball nose, or flat when `flat`) may be at station `x`: the
    /// cutter's silhouette dropped on the profile in the plane through the axis, which binds for a surface of revolution.
    static func tipFloor(_ profile: TurnedProfile, _ x: Double, R: Double, flat: Bool, blank: RotaryStock) -> Double {
        // Just inside ±R: at exactly ±R the ball's equator meets a vertical wall tangentially, which isn't a cut.
        var best = -Double.infinity
        let n = 200, reach = R - 1e-4
        for k in 0...n {
            let u = -reach + 2 * reach * Double(k) / Double(n)
            let h = flat ? 0 : R - max(0, R * R - u * u).squareRoot()
            best = max(best, drawn(profile, x + u, blank: blank) - h)
        }
        // The exact profile vertices under the cutter, so a peak between samples isn't missed.
        for p in profile.points where abs(p.x - x) <= reach {
            let u = p.x - x
            best = max(best, p.y - (flat ? 0 : R - max(0, R * R - u * u).squareRoot()))
        }
        return best
    }

    /// Every feed move of `tp`, sampled every `step` mm, as (x, tip radius): the moves are straight in the sheet's X, Y
    /// (round the blank) and Z (from the sheet's radius).
    static func tipSamples(_ tp: Toolpath, sheetRadius: Double, step: Double = 0.1) -> [(x: Double, r: Double)] {
        var out: [(x: Double, r: Double)] = []
        tp.forEachMotion { s, m in
            guard m.kind == .feed else { return }
            let e = m.end
            let n = max(1, Int((max(abs(e.x - s.x), abs(e.z - s.z), abs(e.y - s.y)) / step).rounded(.up)))
            for k in 0...n {
                let t = Double(k) / Double(n)
                out.append((s.x + (e.x - s.x) * t, sheetRadius + s.z + (e.z - s.z) * t))
            }
        }
        return out
    }

    /// The worst gouge (most negative) of `samples` against the cutter's floor, with the allowance, and where.
    static func worstGouge(_ samples: [(x: Double, r: Double)], profile: TurnedProfile, R: Double, flat: Bool, allowance: Double,
                           blank: RotaryStock) -> (depth: Double, x: Double) {
        var worst = (depth: Double.infinity, x: 0.0)
        for s in samples {
            let d = flat ? s.r - (tipFloor(profile, s.x, R: R, flat: true, blank: blank) + allowance)
                : ballClearance(profile, x: s.x, r: s.r, R: R) - allowance
            if d < worst.depth { worst = (d, s.x) }
        }
        return worst
    }

    static func surface(_ p: Project, inscribed: Bool = false, segments: Int? = nil) throws -> TurningGenerator.Surface {
        guard case let .turning(params) = p.operations[0].kind else { throw TurnedProfile.Refusal(message: "not a turning") }
        switch TurningGenerator.surface(op: p.operations[0], params: params, shapes: p.shapes(for: p.operations[0]), stock: p.stock,
                                        machine: p.machine, inscribed: inscribed, segments: segments) {
        case let .success(s): return s
        case let .failure(e): throw e
        }
    }

    // MARK: Geometry

    /// The upper envelope grown by the flattening tolerance covers the true curve a coarse polyline approximates, round
    /// a bead and down a near-vertical wall; without the growth (the planted case) the chords sag inside it.
    @Test func theEnvelopeCoversTheCurveTheChordsSagBelow() {
        // A semicircular bead of radius 10 on a base of 5, its points on the circle, 12 chords.
        let rho = 10.0, base = 5.0
        let pts = (0...12).map { k -> Vec2 in
            let a = Double.pi - Double.pi * Double(k) / 12
            return Vec2(rho * cos(a), base + rho * sin(a))
        }
        let sag = rho * (1 - cos(Double.pi / 24))
        func covered(_ env: [Vec2]) -> Double {
            var worst = Double.infinity
            for k in 0...2000 {
                let x = -rho + 2 * rho * Double(k) / 2000
                let truth = base + max(0, rho * rho - x * x).squareRoot()
                guard let j = env.firstIndex(where: { $0.x >= x }), j > 0 else { continue }
                let a = env[j - 1], b = env[j]
                let y = b.x - a.x < 1e-12 ? max(a.y, b.y) : a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
                worst = min(worst, y - truth)
            }
            return worst
        }
        let grown = TurnedProfile.upperEnvelope(pts, grownBy: sag)
        #expect(covered(grown) >= -1e-9, "\(covered(grown))")
        #expect(covered(grown) <= 2 * sag + 1e-6, "leaves at most twice the tolerance")
        let planted = TurnedProfile.upperEnvelope(pts, grownBy: 0)
        #expect(covered(planted) < -sag * 0.5, "\(covered(planted)): the chords sag inside the curve")
    }

    /// The mesh lies on or outside the envelope, which lies on or outside the drawn profile: rays from the axis at random
    /// stations and angles meet the mesh no closer than the profile.
    @Test func theMeshIsCircumscribed() throws {
        let p = Self.baluster()
        let s = try Self.surface(p)
        let blank = try #require(p.stock.rotary)
        var triangles: [Double] = []
        s.shape.forEachBlankTriangle { a, b, c in triangles += [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z] }
        let probe = try #require(RotaryDropCutter(probe: triangles, angleBins: 360))
        var rng = SystemRandomNumberGenerator()
        var worst = Double.infinity
        for _ in 0..<5000 {
            let x = Double.random(in: s.profile.minX...s.profile.maxX, using: &rng)
            let a = Double.random(in: -Double.pi...Double.pi, using: &rng)
            guard let r = probe.crossings(x: x, angle: a).outer else { continue }
            worst = min(worst, r - Self.drawn(s.profile, x, blank: blank))
        }
        #expect(worst >= -1e-6, "\(worst) mm inside the profile")
        // Planted: built inscribed with few segments, its facets cut inside.
        let planted = try Self.surface(p, inscribed: true, segments: 24)
        var t2: [Double] = []
        planted.shape.forEachBlankTriangle { a, b, c in t2 += [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z] }
        let probe2 = try #require(RotaryDropCutter(probe: t2, angleBins: 360))
        var worst2 = Double.infinity
        for k in 0..<2000 {
            let x = 3.6.inch, a = -Double.pi + 2 * Double.pi * Double(k) / 2000
            guard let r = probe2.crossings(x: x, angle: a).outer else { continue }
            worst2 = min(worst2, r - Self.drawn(planted.profile, x, blank: blank))
        }
        #expect(worst2 < -0.05, "\(worst2): an inscribed 24-gon cuts inside")
    }

    // MARK: The baluster

    /// Every cutting point of the roughing and the finish is on or outside what the drawn profile allows for its bit, and
    /// the finish follows it within its tolerance; nothing cuts inside the clearances; the stubs stay whole.
    @Test func theBalusterCutsTheProfileAndNothingInsideIt() throws {
        let p = try Self.edgeCase("baluster-round") { Self.baluster() }
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        let blank = try #require(p.stock.rotary)
        let s = try Self.surface(p)
        #expect(job.toolpaths.map(\.name) == ["Baluster – roughing", "Baluster"])
        let rough = try #require(job.toolpaths.first), finish = try #require(job.toolpaths.last)
        let sheetR = blank.topRadius
        // Roughing: the end mill's flat bottom stays its allowance clear of the profile.
        let roughGouge = Self.worstGouge(Self.tipSamples(rough, sheetRadius: sheetR), profile: s.profile, R: Self.endMill.radius,
                                         flat: true, allowance: RotaryRoughParams.defaultAllowance, blank: blank)
        #expect(roughGouge.depth >= -0.001, "roughing \(roughGouge.depth) mm at X \(roughGouge.x)")
        // Finish: never inside the profile.
        let samples = Self.tipSamples(finish, sheetRadius: sheetR)
        let finishGouge = Self.worstGouge(samples, profile: s.profile, R: Self.ball.radius, flat: false, allowance: 0, blank: blank)
        #expect(finishGouge.depth >= -0.001, "finish \(finishGouge.depth) mm at X \(finishGouge.x)")
        // And it follows it: round each station the lowest tip is within the tolerances of the floor.
        // (Layers above the surface, where the roughing's end mill couldn't reach a cove's bottom, are higher; the spiral
        // that follows the surface is the lowest pass at each station.)
        // Twice the flattening tolerance (the envelope), the facets, the split allowance the surface is grown by
        // (`TurningGenerator`), the float allowance, and 0.01 for the drop-cutter's sampling.
        let slack = 2 * 0.01 + 0.005 + (0.01 + 0.005) + TurnedProfile.floatAllowance * 2 + 0.01
        var far = 0, stations = 0
        let lo = s.profile.minX + Self.ball.radius + 1, hi = s.profile.maxX - Self.ball.radius - 1
        var lowest: [Int: Double] = [:]
        for t in Self.tipSamples(finish, sheetRadius: sheetR, step: 0.5) where t.x > lo && t.x < hi {
            let k = Int((t.x / 0.5).rounded())
            let d = t.r - Self.tipFloor(s.profile, t.x, R: Self.ball.radius, flat: false, blank: blank)
            lowest[k] = min(lowest[k] ?? .infinity, d)
        }
        var farX: [Double] = []
        for (k, d) in lowest.sorted(by: { $0.key < $1.key }) {
            stations += 1
            if d > slack { far += 1; if farX.count < 400 { farX.append(Double(k) * 0.5) } }
        }
        #expect(stations > 100)
        #expect(far == 0, "\(far) of \(stations) stations left more than \(slack) mm: \(lowest.values.sorted().suffix(3))")
        // Clearances: the cutter's edge stays between the jaw face plus 0.5" and the far end less 0.5".
        for tp in job.toolpaths {
            let ext = try #require(tp.cuttingExtents)
            #expect(ext.min.x - tp.tool.radius >= 1.5.inch - 1e-6 && ext.max.x + tp.tool.radius <= 11.5.inch + 1e-6, "\(tp.name)")
        }
        try GoldenPostTests.check(GoldenPostTests.post(p, job.toolpaths), golden: "turned-baluster-mach4")
    }

    /// The radial simulation of the whole job: no cell inside the profile, and the stubs left at the blank's size.
    @Test func theSimulatedBalusterIsTheProfile() throws {
        let p = try Self.edgeCase("baluster-round") { Self.baluster() }
        let job = CAMEngine.generate(p)
        let blank = try #require(p.stock.rotary)
        let s = try Self.surface(p)
        var session = SimulationSession(toolpaths: job.toolpaths.filter { !$0.isEmpty }, stock: p.stock, rapidRate: 5000, cellSize: 0.5)
        session.runToEnd()
        let grid = try #require(session.radialGrid)
        var inside = 0, cutStub = 0, checked = 0
        for c in 0..<grid.columns {
            let x = grid.originX + Double(c) * grid.cellSize
            for j in stride(from: 0, to: grid.rows, by: 4) {
                let r = Double(grid.radii[j * grid.columns + c])
                checked += 1
                if let drawn = s.profile.radius(at: x), r < drawn - 0.002 { inside += 1 }
                if x < s.profile.minX - 0.5 || x > s.profile.maxX + 0.5, r < Double(grid.initial[j]) - 0.002 { cutStub += 1 }
            }
        }
        #expect(checked > 1000)
        #expect(inside == 0, "\(inside) cells inside the profile")
        #expect(cutStub == 0, "\(cutStub) stub cells cut")
        #expect(blank.grip == 1.inch)
    }

    /// The post: inverse time round the blank and back to units per minute after, no move asking A for more than the
    /// turn speed; with Reversed only the A words change sign.
    @Test func theBalusterPostsInInverseTimeAndReversedOnlyFlipsA() throws {
        let p = Self.baluster()
        let job = CAMEngine.generate(p)
        let gcode = String(decoding: GoldenPostTests.post(p, job.toolpaths), as: UTF8.self)
        let lines = gcode.split(whereSeparator: \.isNewline).map(String.init)
        let firstG93 = try #require(lines.firstIndex { $0.contains("G93") })
        let firstAFeed = try #require(lines.firstIndex { $0.hasPrefix("G01") && $0.contains(" A") || $0.hasPrefix("G93 G01") })
        #expect(firstG93 <= firstAFeed)
        let lastG93 = try #require(lines.lastIndex { $0.contains("G93") })
        let lastG94 = try #require(lines.lastIndex { $0.contains("G94") })
        #expect(lastG94 > lastG93)
        let over = RotaryTurnSpeedTests.turnRates(RotaryTurnSpeedTests.feedMoves(gcode)).filter { $0.rate > RotaryAxis.nominalTurnSpeed + 1 }
        #expect(over.isEmpty, "\(over.prefix(3).map(\.line))")
        #expect(gcode.contains("X ZERO = JAW FACE"))

        var reversed = p
        reversed.machine.rotary?.reversed = true
        let flipped = String(decoding: GoldenPostTests.post(reversed, CAMEngine.generate(reversed).toolpaths), as: UTF8.self)
        func strip(_ s: String) -> [String] {
            s.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("(") }.map { line in
                line.split(separator: " ").filter { !$0.hasPrefix("A") }.joined(separator: " ")
            }
        }
        func aWords(_ s: String) -> [Double] {
            s.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("(") }.flatMap { line in
                line.split(separator: " ").filter { $0.hasPrefix("A") }.compactMap { Double($0.dropFirst()) }
            }
        }
        #expect(strip(gcode) == strip(flipped))
        let a0 = aWords(gcode), a1 = aWords(flipped)
        #expect(a0.count == a1.count && !a0.isEmpty)
        #expect(zip(a0, a1).allSatisfy { abs($0 + $1) < 0.0015 }, "only the A signs flip")
    }

    @Test func theBalusterPostsForGrblHAL() throws {
        var p = Self.baluster()
        ControllerPostTests.controller(.grblHAL, units: .inch)(&p)
        p.machine.rotary = RotaryAxis()
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        var post = try #require(PostProcessors.post(for: p, date: GoldenPostTests.date) as? GenericGCodePost)
        post.timeZone = TimeZone(identifier: "UTC")!
        // grblHAL here has no tool changer: a file per tool, the roughing then the finish.
        let files = post.files(job.toolpaths)
        #expect(files.count == 2)
        for (i, f) in files.enumerated() {
            try GoldenPostTests.check(Data(f.gcode.utf8), golden: "turned-baluster-grblhal-\(i + 1)")
            let issues = GCodeCheck.run(f.gcode, toolpaths: f.toolpaths, project: p, dialect: post.dialect).filter { $0.severity == .error }
            #expect(issues.isEmpty, "\(issues.map(\.text))")
        }
    }

    /// A restart part way through the finish repeats the full file's moves after the approach, A included.
    @Test func aRestartPartWayThroughTheFinishMatchesTheFullFile() throws {
        let p = Self.baluster()
        let job = CAMEngine.generate(p)
        let r = try RestartTests.restart(p, job: job, Restart.Request(toolpath: 1, start: .pass(3)))
        #expect(RestartTests.errors(r.issues).isEmpty, "\(r.issues.map(\.text))")
        #expect(RestartTests.sameMovesAfterTheApproach(r, project: p).isEmpty)
    }

    // MARK: Other parts

    /// A square-bar table leg with a pommel drawn on its faces: the pommel stays square (uncut), and Checks says so.
    @Test func theTableLegsPommelStaysSquare() throws {
        let p = try Self.edgeCase("table-leg-square-pommel") {
            Self.job("Table leg", shape: .squareBar, length: 10.inch, grip: 0.75.inch, profile: Self.tableLegInches())
        }
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        #expect(job.issues.contains { $0.severity == .info && $0.message.hasPrefix("Left uncut from X") && $0.message.contains("stays square") },
                "\(job.issues.map(\.message))")
        var session = SimulationSession(toolpaths: job.toolpaths.filter { !$0.isEmpty }, stock: p.stock, rapidRate: 5000, cellSize: 0.5)
        session.runToEnd()
        let grid = try #require(session.radialGrid)
        var cut = 0
        for c in 0..<grid.columns {
            let x = grid.originX + Double(c) * grid.cellSize
            guard x > 1.5.inch + Self.ball.radius + 0.5, x < 4.3.inch - Self.ball.radius - 0.5 else { continue }
            for j in 0..<grid.rows where grid.radii[j * grid.columns + c] < grid.initial[j] - 0.002 { cut += 1 }
        }
        #expect(cut == 0, "\(cut) pommel cells cut")
        try GoldenPostTests.check(GoldenPostTests.post(p, job.toolpaths), golden: "turned-table-leg-mach4")
    }

    /// A metric candlestick, finish only, in rings, posted for LinuxCNC in millimetres.
    @Test func theCandlestickFinishesInRingsForLinuxCNC() throws {
        let p = try Self.edgeCase("candlestick-mm") {
            var p = Self.job("Candlestick", diameter: 50, length: 200, grip: 25, units: .mm, profile: Self.candlestickMM(), scale: 1,
                             rough: false, finish: RotaryFinishParams(pattern: .rings, stepoverFraction: 0.15))
            ControllerPostTests.controller(.linuxCNC, units: .mm)(&p)
            p.machine.rotary = RotaryAxis()
            return p
        }
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        #expect(job.toolpaths.count == 1)
        let blank = try #require(p.stock.rotary)
        let s = try Self.surface(p)
        let g = Self.worstGouge(Self.tipSamples(job.toolpaths[0], sheetRadius: blank.topRadius), profile: s.profile,
                                R: Self.ball.radius, flat: false, allowance: 0, blank: blank)
        #expect(g.depth >= -0.001, "\(g.depth) at X \(g.x)")
        var post = try #require(PostProcessors.post(for: p, date: GoldenPostTests.date) as? GenericGCodePost)
        post.timeZone = TimeZone(identifier: "UTC")!
        try GoldenPostTests.check(Data(try #require(post.files(job.toolpaths).first).gcode.utf8), golden: "turned-candlestick-linuxcnc-mm")
    }

    /// Held in the chuck alone (no tailstock), the tailstock clearance may be 0, and a long thin part is warned of at 6:1.
    @Test func withNoTailstockTheClearanceMayBeZeroAndSlendernessIsWarned() throws {
        let p = try Self.edgeCase("no-tailstock") {
            Self.job("Knob", length: 8.inch, grip: 1.inch, profile: [Vec2(2.0, 0.4), Vec2(7.5, 0.35), Vec2(8.0, 0.5)], tailstock: 0,
                     noTailstock: true)
        }
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("held in the chuck alone") }, "\(job.issues.map(\.message))")
        // With a tailstock, a clearance of 0 is refused.
        var withTailstock = p
        withTailstock.machine.rotary?.fixtures = nil
        #expect(Self.errors(CAMEngine.generate(withTailstock)).contains { $0.message.contains("tailstock clearance is 0") })
    }

    // MARK: Import

    /// The profile drawn as a DXF in inches and in millimetres imports in its unit and turns into the same toolpaths;
    /// the millimetre drawing with no unit in it reads as inches and is refused as bigger than the blank, naming the unit.
    @Test func aDXFProfileImportsInItsUnitAndTurnsTheSame() throws {
        func turned(_ file: String) throws -> (ImportedFile, JobResult) {
            var p = Self.job("Baluster", profile: [])
            p.shapes = []
            let imported = try p.importFile(at: Self.edgeCases.appendingPathComponent(file), options: ImportOptions(placement: .keep))
            let profileID = try #require(imported.shapeIDs.first)
            if case var .turning(t) = p.operations[0].kind {
                t.profileID = profileID
                p.operations[0].kind = .turning(t)
                p.operations[0].shapeIDs = [profileID]
            }
            return (imported, CAMEngine.generate(p))
        }
        let (inFile, inJob) = try turned("baluster-profile-in.dxf")
        let (mmFile, mmJob) = try turned("baluster-profile-mm.dxf")
        #expect(inFile.unit == .inch && inFile.unitSource == .file)
        #expect(mmFile.unit == .mm && mmFile.unitSource == .file)
        #expect(Self.errors(inJob).isEmpty && Self.errors(mmJob).isEmpty, "\(inJob.issues.map(\.message)) \(mmJob.issues.map(\.message))")
        // The same profile to well under a micron (the millimetre file's numbers are rounded to 6 decimals), so the same
        // part: the cutting range agrees, and each is checked against its own profile like any turning.
        var pIn = Self.job("Baluster", profile: []), pMM = pIn
        pIn.shapes = []; pMM.shapes = []
        let a = try pIn.importFile(at: Self.edgeCases.appendingPathComponent("baluster-profile-in.dxf"), options: ImportOptions(placement: .keep))
        let b = try pMM.importFile(at: Self.edgeCases.appendingPathComponent("baluster-profile-mm.dxf"), options: ImportOptions(placement: .keep))
        let lineIn = try #require(pIn.shapes.first { $0.id == a.shapeIDs.first }?.polylines().first)
        let lineMM = try #require(pMM.shapes.first { $0.id == b.shapeIDs.first }?.polylines().first)
        #expect(lineIn.count == lineMM.count)
        let apart = zip(lineIn.points, lineMM.points).map { ($0 - $1).length }.max() ?? .infinity
        #expect(apart < 1e-4, "\(apart) mm apart")
        let extIn = inJob.toolpaths.compactMap(\.cuttingExtents), extMM = mmJob.toolpaths.compactMap(\.cuttingExtents)
        #expect(extIn.count == extMM.count)
        #expect(zip(extIn, extMM).allSatisfy { abs($0.min.x - $1.min.x) < 0.01 && abs($0.max.x - $1.max.x) < 0.01 })
        let (noUnit, refusedJob) = try turned("baluster-profile-mm-no-units.dxf")
        #expect(noUnit.unitSource == .assumed)
        let refused = Self.errors(refusedJob).first { $0.message.hasPrefix("The profile is bigger than the blank") }
        #expect(refused?.message.contains("check the unit it was read in") == true, "\(refusedJob.issues.map(\.message))")
    }

    // MARK: Refusals

    static func refusal(_ name: String, contains text: String, cutsNothing empty: Bool = true, make: () -> Project) throws {
        let p = try edgeCase(name, make: make)
        let job = CAMEngine.generate(p)
        let found = errors(job).filter { $0.message.contains(text) }
        #expect(!found.isEmpty, "\(name): \(job.issues.map(\.message))")
        let opID = p.operations[0].id
        let cutsNothing = job.toolpaths.filter { $0.sourceOperationID == opID }.allSatisfy { $0.isEmpty }
        if empty { #expect(cutsNothing, "\(name) cuts nothing") }
        #expect(job.hasErrors, "\(name): post refuses it")
    }

    @Test func profilesThatCantBeTurnedAreRefused() throws {
        let b = Self.balusterInches()
        try Self.refusal("crosses-axis", contains: "crosses the blank's centreline") {
            Self.job("Crosses the axis", profile: [Vec2(2, 0.5), Vec2(5, -0.3), Vec2(8, 0.5)])
        }
        try Self.refusal("touches-axis", contains: "touches the blank's centreline") {
            Self.job("Touches the axis", profile: [Vec2(2, 0.5), Vec2(5, 0), Vec2(8, 0.5)])
        }
        try Self.refusal("doubles-back", contains: "runs back along the blank") {
            Self.job("Doubles back", profile: [Vec2(2, 0.5), Vec2(5, 0.6), Vec2(4.5, 0.8), Vec2(8, 0.5)])
        }
        try Self.refusal("bigger-than-blank", contains: "bigger than the blank") {
            Self.job("Bigger than the blank", profile: [Vec2(2, 0.5), Vec2(5, 1.2), Vec2(8, 0.5)])
        }
        try Self.refusal("corners-only-square-bar", contains: "bigger than the blank") {
            Self.job("Corners only", shape: .squareBar, profile: [Vec2(2, 1.2), Vec2(8, 1.2)])
        }
        try Self.refusal("longer-than-blank", contains: "runs past an end of the blank") {
            Self.job("Longer than the blank", profile: [Vec2(2, 0.5), Vec2(12.5, 0.5)])
        }
        try Self.refusal("inside-chuck-clearance", contains: "inside the chuck clearance") {
            Self.job("Inside the chuck clearance", profile: [Vec2(1.2, 0.5)] + b.dropFirst())
        }
        try Self.refusal("inside-tailstock-clearance", contains: "inside the tailstock clearance") {
            Self.job("Inside the tailstock clearance", profile: b + [Vec2(11.8, 0.7)])
        }
        try Self.refusal("grip-unset", contains: "Enter Held in chuck") { Self.job("Grip unset", grip: nil, profile: b) }
        try Self.refusal("closed-profile", contains: "has to be an open line") {
            var p = Self.job("Closed profile", profile: b)
            let stock = p.stock
            p.shapes = [Self.profileShape(b.map { Vec2($0.x * 25.4, $0.y * 25.4) } + [Vec2(11.inch, 0.2.inch), Vec2(2.inch, 0.2.inch)],
                                          stock: stock, id: Self.id(1), closed: true)]
            return p
        }
        try Self.refusal("two-profiles", contains: "separate vectors") {
            var p = Self.job("Two profiles", profile: b)
            let axis = p.stock.height / 2
            p.shapes = [DesignShape(id: Self.id(1), name: "Profile", kind: .paths([
                Polyline([Vec2(2.inch, axis + 12), Vec2(5.inch, axis + 12)], closed: false),
                Polyline([Vec2(6.inch, axis + 12), Vec2(9.inch, axis + 12)], closed: false),
            ]), position: Vec2(0, 0))]
            return p
        }
        try Self.refusal("shorter-than-bit", contains: "shorter than the") {
            // Between the jaw-face clearance (1.5") and a cutter's radius past it: no room for the cutter's centre.
            Self.job("Shorter than the bit", profile: [Vec2(1.5, 0.6), Vec2(1.6, 0.6)])
        }
    }

    /// A controller that can't feed a turning blank (plain Grbl, no A) is refused, as 3D rotary is.
    @Test func aControllerWithoutInverseTimeIsRefused() throws {
        // The job is refused (the toolpaths are still drawn): Grbl can't write the A moves.
        try Self.refusal("grbl-no-g93", contains: "has no A axis", cutsNothing: false) {
            var p = Self.job("Plain Grbl", profile: Self.balusterInches())
            ControllerPostTests.controller(.grbl, units: .inch)(&p)
            p.machine.rotary = RotaryAxis()
            return p
        }
    }

    // MARK: Planted gouges

    /// A finish toolpath with one cutting point moved 0.1 mm toward the axis: the oracle finds exactly that move.
    @Test func aPlantedPointInsideTheProfileIsCaught() throws {
        let p = Self.baluster()
        let job = CAMEngine.generate(p)
        let blank = try #require(p.stock.rotary)
        let s = try Self.surface(p)
        var finish = try #require(job.toolpaths.last)
        // A feed move ending on a level stretch of the profile (within 0.1 mm of it), a third of the way through those: not one passing over a
        // stub, which is far enough clear that 0.1 mm lower is still clear (#324).
        let onProfile = finish.motions.indices.filter { i in
            let e = finish.motions[i].end
            return finish.motions[i].kind == .feed && e.x > s.profile.minX && e.x < s.profile.maxX
                && Self.ballClearance(s.profile, x: e.x, r: blank.topRadius + e.z, R: Self.ball.radius) < 0.1
                // ...where the profile is nearly level across the ball, so 0.1 mm toward the axis is 0.1 mm into it.
                && abs((s.profile.radius(at: e.x - Self.ball.radius) ?? 0) - (s.profile.radius(at: e.x + Self.ball.radius) ?? 1)) < 0.01
        }
        let mid = try #require(onProfile.dropFirst(onProfile.count / 3).first)
        var m = finish.motions[mid]
        m.end.z -= 0.1
        finish.motions[mid] = m
        let g = Self.worstGouge(Self.tipSamples(finish, sheetRadius: blank.topRadius), profile: s.profile, R: Self.ball.radius,
                                flat: false, allowance: 0, blank: blank)
        #expect(g.depth < -0.05, "\(g.depth)")
        #expect(abs(g.x - m.end.x) < 1, "found at X \(g.x), planted at \(m.end.x)")
    }

    /// The inscribed mesh (vertices on the circle, few segments) planted in place of the circumscribed one: the finish
    /// cuts inside the profile and the oracle says by about r(1 − cos(π/24)).
    @Test func aPlantedInscribedMeshIsCaught() throws {
        let p = Self.baluster()
        let blank = try #require(p.stock.rotary)
        let planted = try Self.surface(p, inscribed: true, segments: 24)
        guard case let .turning(params) = p.operations[0].kind else { return }
        var finish = params.finish
        finish.startX = 3.0.inch
        finish.endX = 4.0.inch
        let ctx = GenerationContext(stock: p.stock, machine: p.machine, units: p.displayUnits)
        let tp = Rotary3DGenerator.generate(op: p.operations[0], params: finish, shapes: [planted.shape], context: ctx)
        let g = Self.worstGouge(Self.tipSamples(tp, sheetRadius: blank.topRadius), profile: planted.profile, R: Self.ball.radius,
                                flat: false, allowance: 0, blank: blank)
        #expect(g.depth < -0.05, "\(g.depth)")
    }

    /// A range that forgets the cutter's radius: the output check refuses it.
    @Test func aPlantedRangeIntoTheClearanceIsCaught() throws {
        let p = Self.baluster()
        let job = CAMEngine.generate(p)
        let finish = try #require(job.toolpaths.last)
        let ext = try #require(finish.cuttingExtents)
        // The envelope as if the cutter's centre, not its edge, had to stay clear.
        let envelope = (ext.min.x)...(ext.max.x)
        #expect(TurningGenerator.envelopeError(finish, envelope: envelope, units: .inch) != nil)
        #expect(TurningGenerator.envelopeError(finish, envelope: 1.5.inch...11.5.inch, units: .inch) == nil)
    }

    // MARK: Format

    @Test func aSavedTurningRoundTripsAndRaisesTheFormat() throws {
        let p = try GoldenPostTests.savedProject("turned-profile-v36", make: Self.baluster)
        #expect(p.formatVersion == 36)
        #expect(p == Self.baluster())
        #expect(try Project.decode(p.encoded()) == p)
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        try GoldenPostTests.check(GoldenPostTests.post(p, job.toolpaths), golden: "decoded-turned-profile-v36")
        #expect(Project.currentFormatVersion >= 36)
    }

    @Test func theSetupSheetDescribesTheTurnedPart() throws {
        let p = Self.baluster()
        let html = SetupSheet.html(project: p, job: CAMEngine.generate(p))
        #expect(html.contains("turns a part 9.000 in long and 1.800 in across at most"), "\(html.count)")
        #expect(html.contains("1.000 in of it in the jaws"))
        #expect(html.contains("jog A positive"))
    }
}
