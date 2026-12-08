import Foundation
import Testing
@testable import CAMCore

/// #379: wrapped chamfers and edge profiles judged round the blank against their own bit's envelope, stamped along tip
/// paths built from the drawing and their settings (`DeviationTarget.chamferTipPaths`, `edgeProfileTipPaths`), never
/// from the generators. An edge profile's waste side isn't compared (`edgeWaste`, counted and named). Fixtures in
/// `Fixtures/deviation/wrapped` (listed in its README).
struct RotaryWrappedChamferTests {
    typealias W = RotaryWrappedDeviationTests

    static func blank(diameter: Double) throws -> Project {
        var p = try W.blank()
        p.stock.rotary?.diameter = diameter
        p.stock.height = .pi * diameter
        p.stock.thickness = diameter / 2
        return p
    }

    static func formTool(_ project: String, _ op: String) throws -> Tool {
        try #require(try RotaryDeviationTests.copy("projects/\(project)").operations.first { $0.name == op }).tool
    }

    static func chamfer(_ side: ChamferParams.Side = .outside, edge: ChamferParams.Edge = .top, width: Double = 3.175, start: Double = 0,
                        sharp: Bool = false, overcut: Double? = nil) -> OperationKind {
        .chamfer(ChamferParams(side: side, edge: edge, width: width, startDepth: start, sharpCorners: sharp, overcut: overcut))
    }

    /// A chamfered box on a blank of `diameter`.
    static func box(_ name: String, diameter: Double = 50, kind: OperationKind = chamfer(), tool: Tool = W.tool(6),
                    corner: Double = 3, at y: Double? = nil) throws -> Project {
        try W.fixture(name) {
            var p = try blank(diameter: diameter)
            W.add(&p, "Chamfer", kind, tool: 1, shape: W.rect("Box", 40, 16, at: Vec2(150, y ?? p.stock.height / 2), corner: corner))
            p.operations[p.operations.count - 1].tool = tool
            return p
        }
    }

    static func outside() throws -> Project { try box("chamfer-outside") }
    static func smallBlank() throws -> Project { try box("chamfer-small-blank", diameter: 25) }
    static func v60() throws -> Project { try box("chamfer-v60", tool: W.tool(5)) }
    static func acrossSeam() throws -> Project { try box("chamfer-across-seam", at: 0) }

    static func shape(_ name: String, _ pts: [Vec2]) -> DesignShape {
        DesignShape(name: name, kind: .paths([Polyline(pts, closed: true)]), position: .zero)
    }

    static let lShape = [Vec2(130, 70), Vec2(170, 70), Vec2(170, 80), Vec2(145, 80), Vec2(145, 95), Vec2(130, 95)]

    /// Sharp corners on an L (an inside corner on an outside chamfer, and the reverse inside it) and a hexagon on both
    /// sides with an overcut.
    static func sharp() throws -> Project {
        try W.fixture("chamfer-sharp") {
            var p = try blank(diameter: 50)
            W.add(&p, "L outside", chamfer(.outside, width: 2.54, start: 1.27, sharp: true), tool: 6, shape: shape("L", lShape))
            let l2 = lShape.map { Vec2($0.x - 80, $0.y) }
            W.add(&p, "L inside", chamfer(.inside, width: 2.54, start: 1.27, sharp: true), tool: 6, shape: shape("L2", l2))
            let hex = (0..<6).map { k in Vec2(230 + 12 * cos(Double(k) * .pi / 3), 78.5 + 12 * sin(Double(k) * .pi / 3)) }
            W.add(&p, "Hexagon", chamfer(.both, width: 2.54, start: 1.27, sharp: true, overcut: 0.762), tool: 6,
                  shape: shape("Hexagon", hex))
            return p
        }
    }

    /// A pocket, then a chamfer round its floor's edge.
    static func bottomOfPocket() throws -> Project {
        try W.fixture("chamfer-bottom-pocket") {
            var p = try blank(diameter: 50)
            let s = W.rect("Pocket", 40, 16, at: Vec2(150, p.stock.height / 2))
            p.shapes.append(s)
            p.operations.append(CAMOperation(name: "Pocket", kind: W.pocket(3), shapeIDs: [s.id], tool: W.tool(1)))
            p.operations.append(CAMOperation(name: "Chamfer", kind: chamfer(.inside, edge: .bottom, start: 3), shapeIDs: [s.id],
                                             tool: W.tool(6)))
            return p
        }
    }

    static func coveForm() throws -> Project {
        try box("chamfer-cove-form", diameter: 76, kind: chamfer(width: 6.35), tool: try formTool("chamfer-v19", "Cove chamfer"))
    }

    /// A roundover round a 76 mm blank's raised panel; `holes` adds a window and profiles its edge too; `leads` gives
    /// the passes arc leads.
    static func roundover(_ name: String, holes: Bool = false, leads: Bool = false, passes: Int = 1) throws -> Project {
        try W.fixture(name) {
            var p = try blank(diameter: 76)
            let tool = try formTool("edge-profile-v18", "Round over, stepped")
            var e = EdgeProfileParams(edges: holes ? .both : .outside)
            e.passCount = passes
            e.leads = leads ? LeadSettings(kind: .arc, radius: 4, length: 6) : nil
            var s = W.rect("Panel", 80, 50, at: Vec2(150, p.stock.height / 2), corner: 8)
            if holes {
                let outer = s.polylines(tolerance: 0.01)
                let window = W.rect("Window", 30, 16, at: Vec2(150, p.stock.height / 2), corner: 4).polylines(tolerance: 0.01)
                s = DesignShape(name: "Frame", kind: .paths(outer + window.map { $0.reversed }), position: .zero)
            }
            p.shapes.append(s)
            p.operations.append(CAMOperation(name: "Roundover", kind: .edgeProfile(e), shapeIDs: [s.id], tool: tool))
            return p
        }
    }

    /// `edge-roundover` with a 30 × 50 mm Part B `gap` mm right of the panel, a 16 × 30 mm recess in it pocketed 3 mm
    /// deep with the 1/4" end mill (#398 tryout): the roundover's Ø38 bit cuts into B.
    static func neighbour(gap: Int) throws -> Project {
        try W.fixture("edge-roundover-part-b-\(gap)") {
            var p = try roundover("edge-roundover")
            let x = 190 + Double(gap) + 15, y = p.stock.height / 2
            p.shapes.append(W.rect("Part B", 30, 50, at: Vec2(x, y)))
            W.add(&p, "Recess", W.pocket(3), tool: 1, shape: W.rect("Recess", 16, 30, at: Vec2(x, y)))
            return p
        }
    }

    // MARK: Correct jobs compare clean

    /// Each correct job: no gouge, nothing left out, its chamfer or edge profile judged.
    @Test(arguments: ["chamfer-outside", "chamfer-small-blank", "chamfer-v60", "chamfer-across-seam", "chamfer-sharp",
                      "chamfer-bottom-pocket", "chamfer-cove-form", "edge-roundover", "edge-roundover-passes",
                      "edge-roundover-holes", "edge-roundover-leads"])
    func comparesClean(_ name: String) throws {
        let p: Project = switch name {
        case "chamfer-outside": try Self.outside()
        case "chamfer-small-blank": try Self.smallBlank()
        case "chamfer-v60": try Self.v60()
        case "chamfer-across-seam": try Self.acrossSeam()
        case "chamfer-sharp": try Self.sharp()
        case "chamfer-bottom-pocket": try Self.bottomOfPocket()
        case "chamfer-cove-form": try Self.coveForm()
        case "edge-roundover": try Self.roundover(name)
        case "edge-roundover-passes": try Self.roundover(name, passes: 3)
        case "edge-roundover-holes": try Self.roundover(name, holes: true)
        default: try Self.roundover(name, leads: true)
        }
        #expect(!CAMEngine.generate(p).issues.contains { $0.severity == .error })
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(name): \(c.report.lines(units: .mm))")
        #expect(c.target.excludedCut == 0 && c.report.wrappedNotJudged == nil, "\(name): \(c.report.lines(units: .mm))")
        #expect(c.target.designCells > 0)
        if name.hasPrefix("edge") {
            #expect((c.report.edgeWasteCells ?? 0) > 0)
            #expect(c.report.lines(units: .mm).contains { $0.contains("cells on the waste side of an edge profile's edges that no other toolpath designs") })
        } else {
            #expect(c.report.edgeWasteCells == nil)
        }
    }

    /// A form-bit chamfer on both sides of a bottom edge: the generator refuses it (a form bit can't rise on both sides
    /// of one vector), so it cuts nothing, and its tip paths are empty. Nothing is left out or named. The refusal is an
    /// error (#401): `post` refuses the job rather than writing it without the chamfer.
    @Test func aFormChamferOnBothSidesOfABottomEdgeCutsNothing() throws {
        let cove = try Self.formTool("chamfer-v19", "Cove chamfer")
        let p = try W.fixture("chamfer-form-bottom-both") {
            var p = try Self.blank(diameter: 76)
            let s = W.rect("Slot", 60, 20, at: Vec2(150, p.stock.height / 2))
            p.shapes.append(s)
            p.operations.append(CAMOperation(name: "Pocket", kind: W.pocket(6), shapeIDs: [s.id], tool: W.tool(10)))
            p.operations.append(CAMOperation(name: "Cove both", kind: Self.chamfer(.both, edge: .bottom, width: 3, start: 6),
                                             shapeIDs: [s.id], tool: cove))
            return p
        }
        let square = [Polyline([Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)], closed: true)]
        #expect(DeviationTarget.chamferTipPaths(ChamferParams(side: .both, edge: .bottom, width: 3), tool: cove, area: square).isEmpty)
        let job = CAMEngine.generate(p)
        #expect(job.toolpaths.first { $0.name == "Cove both" }?.isEmpty ?? true)
        #expect(job.issues.contains { $0.severity == .error && $0.message.contains("can't rise on both sides of one vector") },
                "\(job.issues)")
        let c = try RotaryDeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty && c.target.excludedCut == 0 && c.report.wrappedNotJudged == nil,
                "\(c.report.lines(units: .mm))")
    }

    // MARK: A wrong toolpath against the right design

    /// Generates `wrong`'s toolpaths and compares them with `right`'s design: the gouge, if any, round the blank.
    static func wrongAgainstRight(_ right: Project, _ wrong: Project) throws -> RotaryDeviationTests.Compared {
        try RotaryDeviationTests.compare(right, toolpaths: CAMEngine.generate(wrong).toolpaths)
    }

    static func edited(_ p: Project, _ op: String, _ change: (inout CAMOperation) -> Void) throws -> Project {
        var q = p
        let k = try #require(q.operations.firstIndex { $0.name == op })
        change(&q.operations[k])
        return q
    }

    static func chamferParams(_ op: CAMOperation) -> ChamferParams? { if case let .chamfer(c) = op.kind { c } else { nil } }

    @Test func aChamferTooWideIsAGouge() throws {
        let p = try Self.outside()
        let wrong = try Self.edited(p, "Chamfer") { op in if var c = Self.chamferParams(op) { c.width += 0.5; op.kind = .chamfer(c) } }
        let c = try Self.wrongAgainstRight(p, wrong)
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(c.report.hasGouge && g.deviation < -0.3 && g.toolpath == "Chamfer", "\(g)")
    }

    @Test func aChamferStartedTooDeepIsAGouge() throws {
        let p = try Self.outside()
        let wrong = try Self.edited(p, "Chamfer") { op in if var c = Self.chamferParams(op) { c.startDepth += 0.5; op.kind = .chamfer(c) } }
        let g = try #require(try Self.wrongAgainstRight(p, wrong).report.gouges.first)
        #expect(g.deviation < -0.3 && g.toolpath == "Chamfer", "\(g)")
    }

    @Test func aChamferOnTheWrongSideIsAGouge() throws {
        let p = try Self.outside()
        let wrong = try Self.edited(p, "Chamfer") { op in if var c = Self.chamferParams(op) { c.side = .inside; op.kind = .chamfer(c) } }
        let g = try #require(try Self.wrongAgainstRight(p, wrong).report.gouges.first)
        #expect(g.deviation < -1 && g.toolpath == "Chamfer", "\(g)")
    }

    /// Sharp corners and rounded ones each cut below the other at the corners, and only there: generated sharp against a
    /// rounded design, the mitre's point runs the tip past the round corner's footprint; generated rounded against a
    /// sharp design, the round join's cone takes the crest off a hip a mitre leaves crisp.
    @Test func sharpCornersAgainstRoundedOnesGougeAtTheCorners() throws {
        let sharp = try Self.sharp()
        var rounded = sharp
        for k in rounded.operations.indices {
            if var c = Self.chamferParams(rounded.operations[k]) { c.sharpCorners = false; rounded.operations[k].kind = .chamfer(c) }
        }
        let corners = sharp.shapes.flatMap { $0.polylines(tolerance: 0.01).flatMap(\.points) }
        for (right, wrong) in [(rounded, sharp), (sharp, rounded)] {
            let c = try Self.wrongAgainstRight(right, wrong)
            #expect(c.report.hasGouge && c.report.gouges.count > 3, "\(c.report.lines(units: .mm))")
            let along = c.report.gouges.filter { g in !corners.contains { hypot(g.x - $0.x, g.y - $0.y) < 8 } }
            #expect(along.isEmpty, "\(along)")
        }
    }

    @Test func anEdgeProfileTooDeepIsAGouge() throws {
        let p = try Self.roundover("edge-roundover")
        let wrong = try Self.edited(p, "Roundover") { op in
            if case var .edgeProfile(e) = op.kind { e.depth = e.depth(for: op.tool) + 0.5; op.kind = .edgeProfile(e) }
        }
        let g = try #require(try Self.wrongAgainstRight(p, wrong).report.gouges.first)
        #expect(g.deviation < -0.3 && g.toolpath == "Roundover", "\(g)")
    }

    /// The panel drawn 0.5 mm smaller all round: the roundover cuts 0.5 mm into the right drawing's part.
    @Test func anEdgeProfileIntoThePartIsAGouge() throws {
        let p = try Self.roundover("edge-roundover")
        var wrong = p
        let k = try #require(wrong.shapes.firstIndex { $0.name == "Panel" })
        wrong.shapes[k].kind = .rectangle(width: 79, height: 49, cornerRadius: 7.5)
        let g = try #require(try Self.wrongAgainstRight(p, wrong).report.gouges.first)
        #expect(g.deviation < -0.3 && g.toolpath == "Roundover", "\(g)")
    }

    /// The roundover's bit cuts into a neighbouring part within its waste side's reach (#398 tryout): its waste has no
    /// say there, so the part keeps its own design and the cut is a gouge, named on the roundover, at every gap.
    @Test(arguments: [5, 10, 15, 20]) func anEdgeProfileIntoANeighbourIsAGouge(_ gap: Int) throws {
        let c = try RotaryDeviationTests.compare(try Self.neighbour(gap: gap))
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(c.report.hasGouge && g.toolpath == "Roundover" && g.x > 190 + Double(gap) - 1 && g.deviation < -1, "\(g)")
        // The panel's own side still compares clean: every gouge is in Part B.
        #expect(c.report.gouges.allSatisfy { $0.x > 190 + Double(gap) - 1 }, "\(c.report.gouges)")
        #expect((c.report.edgeWasteCells ?? 0) > 0)
    }

    /// A profile's lead band doesn't hide a neighbouring part either: a dent in Part B's recess wall, inside the band
    /// where the boss's leads may go, is found.
    @Test func aProfilesLeadBandDoesntHideANeighbour() throws {
        let p = try W.fixture("profile-leads-part-b") {
            var p = try W.blank()
            W.add(&p, "Boss", W.profile(.outside, 5, leads: LeadSettings(), entry: EntrySettings(kind: .ramp, rampLength: 25)), tool: 1,
                  shape: W.rect("Boss", 40, 20, at: Vec2(80, 78.54)))
            p.shapes.append(W.rect("Part B", 20, 20, at: Vec2(118, 78.54)))
            W.add(&p, "Recess", W.pocket(2), tool: 1, shape: W.rect("Recess", 8, 8, at: Vec2(118, 78.54)))
            return p
        }
        let clean = try RotaryDeviationTests.compare(p)
        #expect(clean.summary.gouges.isEmpty && (clean.report.leadCells ?? 0) > 0, "\(clean.report.lines(units: .mm))")
        let dented = try RotaryDeviationTests.compare(p) { g in
            RotaryDeviationTests.dent(&g, x: 110, degrees: 0, to: Double(g.radius) - 1.5)
        }
        let g = try #require(dented.report.gouges.first, "\(dented.report.lines(units: .mm))")
        #expect(abs(g.x - 110) < 1 && g.deviation < -1, "\(g)")
    }

    /// One chamfer move dipped 1 mm and back: found and named.
    @Test func aChamferMoveDippedIsFoundAndNamed() throws {
        let p = try Self.outside()
        var toolpaths = CAMEngine.generate(p).toolpaths
        let k = try #require(toolpaths.firstIndex { $0.name == "Chamfer" })
        var tp = toolpaths[k]
        let i = try #require(tp.motions.indices.first { tp.motions[$0].kind == .feed && tp.motions[$0].end.z < -3 })
        let e = tp.motions[i].end
        tp.motions.insert(contentsOf: [.feed(Vec3(e.x, e.y, e.z - 1), 100), .feed(e, 100)], at: i + 1)
        toolpaths[k] = tp
        let c = try RotaryDeviationTests.compare(p, toolpaths: toolpaths)
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -0.5 && g.toolpath == "Chamfer", "\(g)")
    }

    // MARK: The command line

    /// A chamfered box beside a panel cut at a −0.5 mm allowance: `--fail-on-gouge` exits 1 and names the panel; the
    /// clean chamfer exits 0. Summary and JSON golden for the roundover with leads.
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func theCommandLine() throws {
        _ = try Self.outside()
        _ = try Self.roundover("edge-roundover-leads", leads: true)
        _ = try W.fixture("chamfer-panel-cut-into") {
            var p = try Self.outside()
            W.add(&p, "Panel", W.profile(.outside, 3, allowance: -0.5), tool: 1,
                  shape: W.rect("Panel", 40, 30, at: Vec2(60, p.stock.height / 2)))
            return p
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("wrapped-chamfer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let bad = try CLIImportTests.run(["sim", "deviation/wrapped/chamfer-panel-cut-into.nativecam", "--deviation", "--fail-on-gouge"],
                                         out: out)
        #expect(bad.status == 1 && bad.text.contains("\"Panel\""), "\(bad.text)")
        for gap in [5, 10, 15, 20] {
            _ = try Self.neighbour(gap: gap)
            let b = try CLIImportTests.run(["sim", "deviation/wrapped/edge-roundover-part-b-\(gap).nativecam", "--deviation", "--fail-on-gouge"],
                                           out: out)
            #expect(b.status == 1 && b.text.contains("\"Roundover\""), "\(gap) mm: \(b.text)")
        }
        let clean = try CLIImportTests.run(["sim", "deviation/wrapped/chamfer-outside.nativecam", "--deviation", "--fail-on-gouge"], out: out)
        #expect(clean.status == 0, "\(clean.text)")
        let t = try CLIImportTests.run(["sim", "deviation/wrapped/edge-roundover-leads.nativecam", "--deviation",
                                        "--deviation-report", "<out>/e.json"], out: out)
        #expect(t.status == 0, "\(t.text)")
        try CLIImportTests.checkText(DeviationTests.scrubbed(t.text), golden: "deviation-wrapped-edge-cli.txt")
        try CLIImportTests.checkText(String(decoding: Data(contentsOf: out.appendingPathComponent("e.json")), as: UTF8.self),
                                     golden: "deviation-wrapped-edge-report.json")
    }
}
