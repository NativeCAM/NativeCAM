import Foundation
import Testing
@testable import CAMCore

/// #250 PR 2b: the deviation map on a wrapped rotary job's profiles, pockets, drilled holes and flutes, each judged against
/// its own bit's envelope round the axis, stamped from the drawing (`DeviationTarget.stampWrapped`). Fixtures in
/// `Fixtures/deviation/wrapped` (listed in its README); the command line's summary and JSON report are compared with
/// `Fixtures/golden/deviation-wrapped-*`.
struct RotaryWrappedDeviationTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("deviation/wrapped")

    /// The fixture `name`, written from `make` the first time goldens are updated.
    static func fixture(_ name: String, make: () throws -> Project) throws -> Project {
        let url = dir.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func tool(_ n: Int) -> Tool { ToolLibrary.starter.tool(number: n)! }

    /// The 50 mm wrapped cylinder of `restart/wrapped-rectangle`, with nothing on it.
    static func blank() throws -> Project {
        var p = try RotaryDeviationTests.copy("restart/wrapped-rectangle")
        p.shapes = []
        p.operations = []
        return p
    }

    /// Adds `shape` and an operation cutting it.
    static func add(_ p: inout Project, _ name: String, _ kind: OperationKind, tool n: Int, shape: DesignShape) {
        p.shapes.append(shape)
        p.operations.append(CAMOperation(name: name, kind: kind, shapeIDs: [shape.id], tool: Self.tool(n)))
    }

    static func rect(_ name: String, _ w: Double, _ h: Double, at c: Vec2, corner: Double = 3) -> DesignShape {
        DesignShape(name: name, kind: .rectangle(width: w, height: h, cornerRadius: corner), position: c)
    }

    static func line(_ name: String, _ a: Vec2, _ b: Vec2) -> DesignShape {
        DesignShape(name: name, kind: .paths([Polyline([a, b], closed: false)]), position: .zero)
    }

    static func pocket(_ d: Double) -> OperationKind { .pocket(PocketParams(depth: DepthSettings(cutDepth: d))) }

    static func profile(_ side: CutSide, _ d: Double, allowance: Double = 0, leads: LeadSettings? = nil,
                        entry: EntrySettings = EntrySettings(), finish: ProfileFinishPass? = nil) -> OperationKind {
        .profile(ProfileParams(side: side, direction: .climb, depth: DepthSettings(cutDepth: d), allowance: allowance, entry: entry,
                               leads: leads, finishPass: finish))
    }

    /// A pocket, a raised panel cut round with an outside profile, two drilled holes and a ball-nose flute with ramps,
    /// wrapped round the 50 mm blank.
    static func sign() throws -> Project {
        try fixture("wrapped-sign") {
            var p = try Self.blank()
            p.name = "Wrapped sign"
            Self.add(&p, "Pocket", Self.pocket(4), tool: 1, shape: Self.rect("Pocket", 40, 20, at: Vec2(80, 78.54)))
            Self.add(&p, "Panel", Self.profile(.outside, 3), tool: 1, shape: Self.rect("Panel", 60, 40, at: Vec2(190, 78.54), corner: 6))
            p.shapes += [Vec2(140, 50), Vec2(140, 107)].map { DesignShape(name: "Hole", kind: .circle(radius: 1.6), position: $0) }
            p.operations.append(CAMOperation(name: "Holes", kind: .drill(DrillParams(depth: 6)),
                                             shapeIDs: p.shapes.suffix(2).map(\.id), tool: Self.tool(2)))
            Self.add(&p, "Flute", .fluting(FlutingParams(depth: 3)), tool: 7, shape: Self.line("Flute", Vec2(40, 20), Vec2(260, 20)))
            return p
        }
    }

    // MARK: Correct jobs compare clean

    /// The sign as cut: nothing beyond tolerance, every cut judged (nothing left out), against the 2.5D design.
    @Test func aWrappedSignComparesClean() throws {
        let c = try RotaryDeviationTests.compare(Self.sign())
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        #expect(c.target.excludedCut == 0 && c.report.leadCells == nil && c.report.wrappedNotJudged == nil)
        #expect(c.target.designCells > 0)
        #expect(c.report.against == "2.5D design")
    }

    /// A 1/2" end mill pocketing a 25 mm blank: at the surface the bit reaches 0.31 mm round the blank past where the
    /// flat design puts the wall (R·asin(r/R) against r), more than the half-cell wall margin. The flat design read every
    /// such wall as a full-depth gouge (#250 PR 2b's measurement); the bit's own envelope doesn't.
    @Test func aBigBitOnASmallBlankComparesClean() throws {
        let p = try Self.smallBlank()
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
    }

    static func smallBlank() throws -> Project {
        try fixture("small-blank-big-bit") {
            var p = try Self.blank()
            p.stock.rotary?.diameter = 25
            p.stock.height = .pi * 25
            p.stock.thickness = 12.5
            Self.add(&p, "Pocket", Self.pocket(5), tool: 10, shape: Self.rect("Pocket", 40, 20, at: Vec2(80, 39.27)))
            Self.add(&p, "Window", Self.profile(.inside, 5), tool: 10, shape: Self.rect("Window", 40, 20, at: Vec2(160, 39.27)))
            Self.add(&p, "Boss", Self.profile(.outside, 5), tool: 10, shape: Self.rect("Boss", 40, 20, at: Vec2(240, 39.27)))
            return p
        }
    }

    /// Deep ball-nose and V flutes: round the axis each bit cuts deeper than the flat slope rule says (by about
    /// depth²/R at the groove's edge), which the flat design read as gouges over the whole flute.
    @Test func deepFlutesCompareClean() throws {
        let p = try Self.fixture("deep-flutes") {
            var p = try Self.blank()
            Self.add(&p, "Ball flute", .fluting(FlutingParams(depth: 8)), tool: 7, shape: Self.line("Ball", Vec2(40, 30), Vec2(260, 30)))
            Self.add(&p, "V flute", .fluting(FlutingParams(depth: 6)), tool: 6, shape: Self.line("V", Vec2(40, 110), Vec2(260, 110)))
            return p
        }
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        #expect(c.target.excludedCut == 0)
    }

    /// An outside profile with arc leads and a ramp: the leads go out into the blank past the toolpath, which isn't the
    /// drawing's, so that band is left out and counted; the part's wall and the kerf up to the toolpath are judged.
    @Test func aProfileWithLeadsLeavesItsLeadBandOut() throws {
        let p = try Self.fixture("profile-leads") {
            var p = try Self.blank()
            Self.add(&p, "Boss", Self.profile(.outside, 5, leads: LeadSettings(), entry: EntrySettings(kind: .ramp, rampLength: 25)), tool: 1,
                shape: Self.rect("Boss", 40, 20, at: Vec2(80, 78.54)))
            return p
        }
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        let leads = try #require(c.report.leadCells)
        #expect(leads > 0)
        #expect(c.report.lines(units: .mm).contains { $0.contains("\(leads) cells past a profile's toolpath on the waste side") })
    }

    /// A profile with a positive allowance and a finishing pass, and an inside one with a finish: the roughing runs past
    /// the allowance by the finish's own, and the finish to the allowance.
    @Test func finishedProfilesCompareClean() throws {
        let p = try Self.fixture("profile-finish") {
            var p = try Self.blank()
            Self.add(&p, "Boss", Self.profile(.outside, 5, allowance: 0.5, finish: ProfileFinishPass(allowance: 0.3)), tool: 1,
                shape: Self.rect("Boss", 40, 20, at: Vec2(80, 78.54)))
            Self.add(&p, "Window", Self.profile(.inside, 5, finish: ProfileFinishPass(allowance: 0.3)), tool: 1,
                shape: Self.rect("Window", 40, 20, at: Vec2(190, 78.54)))
            return p
        }
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
    }

    /// A flute across a pocket: whichever is cut first, the design is the same (both stamped on one grid, twice over)
    /// and the job compares clean.
    @Test func crossingCutsHaveTheSameDesignInEitherOrder() throws {
        let p = try Self.fixture("flute-across-pocket") {
            var p = try Self.blank()
            Self.add(&p, "Pocket", Self.pocket(4), tool: 1, shape: Self.rect("Pocket", 40, 20, at: Vec2(80, 78.54)))
            Self.add(&p, "Flute across", .fluting(FlutingParams(depth: 6, ramp: .none)), tool: 7,
                shape: Self.line("Across", Vec2(80, 60), Vec2(80, 100)))
            return p
        }
        var q = p
        q.operations.reverse()
        let a = try RotaryDeviationTests.compare(p), b = try RotaryDeviationTests.compare(q)
        #expect(a.summary.gouges.isEmpty && b.summary.gouges.isEmpty, "\(a.report.lines(units: .mm)) \(b.report.lines(units: .mm))")
        #expect(a.target.z == b.target.z)
    }

    /// A pocket and a raised panel drawn across the sheet's seam (A ±180°): their bands stay continuous round it.
    @Test func aDesignAcrossTheSeamComparesClean() throws {
        let p = try Self.fixture("across-seam") {
            var p = try Self.blank()
            Self.add(&p, "Pocket", Self.pocket(4), tool: 1, shape: Self.rect("Pocket", 40, 20, at: Vec2(80, 2)))
            Self.add(&p, "Panel", Self.profile(.outside, 3), tool: 1, shape: Self.rect("Panel", 40, 20, at: Vec2(200, 155)))
            return p
        }
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
    }

    /// A design drawn at a 44 mm wrap diameter on the 50 mm blank: depths are from the sheet's radius, 3 mm inside the
    /// blank, and the target never stands outside the blank as entered.
    @Test func aWrapDiameterOtherThanTheBlanksComparesClean() throws {
        let p = try Self.fixture("wrap-44-on-50") {
            var p = try Self.blank()
            p.stock.rotary?.wrapDiameter = 44
            p.stock.height = .pi * 44
            p.stock.thickness = 22
            Self.add(&p, "Pocket", Self.pocket(2), tool: 1, shape: Self.rect("Pocket", 40, 20, at: Vec2(80, 69.12)))
            return p
        }
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        #expect(c.target.designCells > 0)
    }

    /// The leg's flutes cut before its 3D finish (`flute-reach/leg-flutes-before-finish`, which `post` refuses: the
    /// collet would bury itself in the wood the finish hasn't taken off yet). The map judges what's cut, not the holder:
    /// the same design as with the flutes after the finish (they're stamped on the leg's target, whatever the order),
    /// and clean.
    @Test func legFlutesCutBeforeTheFinishCompareClean() throws {
        let p = try Self.fixture("leg-flutes-first") { try RotaryDeviationTests.copy("flute-reach/leg-flutes-before-finish") }
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        #expect(c.target.excludedCut == 0 && c.target.designCells > 0)
    }

    // MARK: What isn't judged

    /// A wrapped V-carve beside a pocket: the V-carve isn't judged round the blank (decision P4). Its cells are left out,
    /// counted, and it's named.
    @Test func aVCarveIsLeftOutAndNamed() throws {
        let p = try Self.fixture("vcarve-and-pocket") {
            var p = try Self.blank()
            Self.add(&p, "Pocket", Self.pocket(4), tool: 1, shape: Self.rect("Pocket", 40, 20, at: Vec2(80, 78.54)))
            Self.add(&p, "Lettering", .vcarve(VCarveParams()), tool: 5,
                shape: DesignShape(name: "MW", kind: .text(TextSpec(string: "MW", fontName: "Helvetica-Bold", capHeight: 30)),
                                   position: Vec2(200, 78.54)))
            return p
        }
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        #expect(c.target.excludedCut > 0)
        #expect(c.report.wrappedNotJudged == ["Lettering"])
        #expect(c.report.lines(units: .mm).contains { $0.contains("\"Lettering\"") && $0.contains("V-carves, prisms, chamfers") })
    }

    /// A wrapped job of only a V-carve: nothing judged, refused (the command line's case is in `DeviationTests`).
    @Test func aVCarveAloneIsRefused() throws {
        let p = try Self.fixture("vcarve-only") {
            var p = try Self.blank()
            Self.add(&p, "Lettering", .vcarve(VCarveParams()), tool: 5,
                shape: DesignShape(name: "MW", kind: .text(TextSpec(string: "MW", fontName: "Helvetica-Bold", capHeight: 30)),
                                   position: Vec2(200, 78.54)))
            return p
        }
        #expect(DeviationTarget.refusal(for: p) == .rotary)
    }

    // MARK: Gouges are found

    /// The raised panel cut with a −0.5 mm allowance: its wall is cut into all round, and the gouge is named on it.
    @Test func aNegativeAllowanceIsFoundAlongTheWall() throws {
        var p = try Self.sign()
        let k = try #require(p.operations.firstIndex { $0.name == "Panel" })
        p.operations[k].kind = Self.profile(.outside, 3, allowance: -0.5)
        let c = try RotaryDeviationTests.compare(p)
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -0.3)
        #expect(g.toolpath == "Panel", "\(g)")
    }

    /// A dent in the blank just beside the pocket's long wall, where nothing should cut: found.
    @Test func aDentBesideAPocketWallIsFound() throws {
        let p = try Self.sign()
        // The pocket's wall along X is at sheet Y 88.54; 0.6 mm past it.
        let degrees = (89.14 - p.stock.originPoint.y) / 25 * 180 / .pi
        let c = try RotaryDeviationTests.compare(p) { RotaryDeviationTests.dent(&$0, x: 80, degrees: degrees, to: 24, halfWidth: 1) }
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(abs((g.a ?? 999) - degrees) < 1, "\(g) vs \(degrees)°")
        #expect(g.deviation < -0.5)
    }

    /// The flute's toolpath dipped 1 mm deeper partway: found on the flute's floor, and named.
    @Test func aFluteCutTooDeepIsFoundAndNamed() throws {
        let p = try Self.sign()
        var toolpaths = CAMEngine.generate(p).toolpaths
        let k = try #require(toolpaths.firstIndex { $0.name == "Flute" })
        var tp = toolpaths[k]
        let i = try #require(tp.motions.indices.first { tp.motions[$0].kind == .feed && tp.motions[$0].end.z < -2.9 && tp.motions[$0].end.x > 140 })
        let e = tp.motions[i].end
        tp.motions.insert(contentsOf: [.feed(Vec3(e.x, e.y, e.z - 1), 100), .feed(e, 100)], at: i + 1)
        toolpaths[k] = tp
        let c = try RotaryDeviationTests.compare(p, toolpaths: toolpaths)
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -0.5)
        #expect(abs(g.x - p.stock.workAlong(e.x)) < 1.5, "\(g) vs X \(e.x)")
        #expect(g.toolpath == "Flute", "\(g)")
    }

    // MARK: A wrong toolpath against the right design

    // The target is built from the drawing alone, never with the generators' offset, hole or wrap code, so a generator
    // bug isn't in the target too. Each case generates the toolpaths from a wrong copy of the job (what a generator bug
    // would cut) and compares them with the right job's design: a gouge, which is what `--fail-on-gouge` exits 1 on
    // (`hasGouge`). The command line simulates only a project's own toolpaths (a posted rotary file is #342), so the one
    // a project can carry, a negative allowance, is also checked end to end below.

    /// The raised panel's toolpath offset 0.5 mm too far in, into the part.
    @Test func aToolpathOffsetTooFarInIsAGouge() throws {
        let p = try Self.sign()
        var wrong = p
        let k = try #require(wrong.operations.firstIndex { $0.name == "Panel" })
        wrong.operations[k].kind = Self.profile(.outside, 3, allowance: -0.5)
        let c = try RotaryDeviationTests.compare(p, toolpaths: CAMEngine.generate(wrong).toolpaths)
        #expect(c.report.hasGouge)
        let g = try #require(c.report.gouges.first)
        #expect(g.deviation < -0.3 && g.toolpath == "Panel", "\(g)")
    }

    /// The whole job laid out for a 46 mm wrap and cut on the 50 mm one: every cut lands at the wrong angle round the
    /// blank, by up to 8.7% of its distance from A0.
    @Test func aToolpathWrappedAtTheWrongRadiusIsAGouge() throws {
        let p = try Self.sign()
        let cy = RadialGrid(stock: p.stock, cellSize: nil, maxCells: 10_000).centerY, factor = 25.0 / 23
        func moved(_ q: Vec3) -> Vec3 { Vec3(q.x, cy + (q.y - cy) * factor, q.z) }
        let toolpaths = CAMEngine.generate(p).toolpaths.map { tp -> Toolpath in
            var out = tp
            var motions: [Motion] = []
            tp.forEachMotion { s, m in
                switch m.kind {
                case .rapid: motions.append(.rapid(moved(m.end)))
                case .feed: motions.append(.feed(moved(m.end), m.feed))
                case .dwell: motions.append(m)
                case .arcCW, .arcCCW: motions += m.samples(from: s, maxStep: 0.25).map { .feed(moved($0), m.feed) }
                }
            }
            out.motions = motions
            return out
        }
        let c = try RotaryDeviationTests.compare(p, toolpaths: toolpaths)
        #expect(c.report.hasGouge)
        let g = try #require(c.report.gouges.first)
        #expect(g.deviation < -1, "\(g)")
    }

    /// The pocket cut one step-down (its bit's, 1/8") deeper than drawn.
    @Test func aToolpathOneStepDownTooDeepIsAGouge() throws {
        let p = try Self.sign()
        var wrong = p
        let k = try #require(wrong.operations.firstIndex { $0.name == "Pocket" })
        let step = wrong.operations[k].tool.cutting.stepdown
        wrong.operations[k].kind = Self.pocket(4 + step)
        let c = try RotaryDeviationTests.compare(p, toolpaths: CAMEngine.generate(wrong).toolpaths)
        #expect(c.report.hasGouge)
        let g = try #require(c.report.gouges.first)
        #expect(abs(g.deviation + step) < 0.3 && g.toolpath == "Pocket", "\(g) vs \(step)")
    }

    // MARK: Designs from the drawing, not the bit or the generator's surface (#381, #377)

    /// The sign's two Ø3.2 mm holes drilled with its 1/4" end mill: each comes out the bit's size, and the ring past the
    /// drawn hole is a gouge, named for the drill (#381). The target is the drawn hole, never the bit.
    @Test func aDrillWiderThanItsHolesIsAGouge() throws {
        let p = try Self.fixture("drill-wider-sign") {
            var p = try Self.sign()
            let k = try #require(p.operations.firstIndex { $0.name == "Holes" })
            p.operations[k].tool = Self.tool(1)
            p.name = "Wrapped sign, holes drilled with a bit wider than drawn"
            return p
        }
        #expect(p.operations.first { $0.name == "Holes" }?.tool.diameter == 6.35)
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.report.hasGouge)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "Holes" && g.deviation < -3, "\(g)")
        #expect(c.report.wrappedNotJudged == nil || c.report.wrappedNotJudged?.contains("Holes") == false)
        // The same holes drilled with a bit their size (the sign itself) compare clean (`aWrappedSignComparesClean`).
    }

    /// A drilled point (a rectangle's placement point) has no drawn size, so the drill has no design: not judged, named.
    @Test func aDrillWithNoDrawnSizeIsLeftOutAndNamed() throws {
        var p = try Self.sign()
        let k = try #require(p.shapes.lastIndex { $0.name == "Hole" })
        p.shapes[k].kind = .rectangle(width: 2, height: 2, cornerRadius: 0)
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        #expect(c.report.wrappedNotJudged?.contains("Holes") == true, "\(String(describing: c.report.wrappedNotJudged))")
    }

    /// The fluted leg's flutes follow the leg's model. If the generator's drop-cutter read the surface 1 mm low, the
    /// target doesn't follow it down (#377): the map's own ray cast of the model holds it. Without that floor it would
    /// sit about 1 mm deeper, and a toolpath cut from the same low surface would read clean.
    @Test func aSurfaceThatReadsLowDoesntTakeTheTargetDown() throws {
        let p = try RotaryDeviationTests.fixture("leg-flutes") { try RotaryDeviationTests.copy("flute-reach/leg-flutes-after-finish") }
        let op = try #require(p.operations.first { if case .fluting = $0.kind { return true } else { return false } })
        guard case let .fluting(params) = op.kind, let modelID = params.surfaceModelID else { Issue.record("not a model flute"); return }
        guard case let .success(real) = FlutingGenerator.Surface.make(modelID: modelID, tool: op.tool, project: p, stock: p.stock) else {
            Issue.record("no surface"); return
        }
        // Reading 1 mm low: Z is the radius less the sheet's, so a sheet 1 mm larger reads every point 1 mm lower.
        let low = FlutingGenerator.Surface(name: real.name, flat: nil, rotary: real.rotary, flatProbe: nil, rotaryProbe: real.rotaryProbe,
                                           top: real.top + 1, centreY: real.centreY)
        let floor = try #require(DeviationTarget.wrappedModelFloor(modelID, project: p))
        let line = try #require(p.shapes(for: op).filter { $0.modelSpec == nil }.flatMap { $0.polylines(tolerance: 0.01) }.first)
        func deepest(_ pieces: [DeviationTarget.FluteSweep.Piece]) -> Double { pieces.map { max($0.za, $0.zb) }.max() ?? 0 }
        let right = DeviationTarget.fluteOnModelPieces(line, params: params, surface: real, floor: floor)
        let held = DeviationTarget.fluteOnModelPieces(line, params: params, surface: low, floor: floor)
        let followed = DeviationTarget.fluteOnModelPieces(line, params: params, surface: low)
        #expect(!right.isEmpty && !held.isEmpty && !followed.isEmpty)
        #expect(abs(deepest(held) - deepest(right)) < 0.05, "\(deepest(held)) vs \(deepest(right))")
        #expect(deepest(followed) - deepest(right) > 0.9, "\(deepest(followed)) vs \(deepest(right))")
        // The floor never moves a right surface's target: the drop-cutter rests on the model, at or above it.
        let plain = DeviationTarget.fluteOnModelPieces(line, params: params, surface: real)
        #expect(zip(plain, right).allSatisfy { abs($0.za - $1.za) < 1e-9 && abs($0.zb - $1.zb) < 1e-9 })
        // And a toolpath cut 1 mm deeper, as one cut from that low surface would be, reads as a gouge.
        var wrong = p
        let k = try #require(wrong.operations.firstIndex { $0.id == op.id })
        var deeper = params
        deeper.depth += 1
        wrong.operations[k].kind = .fluting(deeper)
        let c = try RotaryDeviationTests.compare(p, toolpaths: CAMEngine.generate(wrong).toolpaths)
        #expect(c.report.hasGouge, "\(c.report.lines(units: .mm))")
    }

    // MARK: The class rule: never below the true design, but for the bit's own reach (P3)

    /// Beside the pocket's long wall on the small blank: within the bit's own reach round the blank at the surface
    /// (R·asin(r/R) − r = 0.311 mm past the drawn wall, decision P3), the target is cut; a cell past that is the blank's
    /// surface, untouched (half a cell either side of that edge is the wall margin's, not compared). And nowhere is the
    /// target below the cut depth.
    @Test func theTargetStopsWhereTheBitsOwnReachDoes() throws {
        let p = try Self.smallBlank()
        let c = try RotaryDeviationTests.compare(p)
        let t = c.target
        let R = 12.5, r = Self.tool(10).radius
        let sliver = R * asin(r / R) - r
        #expect(abs(sliver - 0.311) < 0.005)
        var inside = 0, outside = 0
        // The pocket at (80, 39.27), 40 × 20: its long wall at sheet Y 49.27, straight from X 63 to 97.
        for row in 0..<t.rows {
            let d = t.origin.y + Double(row) * t.cellSize - 49.27
            guard d > 0, d < 4 else { continue }
            for col in 0..<t.columns {
                let x = t.origin.x + Double(col) * t.cellSize
                guard x > 66, x < 94 else { continue }
                let z = t.z[row * t.columns + col]
                guard z.isFinite else { continue }
                if d < sliver - t.cellSize / 2 { #expect(z < -1, "X \(x), \(d) mm past the wall: \(z)"); inside += 1 }
                if d > sliver + t.cellSize { #expect(abs(z) < 1e-4, "X \(x), \(d) mm past the wall: \(z)"); outside += 1 }
            }
        }
        #expect(inside > 0 && outside > 0)
        #expect(t.z.filter(\.isFinite).allSatisfy { $0 > -5 - 1e-3 })
    }

    // MARK: The command line

    @Test(.enabled(if: CLIImportTests.cliBuilt)) func theSummaryAndReportOfTheWrappedSign() throws {
        _ = try Self.sign()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("wrapped-deviation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["sim", "deviation/wrapped/wrapped-sign.nativecam", "--deviation", "--fail-on-gouge",
                                        "--deviation-report", "<out>/w.json", "--deviation-png", "<out>/w.png"], out: out)
        #expect(t.status == 0, "\(t.text)")
        try CLIImportTests.checkText(DeviationTests.scrubbed(t.text), golden: "deviation-wrapped-sign-cli.txt")
        try CLIImportTests.checkText(String(decoding: Data(contentsOf: out.appendingPathComponent("w.json")), as: UTF8.self),
                                     golden: "deviation-wrapped-sign.json")
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("w.png").path))
    }

    /// The sign with its panel cut at a −0.5 mm allowance: `--fail-on-gouge` exits 1 and names it.
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func theCommandLineFailsOnAWrappedGouge() throws {
        _ = try Self.fixture("panel-cut-into") {
            var p = try Self.sign()
            let k = try #require(p.operations.firstIndex { $0.name == "Panel" })
            p.operations[k].kind = Self.profile(.outside, 3, allowance: -0.5)
            return p
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("wrapped-gouge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["sim", "deviation/wrapped/panel-cut-into.nativecam", "--deviation", "--fail-on-gouge"], out: out)
        #expect(t.status == 1 && t.text.contains("[warning] Gouge:") && t.text.contains("\"Panel\""), "\(t.text)")
    }
}
