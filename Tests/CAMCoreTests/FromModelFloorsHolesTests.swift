import Foundation
import Testing
@testable import CAMCore

/// 2.5D toolpaths from a 3D model, part 3 (#180): its flat floors as Pockets and its round holes as Drills, with
/// depths that follow the model (`followsModel`, format 38). Every derived toolpath on every fixture passes the gouge
/// gate; no hole is cut larger than its chosen size; no depth is deeper than its floor; planted gouges are refused.
@Suite struct FromModelFloorsHolesTests {
    typealias Live = FromModelLiveTests
    static var id: (Int) -> UUID { Live.id }
    static let endMill = Live.endMill
    static let eighth = ToolLibrary.starter.tool(number: 2)! // 1/8" upcut
    /// A 3/16" drill: it fits the cabinet side's 5 mm shelf-pin holes (as cut, the clearance off) within 5%.
    static let drill = Tool(id: id(901), number: 11, name: "3/16\" Drill", shape: .drill, fluteCount: 2, diameter: 0.1875.inch, fluteLength: 40,
                             includedAngle: 118, cutting: CuttingData(spindleRPM: 6000, feedRate: 600, plungeRate: 300, stepdown: 5,
                                                                       stepoverFraction: 0.5))

    /// `p` with its model's outline, floors and holes (and their toolpaths), with fixed IDs.
    static func derived(_ p: Project, size: DerivedFeature.HoleSize = .inscribed, tool: Tool = endMill, drill: Tool? = nil,
                        toolpaths: Bool = true) -> (Project, DeriveResult) {
        var q = p
        let r = q.deriveFromModel(id(2), DeriveRequest(outline: true, floors: true, holes: true, holeSize: size, toolpaths: toolpaths,
                                                      tool: tool, drillTool: drill))
        var n = 10
        for old in r.added + r.operations {
            let new = id(n)
            n += 1
            for i in q.shapes.indices where q.shapes[i].id == old { q.shapes[i].id = new }
            for i in q.operations.indices {
                if q.operations[i].id == old { q.operations[i].id = new }
                q.operations[i].shapeIDs = q.operations[i].shapeIDs.map { $0 == old ? new : $0 }
            }
        }
        return (q, r)
    }

    static func shapes(_ p: Project, _ match: (DerivedFeature.Feature) -> Bool) -> [DesignShape] {
        p.shapes.filter { $0.derived.map { match($0.feature) } == true }
    }

    static func isFloor(_ f: DerivedFeature.Feature) -> Bool { if case .floor = f { true } else { false } }
    static func isHoles(_ f: DerivedFeature.Feature) -> Bool { if case .holes = f { true } else { false } }

    static let fixtures = ["apron-mortises.stl", "faceted-holes.stl", "draft-pocket.stl", "faceted-floor.stl", "overhang-lip.stl",
                           "dovetail-undercut.stl", "test-block.stl", "cabinet-side.3mf"]

    // MARK: What it makes

    @Test func floorsAndHolesOfTheTestBlock() throws {
        let (p, r) = Self.derived(try Live.job("test-block.stl"))
        let floors = Self.shapes(p, Self.isFloor), holes = Self.shapes(p, Self.isHoles)
        // The dado (6 mm) and the mortise (12 mm); the blind hole's own floor is drilled, not pocketed.
        #expect(floors.count == 2)
        #expect(holes.count == 2)
        // The dado is 6 mm wide: the 1/4" bit can't enter it, so it gets no pocket, which is said once (#322 tryout, 5).
        let pockets = p.operations.compactMap { op -> Double? in if case let .pocket(pp) = op.kind { pp.depth.cutDepth } else { nil } }
        #expect(pockets.count == 1 && abs(pockets[0] - 12) < 1e-6, "\(pockets)")
        #expect(r.warnings.filter { $0.contains("too narrow for T1") }.count == 1 && r.warnings.contains { $0.hasPrefix("Not pocketed:") },
                "\(r.warnings)")
        // The toolpaths come before the cut-out, and the cut-out is last.
        #expect(p.operations.last?.name == "Cut out Block")
        #expect(r.notes.contains { $0.contains("inside corners") })
        #expect(p.formatVersion == 38)
    }

    /// Each hole is cut no larger than its chosen size less the clearance; holes no bit fits are listed (Q4), and
    /// openings that aren't round or straight are listed, not drilled.
    @Test func holesAreNeverCutLargerThanTheirSize() throws {
        for size in DerivedFeature.HoleSize.allCases {
            let job = try Live.job("faceted-holes.stl")
            let (p, r) = Self.derived(job, size: size, tool: Self.eighth)
            let model = try #require(p.shape(id: Self.id(2)))
            let found = try #require(ModelFeatures.analyse(model))
            for s in Self.shapes(p, Self.isHoles) {
                guard case let .holes(_, d, _, _) = s.derived!.feature else { continue }
                for loop in s.polylines() {
                    let c = loop.bounds.center
                    // A counterbore and its hole share a centre: match the size too.
                    let hole = try #require(found.holes.first { h in
                        h.isHole && h.centre.distance(to: c) < 0.01 && abs(d - h.diameter(size)) <= max(0.01, 0.005 * d)
                    })
                    let r = loop.points.map { $0.distance(to: c) }.max()!
                    #expect(r <= hole.diameter(size) / 2 - s.derived!.clearance + 1e-6, "\(s.name): \(r) vs \(hole.diameter(size) / 2)")
                }
            }
            #expect(r.warnings.contains { $0.contains("6 sides") }, "\(r.warnings)")
            #expect(r.warnings.contains { $0.contains("isn't straight along Z") || $0.contains("isn't round") })
            if size == .vertex { #expect(r.warnings.contains { $0.contains("Use --hole-size inscribed") }, "\(r.warnings)") }
        }
        // The cabinet side's 5 mm shelf-pin holes: smaller than the 1/4" bit, listed, not drilled.
        let (cab, r) = Self.derived(try Live.job("cabinet-side.3mf", units: .inch))
        #expect(r.warnings.contains { $0.contains("Not drilled: 3 holes") && $0.contains("no bit fits") }, "\(r.warnings)")
        #expect(!cab.operations.contains { if case .drill = $0.kind { true } else { false } })
    }

    @Test func theCutForAHoleSize() {
        // The 3/16" (4.7625 mm) drill fits holes 4.7625 to 5.013 mm.
        #expect(DerivedHoleCut.choose(diameter: 4.9, tool: Self.endMill, drill: Self.drill) == .plunge(Self.drill))
        #expect(DerivedHoleCut.choose(diameter: 5.0, tool: Self.endMill, drill: Self.drill) == .plunge(Self.drill))
        #expect(DerivedHoleCut.choose(diameter: 4.7, tool: Self.endMill, drill: Self.drill) == .skip)
        #expect(DerivedHoleCut.choose(diameter: 5.1, tool: Self.eighth, drill: Self.drill) == .helix(Self.eighth))
        #expect(DerivedHoleCut.choose(diameter: 6.5, tool: Self.endMill, drill: nil) == .plunge(Self.endMill))
        #expect(DerivedHoleCut.choose(diameter: 6.7, tool: Self.endMill, drill: nil) == .helix(Self.endMill))
        #expect(DerivedHoleCut.choose(diameter: 6.0, tool: Self.endMill, drill: nil) == .skip)
    }

    // MARK: The gate on every fixture

    /// Every derived Pocket, Profile and Drill on every fixture: the gate finds nothing past its warning tolerance, the
    /// job has no errors, and no pocket is deeper than its floor's highest point.
    @Test(arguments: fixtures) func everyDerivedToolpathPassesTheGate(_ name: String) throws {
        let (p, _) = Self.derived(try Live.job(name), tool: Self.eighth, drill: Self.drill)
        let model = try #require(p.shape(id: Self.id(2)))
        let found = try #require(ModelFeatures.analyse(model))
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(name): \(job.issues.filter { $0.severity == .error }.map(\.message))")
        for tp in job.toolpaths where !tp.isEmpty {
            let worst = try #require(DerivedModelCheck.worst(tp, models: [model], margin: DerivedModelCheck.warningTolerance))
            #expect(worst.depth <= 0, "\(name) · \(tp.name): \(worst.depth) at \(worst.point)")
        }
        for op in p.operations {
            guard case let .pocket(pp) = op.kind, let s = p.shape(id: op.shapeIDs[0]), case let .floor(h) = s.derived?.feature else { continue }
            let level = try #require(DerivedFeature.level(found, z: model.modelSpec!.designZ(height: h)))
            #expect(pp.depth.cutDepth <= -level.z + 1e-6, "\(name) · \(op.name)")
        }
    }

    // MARK: Following the model

    /// Lowering the model 2 mm into the material lowers every floor's pocket and every blind hole 2 mm; through holes
    /// stay through. Saved, the depth is the refreshed one.
    @Test func depthsFollowTheModel() throws {
        var (p, _) = Self.derived(try Live.job("faceted-holes.stl"), tool: Self.eighth)
        func depths(_ p: Project) -> [UUID: Double] {
            Dictionary(uniqueKeysWithValues: p.operations.compactMap { op -> (UUID, Double)? in
                switch op.kind {
                case let .pocket(pp): (op.id, pp.depth.cutDepth)
                case let .drill(dp) where dp.fromBottom == nil: (op.id, dp.depth)
                default: nil
                }
            })
        }
        let before = depths(p)
        #expect(before.count >= 3)
        let i = p.shapes.firstIndex { $0.id == Self.id(2) }!
        guard case var .model(spec) = p.shapes[i].kind else { Issue.record("no model"); return }
        spec.topOffset += 2
        p.shapes[i].kind = .model(spec)
        let moved = try Project.decode(p.encoded())
        let after = depths(moved)
        #expect(Set(after.keys) == Set(before.keys))
        for (id, d) in after {
            guard let b = before[id] else { continue }
            #expect(abs(d - b - 2) < 1e-6, "\(id): \(d) vs \(b)")
        }
        // A toolpath named for its floor's depth follows it through a save and load (#364): the file holds the refreshed
        // toolpaths, not the ones from before the model moved.
        let names = Dictionary(uniqueKeysWithValues: p.operations.map { ($0.id, $0.name) })
        let renamed = moved.operations.filter { op in names[op.id].map { $0 != op.name } ?? false }
        #expect(!renamed.isEmpty, "\(moved.operations.map(\.name))")
        #expect(moved.operations.map(\.name) == moved.refreshingDerived().operations.map(\.name))
        let job = CAMEngine.generate(moved)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
    }

    /// A floor that's gone from the model (here its stored height edited to one the model hasn't got) is empty, and its
    /// pocket is refused with an error that says so.
    @Test func aVanishedFloorIsRefused() throws {
        var (p, _) = Self.derived(try Live.job("test-block.stl"))
        let i = try #require(p.shapes.firstIndex { Self.isFloor($0.derived?.feature ?? .outline) })
        p.shapes[i].derived?.feature = .floor(height: 3)
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && $0.message.contains("is no longer in") }, "\(job.issues.map(\.message))")
        // What the error says clears it does (#349): making the shapes again doesn't, so it doesn't say to; taking the
        // vanished floor out of the toolpath does.
        let vanished = try #require(p.shapes.first { $0.id == p.shapes[i].id })
        let said = job.issues.first { $0.message.contains("is no longer in") }?.message ?? ""
        #expect(said.contains("Delete this toolpath, or take “") && !said.contains("Make it again"), "\(said)")
        var again = p
        again.deriveFromModel(Self.id(2), DeriveRequest(outline: false, floors: true, tool: Self.endMill))
        #expect(CAMEngine.generate(again).issues.contains { $0.message.contains("is no longer in") })
        var taken = p
        for k in taken.operations.indices { taken.operations[k].shapeIDs.removeAll { $0 == vanished.id } }
        taken.operations.removeAll { $0.shapeIDs.isEmpty }
        #expect(!CAMEngine.generate(taken).issues.contains { $0.message.contains("is no longer in") })
    }

    /// An inch job says the flat angle in degrees, not converted as a length (#349: "tilted under 0.0°").
    @Test func theFlatAngleIsInDegrees() throws {
        var p = try Live.job("nearly-flat.stl", units: .inch)
        let r = p.deriveFromModel(Self.id(2), DeriveRequest(outline: false, floors: true, tool: Self.endMill))
        let tilted = r.warnings.filter { $0.contains("tilted under") }
        #expect(tilted.count == 1 && tilted[0].contains("tilted under \(String(format: "%g", FromModelSettings().flatAngle))°"), "\(r.warnings)")
        #expect(!tilted.contains { $0.contains("0.0°") })
    }

    /// Corner reliefs on a pocket made from a model's floor cut into the model's corners: refused, and the advice says
    /// to turn them off (#349).
    @Test func refusedReliefsSayTurnThemOff() throws {
        var (p, _) = Self.derived(try Live.job("test-block.stl"))
        let k = try #require(p.operations.firstIndex { if case .pocket = $0.kind { true } else { false } })
        guard case var .pocket(pp) = p.operations[k].kind else { return }
        pp.cornerRelief = CornerReliefSettings()
        p.operations[k].kind = .pocket(pp)
        let errors = CAMEngine.generate(p).issues.filter { $0.severity == .error && $0.operation == p.operations[k].name }.map(\.message)
        #expect(errors.contains { $0.contains("into the 3D model") && $0.contains("Turn off its corner reliefs") }, "\(errors)")
    }

    // MARK: Planted gouges

    static func planted(_ which: String) throws -> Project {
        var (p, _) = Self.derived(try Live.job("faceted-holes.stl"), tool: Self.eighth)
        switch which {
        case "deeper":
            // The hexagon socket's pocket cut 0.5 mm below its floor, its depth no longer following the model.
            let k = try #require(p.operations.firstIndex { if case .pocket = $0.kind { true } else { false } })
            guard case var .pocket(pp) = p.operations[k].kind else { break }
            pp.depth.followsModel = nil
            pp.depth.cutDepth += 0.5
            p.operations[k].kind = .pocket(pp)
            p.operations = [p.operations[k]]
        case "vertex":
            // Every vertex-size hole bored at its corner circle, by hand: `from-model` leaves out the groups the check would
            // refuse, so the toolpath is drawn on their shapes directly.
            (p, _) = Self.derived(try Live.job("faceted-holes.stl"), size: .vertex, tool: Self.eighth)
            let vertex = p.shapes.filter { if case .holes(_, _, true, .vertex) = $0.derived?.feature { true } else { false } }
            p.operations = [CAMOperation(id: Self.id(70), name: "Bore at the vertex size",
                                         kind: .drill(DrillParams(depth: p.stock.thickness + 0.5, fromBottom: -0.5, helix: HelixBore())),
                                         shapeIDs: vertex.map(\.id), tool: Self.eighth)]
        default:
            // A blind hole's circle replaced by one 0.3 mm larger, by hand: a gouge in its wall.
            let k = try #require(p.shapes.firstIndex { s in
                if case .holes(_, _, false, _) = s.derived?.feature { true } else { false }
            })
            let loops = p.shapes[k].polylines()
            let grown = loops.map { l in Polyline(l.points.map { l.bounds.center + ($0 - l.bounds.center) * (1 + 0.6 / l.bounds.width) }, closed: true) }
            var plain = p.shapes[k]
            plain.derived = nil
            plain.kind = .paths(grown)
            plain.id = Self.id(99)
            p.shapes.append(plain)
            let op = try #require(p.operations.first { $0.shapeIDs == [p.shapes[k].id] })
            var bigger = op
            bigger.shapeIDs = [p.shapes[k].id, plain.id]
            p.operations = [bigger]
            // The hand-drawn circle is ordinary, not derived; the gate still checks the toolpath against the model.
        }
        return p
    }

    @Test(arguments: ["deeper", "vertex", "wider"]) func plantedGougesAreRefused(_ which: String) throws {
        let p = try Self.planted(which)
        #expect(!p.operations.isEmpty)
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && $0.message.contains("into the 3D model") },
                "\(which): \(job.issues.map(\.message))")
    }

    // MARK: Format

    @Test func floorsAndHolesAreFormat38() throws {
        let outlineOnly = Live.derived(try Live.job("test-block.stl"))
        #expect(outlineOnly.formatVersion == 37)
        let (vectors, _) = Self.derived(try Live.job("test-block.stl"), toolpaths: false)
        #expect(vectors.formatVersion == 38)
        let (p, _) = Self.derived(try Live.job("test-block.stl"))
        #expect(try Project.decode(p.encoded()) == p)
        #expect(Project.currentFormatVersion >= 38)
    }

    // MARK: Goldens

    /// The cabinet side in inches: its outline, both floors, and its shelf-pin holes drilled with a 5 mm drill.
    static func savedProject() throws -> Project {
        var (p, _) = Self.derived(try Live.job("cabinet-side.3mf", units: .inch), drill: Self.drill)
        p.name = "2.5D from a model: floors and holes (format 38)"
        p.notes = "Saved by the first build with floors and holes derived from a model, as format 38."
        return p
    }

    @Test func savedProjectDecodesAndPosts() throws {
        // swiftlint:disable:next force_try
        let p = try GoldenPostTests.savedProject("t16-from-model-v38", make: { try! Self.savedProject() })
        #expect(p.formatVersion == 38)
        #expect(p == (try Self.savedProject()))
        try CutDirectionCatalogTests.checkGolden(p, "decoded-t16-from-model-v38")
    }

    @Test func apronFloorsGolden() throws {
        let (p, _) = Self.derived(try Live.job("apron-mortises.stl"))
        try CutDirectionCatalogTests.checkGolden(p, "t16-apron-floors-mm")
    }

    /// The faceted plate's holes bored on a helix with the 1/8" bit (the counterbore as two). Plunging is in the saved
    /// project (the cabinet side's shelf-pin holes with the 3/16" drill).
    @Test func holesGolden() throws {
        var (bored, _) = Self.derived(try Live.job("faceted-holes.stl"), tool: Self.eighth)
        bored.operations = bored.operations.filter { if case .drill = $0.kind { true } else { false } }
        try CutDirectionCatalogTests.checkGolden(bored, "t16-holes-helical")
    }

    // MARK: Tryout findings (#322)

    /// The setup sheet says pockets and bores come out under-size, and only the cut round the outline over-size; a
    /// pocket's depth follows the model.
    @Test func theSetupSheetSaysWhichWay() throws {
        let (p, _) = Self.derived(try Live.job("faceted-holes.stl"), tool: Self.eighth)
        let sheet = SetupSheet.html(project: p, job: CAMEngine.generate(p))
        let lines = sheet.components(separatedBy: "<li>").filter { $0.contains("follows the 3D model") }
        #expect(lines.contains { $0.hasPrefix("Pocket ") && $0.contains("under-size") && $0.contains("Its depth follows the model's") }, "\(lines)")
        #expect(lines.contains { $0.hasPrefix("Bore ") && $0.contains("under-size") }, "\(lines)")
        #expect(lines.contains { $0.hasPrefix("Cut out ") && $0.contains("over-size") && !$0.contains("under-size") }, "\(lines)")
    }

    /// A depth set by hand on a toolpath that follows the model is put back, and `post` says so: in memory (the app) and
    /// in a file.
    @Test func aDepthPutBackIsSaid() throws {
        var (p, _) = Self.derived(try Live.job("test-block.stl"))
        let k = try #require(p.operations.firstIndex { if case .pocket = $0.kind { true } else { false } })
        guard case var .pocket(pp) = p.operations[k].kind else { return }
        pp.depth.cutDepth = 14
        p.operations[k].kind = .pocket(pp)
        let said = { (job: JobResult) in job.issues.contains { $0.severity == .info && $0.operation == p.operations[k].name
                                                               && $0.message.contains("put back from 14.000 mm to 12.000 mm") } }
        #expect(said(CAMEngine.generate(p)), "\(CAMEngine.generate(p).issues.map(\.message))")
        // In a file: encoding refreshes, so write the hand-set depth into the JSON as an edit would.
        var json = try JSONSerialization.jsonObject(with: try p.encoded()) as! [String: Any]
        var ops = json["operations"] as! [[String: Any]]
        var kind = ops[k]["kind"] as! [String: Any]
        var pocket = (kind["pocket"] as! [String: Any])["_0"] as! [String: Any]
        var depth = pocket["depth"] as! [String: Any]
        depth["cutDepth"] = 14.0
        pocket["depth"] = depth
        kind["pocket"] = ["_0": pocket]
        ops[k]["kind"] = kind
        json["operations"] = ops
        let read = try Project.decode(try JSONSerialization.data(withJSONObject: json))
        #expect(read.depthsPutBack.map(\.name) == [p.operations[k].name])
        #expect(said(CAMEngine.generate(read)))
    }

    /// When the model changes depth, the toolpaths `from-model` named for a floor or holes follow the shapes' new names.
    @Test func toolpathNamesFollowTheDepth() throws {
        var (p, _) = Self.derived(try Live.job("faceted-holes.stl"), tool: Self.eighth)
        let before = p.operations.map(\.name).filter { $0.hasPrefix("Pocket floor") || $0.hasPrefix("Bore holes") }
        #expect(!before.isEmpty)
        let i = p.shapes.firstIndex { $0.id == Self.id(2) }!
        guard case var .model(spec) = p.shapes[i].kind else { return }
        spec.depth -= 4
        p.shapes[i].kind = .model(spec)
        p.refreshDerived()
        for op in p.operations where op.followsModel {
            let shape = try #require(p.shape(id: op.shapeIDs[0]))
            #expect(op.name.hasSuffix(String(shape.name.dropFirst("Block ".count))), "\(op.name) vs \(shape.name)")
        }
        #expect(p.operations.map(\.name) != p.operations.map(\.name).map { _ in "" } && Set(before) != Set(p.operations.map(\.name)))
    }

    /// At the vertex size, hole groups whose facets are too coarse for the gouge check get no toolpath, with a warning to
    /// use the inscribed size, so the job `from-model` writes posts; the rest are bored.
    @Test func vertexHolesTheCheckWouldRefuseAreLeftOut() throws {
        let (p, r) = Self.derived(try Live.job("faceted-holes.stl"), size: .vertex, tool: Self.eighth)
        #expect(r.warnings.contains { $0.contains("Use --hole-size inscribed") }, "\(r.warnings)")
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.filter { $0.severity == .error }.map(\.message))")
        #expect(p.operations.contains { if case .drill = $0.kind { true } else { false } })
    }

    // MARK: Command line

    /// `from-model` with no feature flags makes the outline, floors and holes: the cabinet side with the 1/8" bit (its
    /// shelf-pin holes bored), posted; and the faceted plate with the 1/4" bit, listing what isn't drilled and why.
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func floorsAndHolesOnTheCommandLine() throws {
        let out = try CommandLineTests.folder()
        defer { try? FileManager.default.removeItem(at: out) }
        let target = "projects/cli-import-target.nativecam"
        _ = try CLIImportTests.run(["import", target, "from-model/cabinet-side.3mf", "--true-size", "-o", "<out>/cab.nativecam"], out: out)
        let cab = try CLIImportTests.run(["from-model", "<out>/cab.nativecam", "--bit", "2", "-o", "<out>/cab-d.nativecam"], out: out)
        #expect(cab.status == 0, "\(cab.text)")
        try CLIImportTests.checkText(cab.text, golden: "cli-from-model-cabinet.txt")
        let posted = try CLIImportTests.run(["post", "<out>/cab-d.nativecam", "-o", "<out>/cab.tap"], out: out)
        #expect(posted.status == 0 && !posted.text.contains("into the 3D model"), "\(posted.text)")

        _ = try CLIImportTests.run(["import", target, "from-model/faceted-holes.stl", "--true-size", "-o", "<out>/plate.nativecam"], out: out)
        let plate = try CLIImportTests.run(["from-model", "<out>/plate.nativecam", "--holes", "--hole-size", "vertex",
                                            "-o", "<out>/plate-d.nativecam"], out: out)
        #expect(plate.status == 0, "\(plate.text)")
        try CLIImportTests.checkText(plate.text, golden: "cli-from-model-holes.txt")
        // At the vertex size the groups whose facets are too coarse get no toolpath (from-model says to use the inscribed
        // size), so the job it writes posts.
        #expect(plate.text.contains("Use --hole-size inscribed"))
        let platePosted = try CLIImportTests.run(["post", "<out>/plate-d.nativecam", "-o", "<out>/plate.tap"], out: out)
        #expect(platePosted.status == 0 && !platePosted.text.contains("[error]"), "\(platePosted.text)")
        let bad = try CLIImportTests.run(["from-model", "<out>/plate.nativecam", "--hole-size", "corner", "-o", "<out>/x.nativecam"], out: out)
        #expect(bad.status == 1)
    }

    // MARK: Meeting other features

    /// The derived test block (outline, floors, holes, the 1/8" bit) through every feature it meets, from the command line
    /// with toolpaths numbered from 1: the setup sheet, a restart at the first and at a middle toolpath, an air cut, part
    /// of the job, two sides (and a derived shape refused for copying to side B), tiling, nesting (the shapes follow the
    /// model), Grbl and OpenSBP posts, millimetres, and a model on the rotary blank (refused).
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func derivedJobsMeetOtherFeatures() throws {
        let out = try CommandLineTests.folder()
        defer { try? FileManager.default.removeItem(at: out) }
        func run(_ args: [String]) throws -> CLIImportTests.Transcript { try CLIImportTests.run(args, out: out) }
        func ok(_ args: [String], sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
            let r = try run(args)
            #expect(r.status == 0 && !r.text.contains("into the 3D model"), "\(args.joined(separator: " ")): \(r.text)",
                    sourceLocation: sourceLocation)
            return r.text
        }
        func edit(_ from: String, _ to: String, _ change: (inout Project) -> Void) throws {
            var p = try Project.decode(Data(contentsOf: out.appendingPathComponent(from)))
            change(&p)
            try p.encoded().write(to: out.appendingPathComponent(to))
        }
        // An empty job, so the derived toolpaths are 1 to 5: the floors (1, 2), the holes (3 blind, 4 through), the cut-out (5).
        _ = try ok(["new", "<out>/base.nativecam"])
        _ = try ok(["import", "<out>/base.nativecam", "from-model/test-block.stl", "--true-size", "-o", "<out>/m.nativecam"])
        let made = try ok(["from-model", "<out>/m.nativecam", "--bit", "2", "-o", "<out>/d.nativecam"])
        let order = try Project.decode(Data(contentsOf: out.appendingPathComponent("d.nativecam"))).operations.map(\.name)
        #expect(order.count == 5 && order[0].hasPrefix("Pocket floor 0.2362") && order[2].hasPrefix("Bore holes Ø0.3918")
                && order[4] == "Cut out test-block", "\(order) \(made)")

        // Mach4 (inches), with the setup sheet; restarts at toolpath 1 and at toolpath 3 pass 2; an air cut; toolpaths 2 and 3.
        let full = try ok(["post", "<out>/d.nativecam", "-o", "<out>/d.tap", "--sheet", "<out>/d.html"])
        #expect(full.contains("Generated 5 toolpaths"), "\(full)")
        let sheet = try String(contentsOf: out.appendingPathComponent("d.html"), encoding: .utf8)
        #expect(sheet.contains("Pocket floor 0.4724 in down") && sheet.contains("Bore holes"))
        _ = try ok(["post", "<out>/d.nativecam", "--restart-toolpath", "1", "-o", "<out>/d.tap"])
        _ = try ok(["post", "<out>/d.nativecam", "--restart-toolpath", "3", "--restart-pass", "2", "-o", "<out>/d.tap"])
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("d (restart at toolpath 3 pass 2).tap").path))
        _ = try ok(["post", "<out>/d.nativecam", "--air-cut", "1", "-o", "<out>/d.tap"])
        _ = try ok(["post", "<out>/d.nativecam", "--toolpaths", "2,3", "-o", "<out>/part.tap"])

        // Two sides: the job posts per side; a derived shape isn't copied to side B on its own.
        _ = try ok(["flip", "<out>/d.nativecam", "--axis", "x", "-o", "<out>/flip.nativecam"])
        _ = try ok(["post", "<out>/flip.nativecam", "-o", "<out>/flip.tap"])
        let copy = try ok(["flip", "<out>/flip.nativecam", "--copy-to-other-side", "test-block outline", "-o", "<out>/copy.nativecam"])
        #expect(copy.contains("Skipped “test-block outline”: it follows the 3D model"), "\(copy)")

        // Tiled along Y on a short bed.
        try edit("d.nativecam", "tiled.nativecam") { p in
            p.tiling = TilingSettings(enabled: true, mode: .feedThroughY)
            p.machine.travel.y = 150
        }
        let tiled = try ok(["post", "<out>/tiled.nativecam", "-o", "<out>/tiled.tap"])
        // Tiles with nothing to cut get no file, and the others keep their numbers (#335).
        #expect(tiled.contains("tiled - tile 2 of 5.tap"), "\(tiled)")
        #expect(tiled.contains("have nothing to cut, so no file"), "\(tiled)")

        // Nested: the model moves (here, turns too), and every derived shape follows it.
        _ = try ok(["nest", "<out>/d.nativecam", "-o", "<out>/nest.nativecam"])
        _ = try ok(["post", "<out>/nest.nativecam", "-o", "<out>/nest.tap"])
        let nested = try Project.decode(Data(contentsOf: out.appendingPathComponent("nest.nativecam")))
        let model = try #require(nested.shapes.first { $0.modelSpec != nil })
        var lo = Vec2(.infinity, .infinity), hi = Vec2(-.infinity, -.infinity)
        model.forEachModelTriangle { a, b, c in for q in [a, b, c] { lo = Vec2(min(lo.x, q.x), min(lo.y, q.y)); hi = Vec2(max(hi.x, q.x), max(hi.y, q.y)) } }
        for s in nested.shapes where s.derived != nil {
            let b = s.polylines().bounds
            #expect(b.min.x >= lo.x - 0.1 && b.max.x <= hi.x + 0.1 && b.min.y >= lo.y - 0.1 && b.max.y <= hi.y + 0.1, "\(s.name): \(b)")
        }

        // Grbl (gSender) and OpenSBP.
        for (name, family) in [("grbl", ControllerFamily.grbl), ("sbp", .openSBP)] {
            try edit("d.nativecam", "\(name).nativecam") { p in
                p.machine.controller = ControllerProfile(family: family, sender: family == .grbl ? "gSender" : nil)
                p.machine.model = .custom
            }
            _ = try ok(["post", "<out>/\(name).nativecam", "-o", "<out>/\(name).out"])
        }

        // Millimetres throughout.
        try edit("m.nativecam", "m-mm.nativecam") { p in
            p.displayUnits = .mm
            p.machine.outputUnits = .mm
        }
        let mm = try ok(["from-model", "<out>/m-mm.nativecam", "--bit", "2", "-o", "<out>/d-mm.nativecam"])
        #expect(mm.contains("floor 12.000 mm down") || mm.contains("floor 12.00 mm down"), "\(mm)")
        _ = try ok(["post", "<out>/d-mm.nativecam", "-o", "<out>/d-mm.tap"])

        // A model on the rotary blank: refused.
        _ = try ok(["import", "projects/rotary-finish-v7.nativecam", "from-model/test-block.stl", "-o", "<out>/rot.nativecam"])
        let rot = try run(["from-model", "<out>/rot.nativecam", "--model", "test-block", "-o", "<out>/x.nativecam"])
        #expect(rot.status == 1 && rot.text.contains("on the rotary blank"), "\(rot.text)")
    }

    // MARK: The cut-out and the holes drilled (#346)

    /// The test block's job, made with the 1/4" bit and saved as a fixture: its through hole is bored, so the cut-out
    /// round the outline leaves it out.
    static func drilledThrough() -> Project {
        var (p, _) = derived(try! Live.job("test-block.stl"))
        p.name = "from-model through hole bored, not cut out again (#346)"
        return p
    }

    /// The cut-out leaves out a through hole a drill or bore cuts all the way through, so it isn't milled twice and
    /// doesn't warn that its loop is too short for tabs. A hole nothing drills through stays in it.
    @Test func theCutOutLeavesOutTheHolesDrilled() throws {
        let p = try GoldenPostTests.savedProject("from-model-drilled-holes-346", make: { Self.drilledThrough() })
        #expect(p == Self.drilledThrough())
        let cut = try #require(p.operations.first { $0.name.hasPrefix("Cut out") })
        let outline = try #require(Live.outline(p))
        func loops(_ q: Project) -> Int { q.withoutDrilledHoles(q.shapes(for: cut), for: cut).reduce(0) { $0 + $1.polylines().count } }
        let through = p.operations.filter { op in
            p.shapes(for: op).contains { if case .holes(_, _, true, _) = $0.derived?.feature { true } else { false } }
        }
        #expect(!through.isEmpty, "\(p.operations.map(\.name))")
        #expect(outline.polylines().count > 1 && loops(p) == outline.polylines().count - through.count,
                "\(outline.polylines().count) loops, \(loops(p)) cut")
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        #expect(!job.issues.contains { $0.message.contains("too short for") }, "\(job.issues.map(\.message))")

        // The drill turned off, or stopping short of the bottom: the cut-out cuts the hole again.
        var off = p
        for i in off.operations.indices where through.contains(where: { $0.id == off.operations[i].id }) { off.operations[i].enabled = false }
        #expect(loops(off) == outline.polylines().count)
        var short = p
        for i in short.operations.indices where through.contains(where: { $0.id == short.operations[i].id }) {
            guard case var .drill(d) = short.operations[i].kind else { continue }
            d.fromBottom = nil
            d.depth = 5
            short.operations[i].kind = .drill(d)
        }
        #expect(loops(short) == outline.polylines().count)
    }
}
