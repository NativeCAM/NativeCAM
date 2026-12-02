import Foundation
import simd
import Testing
@testable import CAMCore

/// The CAM test catalog for 2.5D from a 3D model, part 2 (#180): shapes derived from a model that follow it
/// (`DesignShape.derived`, format 37), the gouge gate on their toolpaths (`DerivedModelCheck`), the deviation map
/// judging them against the model, and `nativecam-cli from-model`. The meshes are part 1's (`Fixtures/from-model`).
struct FromModelLiveTests {
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "180B0000-0000-4000-8000-%012d", n))! }
    static let endMill = ToolLibrary.starter.tool(number: 1)! // 1/4" upcut

    /// A part-1 fixture mesh, with a fixed ID.
    static func mesh(_ name: String, id n: Int) throws -> MeshModel {
        let data = try Data(contentsOf: FromModelSectionsTests.url(name))
        var m = name.hasSuffix(".3mf") ? try ThreeMFImporter.import3MF(data: data, name: name).mesh
            : try STLImporter.importSTL(data: data, name: name).mesh
        m.id = id(n)
        return m
    }

    /// A job with `name`'s model at its true size in the middle of 300 × 200 mm (or larger) material, 3/4" thick.
    static func job(_ name: String, units: LengthUnit = .mm, thickness: Double = 0.75.inch) throws -> Project {
        // Each fixture its own mesh ID: the oriented mesh is cached by it.
        let n = FromModelSectionsTests.meshes.firstIndex(of: name).map { 100 + $0 } ?? 1
        let mesh = try mesh(name, id: n)
        let spec = ModelSpec(mesh: mesh, upAxis: .z, depth: 1)
        var s = spec
        s.depth = spec.naturalSize.z
        let width = max(300, (spec.naturalSize.x + 60).rounded(.up)), height = max(200, (spec.naturalSize.y + 60).rounded(.up))
        let model = DesignShape(id: id(2), name: "Block", kind: .model(s), position: Vec2(width / 2, height / 2))
        var machine = MachineProfile.avidPRO6060
        machine.outputUnits = units
        let stock = Stock(width: width, height: height, thickness: thickness, materialName: "MDF", clearanceHeight: 10,
                          plungeHeight: 2, materialKind: .mdf)
        return Project(name: "From model", displayUnits: units, stock: stock, machine: machine, shapes: [model], operations: [])
    }

    /// `p` with the model's outline (and a cut-out round it) and slices at `depths`, with fixed IDs.
    static func derived(_ p: Project, depths: [Double] = [], sections: Bool = false, tool: Tool = endMill) -> Project {
        var q = p
        let r = q.deriveFromModel(id(2), DeriveRequest(outline: true, sliceDepths: depths, sections: sections, tool: tool))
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
        return q
    }

    static func outline(_ p: Project) -> DesignShape? { p.shapes.first { $0.derived?.feature == .outline } }

    // MARK: Format

    @Test func derivedShapesAreFormat37AndNothingElseIs() throws {
        let plain = try Self.job("test-block.stl")
        #expect(plain.formatVersion < DerivedFeature.formatVersion)
        let p = Self.derived(plain, depths: [6])
        #expect(p.formatVersion == 37)
        #expect(Project.demoSign().formatVersion < 37)
        // Read back, it's the same project; a newer format is refused.
        #expect(try Project.decode(p.encoded()) == p)
        let text = String(decoding: try p.encoded(), as: UTF8.self)
        let future = Data(text.replacingOccurrences(of: "\"formatVersion\" : 37", with: "\"formatVersion\" : \(Project.currentFormatVersion + 1)").utf8)
        #expect(throws: (any Error).self) { try Project.decode(future) }
    }

    // MARK: The live link

    /// Moved, turned, scaled, deepened and lowered, the model takes its outline and slices with it, and the cut-out
    /// follows: each time the outline is the model's shadow grown by the clearance, and the slice is at the same
    /// height in the model.
    @Test func derivedShapesFollowTheModel() throws {
        var p = Self.derived(try Self.job("test-block.stl"), depths: [6])
        let heights = p.shapes.compactMap { $0.derived?.feature.height }
        let sliceHeight = try #require(heights.first)
        let edits: [(String, (inout DesignShape) -> Void)] = [
            ("moved", { $0.position = $0.position + Vec2(30, -12) }),
            ("turned", { $0.rotation = 90 }),
            ("scaled", { $0.scale = 0.5 }),
            ("deepened", { if case var .model(s) = $0.kind { s.depth *= 0.5; $0.kind = .model(s) } }),
            ("lowered", { if case var .model(s) = $0.kind { s.topOffset = 2; $0.kind = .model(s) } }),
        ]
        var failures: [String] = []
        for (what, edit) in edits {
            let i = p.shapes.firstIndex { $0.id == Self.id(2) }!
            edit(&p.shapes[i])
            p.refreshDerived()
            let model = p.shapes[i], spec = model.modelSpec!
            let f = ModelFeatures.analyse(model)!
            let grow = 0.01 + DerivedFeature.toolpathAllowance(p.machine)
            let wantOutline = Clipper.offset(f.outline, delta: grow, join: .round, arcTolerance: 0.001)
            let wantSlice = Clipper.offset(f.shadow(above: spec.designZ(height: sliceHeight)), delta: grow, join: .round, arcTolerance: 0.001)
            for s in p.shapes where s.derived != nil {
                let want: [Polyline]
                switch s.derived!.feature {
                case .outline: want = wantOutline
                case .slice: want = wantSlice
                case .section, .floor, .holes: continue
                }
                if s.polylines() != want { failures.append("\(what): \(s.name) didn't follow") }
            }
            // Generating cuts the outline where the model is.
            let job = CAMEngine.generate(p)
            if job.hasErrors { failures.append("\(what): \(job.issues.filter { $0.severity == .error }.map(\.message))") }
            let b = try #require(job.toolpaths.first?.cuttingExtents)
            let mb = model.modelBounds!
            if abs(b.min.x - (mb.min.x - Self.endMill.radius - grow)) > 0.012 { failures.append("\(what): cut-out at \(b.min.x), model at \(mb.min.x)") }
        }
        #expect(failures.isEmpty, "\(failures)")
    }

    /// The loops a file holds are never what's cut when they've gone stale: decoding and generating both work them out
    /// from the model again.
    @Test func staleLoopsAreNeverCut() throws {
        let fresh = Self.derived(try Self.job("test-block.stl"))
        var stale = fresh
        let i = stale.shapes.firstIndex { $0.derived != nil }!
        stale.shapes[i].kind = .paths(stale.shapes[i].polylines().map { $0.transformed(.translation(Vec2(5, 0))) })
        // Generating refreshes them.
        #expect(GoldenPostTests.post(stale) == GoldenPostTests.post(fresh))
        // So does saving (the file holds the model's loops), and reading a file whose loops were edited by hand.
        #expect(try stale.encoded() == fresh.encoded())
        let edited = try JSONEncoder().encode(stale.shapes)
        var json = try #require(JSONSerialization.jsonObject(with: try fresh.encoded()) as? [String: Any])
        json["shapes"] = try JSONSerialization.jsonObject(with: edited)
        let read = try Project.decode(try JSONSerialization.data(withJSONObject: json))
        #expect(read.shapes == fresh.shapes)
    }

    /// The model deleted: its derived shapes are empty, and the cut-out says why and is refused.
    @Test func aDeletedModelLeavesAnErrorNotACut() throws {
        var p = Self.derived(try Self.job("test-block.stl"))
        p.shapes.removeAll { $0.id == Self.id(2) }
        p.refreshDerived()
        #expect(Self.outline(p)?.polylines().isEmpty == true)
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && $0.message.contains("no longer in the job") }, "\(job.issues.map(\.message))")
    }

    // MARK: The gouge gate

    /// The outline's cut-out and a profile round a slice pass the gate with nothing to say.
    @Test func derivedToolpathsPassTheGate() throws {
        var p = Self.derived(try Self.job("test-block.stl"), depths: [6])
        let slice = try #require(p.shapes.first { if case .slice = $0.derived?.feature { true } else { false } })
        p.operations.append(CAMOperation(id: Self.id(30), name: "Round the top 6 mm",
                                         kind: .profile(ProfileParams(side: .outside, direction: .climb, depth: DepthSettings(cutDepth: 6))),
                                         shapeIDs: [slice.id], tool: Self.endMill))
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        #expect(!job.issues.contains { $0.message.contains("into the 3D model") })
        for tp in job.toolpaths {
            let worst = try #require(DerivedModelCheck.worst(tp, models: [p.shape(id: Self.id(2))!], margin: DerivedModelCheck.warningTolerance))
            #expect(worst.depth <= 0, "\(tp.name): \(worst)")
        }
    }

    /// Planted gouges, each a toolpath on derived vectors that cuts the model: an inside profile on the outline, a
    /// pocket of a slice deeper than the slice, and a cut-out with a negative allowance. Each is an error that blocks
    /// posting, and the deviation map finds it too.
    @Test(arguments: ["inside", "pocket", "allowance"])
    func plantedGougesAreRefused(_ which: String) throws {
        let p = Self.planted(which, try Self.job("test-block.stl"))
        let job = CAMEngine.generate(p)
        let errors = job.issues.filter { $0.severity == .error && $0.message.contains("into the 3D model") }
        #expect(!errors.isEmpty, "\(job.issues.map(\.message))")
        #expect(job.hasErrors)
    }

    static func planted(_ which: String, _ base: Project) -> Project {
        var p = derived(base, depths: [6])
        let outline = outline(p)!
        let slice = p.shapes.first { if case .slice = $0.derived?.feature { true } else { false } }!
        switch which {
        case "inside":
            p.operations = [CAMOperation(id: id(40), name: "Inside the outline", kind: .profile(ProfileParams(side: .inside, direction: .climb,
                                                                                                             depth: DepthSettings(cutDepth: 3))),
                                         shapeIDs: [outline.id], tool: endMill)]
        case "pocket":
            p.operations = [CAMOperation(id: id(40), name: "Pocket the slice", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 9))),
                                         shapeIDs: [slice.id], tool: endMill)]
        default:
            if case var .profile(params) = p.operations[0].kind {
                params.allowance = -0.3
                p.operations[0].kind = .profile(params)
            }
        }
        return p
    }

    /// The samples bound the whole move: a straight cut passing a corner of the model 0.001 mm inside the bit's radius,
    /// exactly between two samples 2 mm apart, is still found.
    @Test func theGateCatchesAGougeBetweenSamples() throws {
        let p = try Self.job("test-block.stl")
        let model = try #require(p.shape(id: Self.id(2)))
        let box = try #require(model.modelBounds)
        let r = Self.endMill.radius
        // Along X below the block's lower-left corner, the corner 1 mm along from a sample at the line's start.
        let y = box.min.y - (r - 0.001), z = -3.0
        var b = ToolpathBuilder(stock: p.stock, tool: Self.endMill, startXY: nil)
        b.enter(at: Vec3(box.min.x - 1, y, z))
        b.follow([Vec3(box.min.x + 1, y, z)])
        b.retract()
        let tp = b.build(id: Self.id(50), name: "Planted", tool: Self.endMill, rpm: 18000, warnings: [])
        let worst = try #require(DerivedModelCheck.worst(tp, models: [model], spacing: 2))
        #expect(worst.depth > 1, "\(worst)")
        // And 0.01 mm outside the radius, it's clean.
        var c = ToolpathBuilder(stock: p.stock, tool: Self.endMill, startXY: nil)
        c.enter(at: Vec3(box.min.x - 1, box.min.y - r - 0.01, z))
        c.follow([Vec3(box.min.x + 1, box.min.y - r - 0.01, z)])
        c.retract()
        let clean = try #require(DerivedModelCheck.worst(c.build(id: Self.id(51), name: "Clear", tool: Self.endMill, rpm: 18000, warnings: []),
                                                          models: [model], spacing: 0.25))
        #expect(clean.depth <= 0, "\(clean)")
    }

    // MARK: The deviation map

    /// A job of only derived toolpaths is judged against the model (not refused, not against its own vectors), and the
    /// uncut material over it isn't "left". A planted gouge shows.
    @Test func theDeviationMapJudgesDerivedToolpathsAgainstTheModel() throws {
        let p = Self.derived(try Self.job("test-block.stl"))
        func report(_ p: Project) throws -> DeviationReport {
            let job = CAMEngine.generate(p)
            var sim = MaterialSimulator(stock: p.stock, cellSize: 0.5)
            for tp in job.toolpaths { tp.forEachMotion { s, m in sim.apply(m, from: s, tool: tp.tool) } }
            let target = try DeviationTarget.build(project: p, job: job, grid: sim.grid)
            #expect(target.hasModel)
            #expect(target.kind.contains(.derived))
            let floor = DeviationMap.toleranceFloor(target: target, toolpaths: job.toolpaths, cellSize: 0.5)
            let map = DeviationMap(grid: sim.grid, target: target, tolerance: max(DeviationMap.defaultTolerance(.mm), floor))
            return DeviationReport(map: map, target: target, toleranceFloor: floor, toolpaths: job.toolpaths)
        }
        let clean = try report(p)
        #expect(!clean.hasGouge, "\(clean.gouges)")
        #expect(clean.left == 0, "\(clean.left)")
        let gouged = try report(Self.planted("inside", try Self.job("test-block.stl")))
        #expect(gouged.hasGouge)
    }

    // MARK: Every kind

    enum Expect { case gouge, clean, edgeNote, refused }

    /// One toolpath of a kind on the test block's derived outline (and the model, for 3D kinds), and what the gate says.
    static func kindCase(_ which: String) throws -> (Project, Expect) {
        let base = derived(try job("test-block.stl"))
        let outline = outline(base)!, model = base.shape(id: id(2))!
        let profile = MouldingCatalogTests.shape("Profile", id: id(77), centre: Vec2(25, 25))
        let v90 = ToolLibrary.starter.tool(number: 6)!, ball = ToolLibrary.starter.tool(number: 7)!
        let cases: [String: (OperationKind, [UUID], Tool, Expect)] = [
            "vcarve": (.vcarve(VCarveParams()), [outline.id], v90, .gouge),
            "fluting": (.fluting(FlutingParams(depth: 2)), [outline.id], ball, .gouge),
            "prism": (.prism(PrismParams()), [outline.id], v90, .gouge),
            "rough3D": (.rough3D(Rough3DParams(boundary: .vectors)), [model.id, outline.id], endMill, .clean),
            "finish3D": (.finish3D(Finish3DParams(stepoverFraction: 0.3, boundary: .vectors)), [model.id, outline.id], ball, .clean),
            "finish3D-under": (.finish3D(Finish3DParams(stepoverFraction: 0.3, allowance: -0.1, boundary: .vectors)), [model.id, outline.id],
                               ball, .gouge),
            "moulding": (.moulding(MouldingParams(profileID: profile.id, side: .left, finish: Finish3DParams(stepoverFraction: 0.3))),
                         [profile.id, outline.id], ball, .clean),
            "moulding-into": (.moulding(MouldingParams(profileID: profile.id, side: .right, finish: Finish3DParams(stepoverFraction: 0.3))),
                              [profile.id, outline.id], ball, .gouge),
            "chamfer": (.chamfer(ChamferParams(side: .outside, width: 2)), [outline.id], v90, .edgeNote),
            "edgeProfile": (.edgeProfile(EdgeProfileParams()), [outline.id], EdgeProfileTests.roundover, .edgeNote),
            "rounding": (.rounding(RoundingParams(finishedDiameter: 20, passDepth: 3)), [outline.id], endMill, .refused),
            "rotaryFinish": (.rotaryFinish(RotaryFinishParams()), [outline.id], ball, .refused),
            "rotaryRough": (.rotaryRough(RotaryRoughParams()), [outline.id], endMill, .refused),
            "turning": (.turning(TurningParams(profileID: outline.id, finish: RotaryFinishParams())), [outline.id], ball, .refused),
        ]
        let (kind, ids, tool, expect) = try #require(cases[which])
        var p = base
        if which.hasPrefix("moulding") { p.shapes.append(profile) }
        p.operations = [CAMOperation(id: id(60), name: which, kind: kind, shapeIDs: ids, tool: tool)]
        return (p, expect)
    }

    static let kinds = ["vcarve", "fluting", "prism", "rough3D", "finish3D", "finish3D-under", "moulding", "moulding-into", "chamfer",
                        "edgeProfile", "rounding", "rotaryFinish", "rotaryRough", "turning"]

    /// Every toolpath kind on derived vectors (#180 tryout, finding 1): flat kinds are checked against the model, gouges
    /// refused; chamfers and edge profiles, which shape the part's edge, are noted as not checked; rotary kinds are refused.
    @Test(arguments: kinds) func everyKindOnDerivedVectors(_ which: String) throws {
        let (p, expect) = try Self.kindCase(which)
        let job = CAMEngine.generate(p)
        let messages = job.issues.map(\.message)
        let gouge = job.issues.contains { $0.severity == .error && $0.message.contains("into the 3D model") }
        switch expect {
        case .gouge: #expect(gouge, "\(which): \(messages)")
        case .clean: #expect(!gouge && !messages.contains { $0.contains("can't be checked") }, "\(which): \(messages)")
        case .edgeNote:
            #expect(!gouge && job.issues.contains { $0.severity == .info && $0.message.contains("Not checked against the 3D model") },
                    "\(which): \(messages)")
        case .refused:
            #expect(job.issues.contains { $0.severity == .error && $0.message.contains("can't be checked against the 3D model") },
                    "\(which): \(messages)")
        }
        #expect(DerivedModelCheck.coverage(p.operations[0]) == (expect == .edgeNote ? .edge : expect == .refused ? .refused : .checked))
    }

    /// 3D roughing keeps its allowance whatever it's given, so its gouge is planted by hand: its toolpath lowered 1 mm.
    @Test func aRoughingGougeIsFound() throws {
        var (p, _) = try Self.kindCase("rough3D")
        p.operations[0].kind = .rough3D(Rough3DParams(boundary: .material))
        let tp = try #require(CAMEngine.generate(p).toolpaths.first { !$0.isEmpty })
        #expect(DerivedModelCheck.issues(tp, operation: p.operations[0], project: p).errors.isEmpty)
        var lowered = tp
        lowered.motions = tp.motions.map { m in var m = m; if m.kind != .rapid { m.end.z -= 1 }; return m }
        let found = DerivedModelCheck.issues(lowered, operation: p.operations[0], project: p)
        #expect(found.errors.contains { $0.contains("into the 3D model") }, "\(found)")
    }

    /// The error gives how far the bit goes into the model, not the wall's height: the cut-out 0.3 mm inside the
    /// outline goes about 0.3 mm less the clearance into the wall, though the wall is 19 mm tall.
    @Test func theGougeErrorGivesTheOvercut() throws {
        let p = Self.planted("allowance", try Self.job("test-block.stl"))
        let job = CAMEngine.generate(p)
        let error = try #require(job.issues.first { $0.severity == .error && $0.message.contains("into the 3D model") }).message
        let number = try #require(error.split(separator: " ").drop { $0 != "about" }.dropFirst().first.flatMap { Double($0) })
        #expect(number > 0.2 && number < 0.35, "\(error)")
    }

    // MARK: Tryout findings

    /// The test block with its outline (and cut-out), a slice 6 mm down and a profile round the slice.
    static func withSliceProfile(clearance: Double = 0.01) throws -> Project {
        var p = derived(try job("test-block.stl"), depths: [6])
        let slice = p.shapes.first { if case .slice = $0.derived?.feature { true } else { false } }!
        p.operations.append(CAMOperation(id: id(30), name: "Round the top 6 mm",
                                         kind: .profile(ProfileParams(side: .outside, direction: .climb, depth: DepthSettings(cutDepth: 6))),
                                         shapeIDs: [slice.id], tool: endMill))
        return p
    }

    /// A toolpath on side B cutting a derived shape on side A: the error says to move the toolpath or the model, never to
    /// copy the shape, which can't be done (it follows its model).
    @Test func twoSidedErrorDoesntSuggestCopyingADerivedShape() throws {
        var p = try Self.withSliceProfile()
        p.flip = FlipSetup()
        p.operations[1].side = .b
        let job = CAMEngine.generate(p)
        let error = try #require(job.issues.first { $0.message.contains("Is on side B but cuts") }).message
        #expect(error.contains("made from the 3D model") && !error.contains("copy-to-other-side"), "\(error)")
        let outline = try #require(Self.outline(p))
        #expect(p.copyToOtherSide([outline.id]).isEmpty)
        #expect(outline.mirrored(across: p.flip!.mirrorLine(stock: p.stock)) == nil)
    }

    /// Toolpaths on one model's derived shapes aren't each other's parts: a slice profile isn't refused against the outline's
    /// cut-out when their clearances differ. Running it again with a new clearance gives every shape of the model that one.
    @Test func oneModelsShapesDontRefuseEachOther() throws {
        var p = try Self.withSliceProfile()
        let i = try #require(p.shapes.firstIndex { $0.derived?.feature == .outline })
        p.shapes[i].derived?.clearance = 0.05 * 25.4
        var job = CAMEngine.generate(p)
        #expect(!job.issues.contains { $0.message.contains("so it cuts into that part") }, "\(job.issues.map(\.message))")
        #expect(!job.hasErrors, "\(job.issues.filter { $0.severity == .error }.map(\.message))")

        var q = try Self.withSliceProfile()
        let r = q.deriveFromModel(Self.id(2), DeriveRequest(outline: true, clearance: 0.05, tool: Self.endMill))
        let slice = try #require(q.shapes.first { if case .slice = $0.derived?.feature { true } else { false } })
        #expect(slice.derived?.clearance == 0.05 && r.reclearanced == [slice.id], "\(r)")
        job = CAMEngine.generate(q)
        #expect(!job.hasErrors, "\(job.issues.filter { $0.severity == .error }.map(\.message))")
    }

    /// The re-test's repro (#291, finding A): a 40 × 40 mm part 8.5 mm past the model's edge, and a shoulder round the
    /// slice with a 3 mm allowance run first, which reaches into it. In its own cut-out (`control`) or in the same cut-out as
    /// the derived outline (`mixed`), the part is protected: the shoulder is refused either way. Only the part along the
    /// derived outline is left out for toolpaths on the same model.
    static func mixedCutOut(_ mixed: Bool) throws -> Project {
        var p = try withSliceProfile()
        let small = DesignShape(id: id(80), name: "Small part", kind: .rectangle(width: 40, height: 40, cornerRadius: 0),
                                position: Vec2(150, 140 + 8.5 + 20))
        p.shapes.append(small)
        if mixed {
            p.operations[0].shapeIDs.append(small.id)
        } else {
            p.operations.append(CAMOperation(id: id(81), name: "Cut out small part",
                                             kind: .profile(ProfileParams(side: .outside, direction: .climb,
                                                                          depth: DepthSettings(cutDepth: p.stock.thickness + 0.5, fromBottom: -0.5))),
                                             shapeIDs: [small.id], tool: endMill))
        }
        var shoulder = p.operations.remove(at: 1)
        if case var .profile(params) = shoulder.kind {
            params.allowance = 3
            shoulder.kind = .profile(params)
        }
        shoulder.name = "Shoulder round slice"
        p.operations.insert(shoulder, at: 0)
        p.name = mixed ? "Mixed cut-out (#291 re-test A)" : "Separate cut-outs (#291 re-test A, control)"
        return p
    }

    @Test(arguments: [false, true]) func aPartInTheSameCutOutAsTheOutlineStaysProtected(_ mixed: Bool) throws {
        let name = mixed ? "t16-mixed-cutout-v37" : "t16-mixed-cutout-control-v37"
        // swiftlint:disable:next force_try
        let p = try GoldenPostTests.savedProject(name, make: { try! Self.mixedCutOut(mixed) })
        #expect(p == (try Self.mixedCutOut(mixed)))
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && $0.operation == "Shoulder round slice" && $0.message.contains("so it cuts into that part") },
                "\(name): \(job.issues.map(\.message))")
        // Without the small part the shoulder and the cut-out (same model) don't refuse each other.
        var alone = p
        alone.shapes.removeAll { $0.id == Self.id(80) }
        alone.operations = alone.operations.filter { $0.id != Self.id(81) }.map { op in
            var op = op
            op.shapeIDs.removeAll { $0 == Self.id(80) }
            return op
        }
        #expect(!CAMEngine.generate(alone).issues.contains { $0.message.contains("so it cuts into that part") })
    }

    /// Asking for a slice at a new depth on a model that hasn't changed adds a slice; the one already there, and its
    /// toolpath, stay where they are (#291 re-test, finding B).
    @Test func aNewSliceDepthAddsASlice() throws {
        var p = try Self.withSliceProfile()
        let before = try #require(p.shapes.first { if case .slice = $0.derived?.feature { true } else { false } })
        let r = p.deriveFromModel(Self.id(2), DeriveRequest(outline: false, sliceDepths: [12], tool: Self.endMill))
        #expect(r.moved.isEmpty && r.added.count == 1, "\(r)")
        #expect(p.shape(id: before.id)?.derived == before.derived)
        #expect(p.operations.contains { $0.shapeIDs == [before.id] })
    }

    /// The gouge error's advice fits the kind: a V-carve is told to choose a toolpath that stays outside the vectors, a
    /// 3D finish to keep its allowance at 0 or more (#291 re-test, finding C).
    @Test func theGougeAdviceFitsTheKind() throws {
        for (which, words) in [("vcarve", "choose a toolpath that stays outside them"), ("finish3D-under", "Keep its allowance at 0 or more")] {
            let (p, _) = try Self.kindCase(which)
            let error = CAMEngine.generate(p).issues.first { $0.severity == .error && $0.message.contains("into the 3D model") }?.message ?? ""
            #expect(error.contains(words), "\(which): \(error)")
        }
    }

    /// When the model changes depth, a slice's name and layer follow its depth, and asking for a slice at the old depth
    /// again moves that slice back (ID and toolpaths kept) rather than adding a second.
    @Test func slicesFollowAndMoveBack() throws {
        var p = try Self.withSliceProfile()
        let sliceID = try #require(p.shapes.first { if case .slice = $0.derived?.feature { true } else { false } }).id
        let i = try #require(p.shapes.firstIndex { $0.id == Self.id(2) })
        guard case var .model(spec) = p.shapes[i].kind else { Issue.record("no model"); return }
        spec.depth = 12
        p.shapes[i].kind = .model(spec)
        p.refreshDerived()
        let renamed = try #require(p.shape(id: sliceID))
        #expect(!renamed.name.contains("6.000 mm") && renamed.name.hasSuffix(" down") && renamed.layer.hasPrefix("From model · Slice "),
                "\(renamed.name) · \(renamed.layer)")
        let r = p.deriveFromModel(Self.id(2), DeriveRequest(outline: false, sliceDepths: [6], tool: Self.endMill))
        #expect(r.moved == [sliceID] && r.added.isEmpty, "\(r)")
        let slices = p.shapes.filter { if case .slice = $0.derived?.feature { true } else { false } }
        #expect(slices.count == 1 && slices[0].name.contains("6.000 mm"), "\(slices.map(\.name))")
        #expect(p.operations.contains { $0.shapeIDs == [sliceID] })
    }

    /// A derived shape moved in the file is put back where its model has it, and the job says so once; a model reaching
    /// below the material's bottom is warned about; the setup sheet says which toolpaths follow a model.
    @Test func putBackThicknessAndSetupSheet() throws {
        var p = try Self.withSliceProfile()
        let i = try #require(p.shapes.firstIndex { $0.derived?.feature == .outline })
        p.shapes[i].position = Vec2(25.4, 0)
        // Encoding refreshes; write the moved position into the file itself, as a hand edit would.
        var json = try JSONSerialization.jsonObject(with: try p.encoded()) as! [String: Any]
        var shapes = json["shapes"] as! [[String: Any]]
        let k = shapes.firstIndex { ($0["name"] as? String) == p.shapes[i].name }!
        shapes[k]["position"] = ["x": 25.4, "y": 0]
        json["shapes"] = shapes
        let read = try Project.decode(try JSONSerialization.data(withJSONObject: json))
        #expect(read.derivedPutBack == [p.shapes[i].name])
        var job = CAMEngine.generate(read)
        #expect(job.issues.contains { $0.severity == .info && $0.message.contains("was put back where the model has it") })

        var thin = try Self.withSliceProfile()
        thin.stock.thickness = 12.7
        job = CAMEngine.generate(thin)
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("below the material's") }, "\(job.issues.map(\.message))")
        let sheet = SetupSheet.html(project: thin, job: job)
        #expect(sheet.contains("Made from a 3D model") && sheet.contains("follows the 3D model") && sheet.contains("below the material's"))
    }

    // MARK: Goldens

    /// The test block's outline cut out, and a profile round its top 6 mm, in inches.
    static func savedProject() throws -> Project {
        var p = derived(try job("test-block.stl", units: .inch), depths: [6], sections: true)
        let slice = p.shapes.first { if case .slice = $0.derived?.feature { true } else { false } }!
        p.operations.append(CAMOperation(id: id(30), name: "Round the top 6 mm",
                                         kind: .profile(ProfileParams(side: .outside, direction: .climb, depth: DepthSettings(cutDepth: 6))),
                                         shapeIDs: [slice.id], tool: endMill))
        p.name = "2.5D from a model (format 37)"
        p.notes = "Saved by the first build with shapes derived from a model, as format 37."
        return p
    }

    @Test func savedProjectDecodesAndPosts() throws {
        // swiftlint:disable:next force_try
        let p = try GoldenPostTests.savedProject("t16-outline-v37", make: { try! Self.savedProject() })
        #expect(p.formatVersion == 37)
        #expect(p == (try Self.savedProject()))
        try CutDirectionCatalogTests.checkGolden(p, "decoded-t16-outline-v37")
    }

    @Test func apronOutlineGolden() throws {
        let p = Self.derived(try Self.job("apron-mortises.stl"))
        try CutDirectionCatalogTests.checkGolden(p, "t16-apron-outline-mm")
    }

    /// `from-model` on the command line: the test block's outline, a slice and its section; run again, everything is
    /// kept; and each refusal.
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func fromModelOnTheCommandLine() throws {
        let out = try CommandLineTests.folder()
        defer { try? FileManager.default.removeItem(at: out) }
        let target = "projects/cli-import-target.nativecam"
        _ = try CLIImportTests.run(["import", target, "from-model/test-block.stl", "--true-size", "-o", "<out>/block.nativecam"], out: out)
        let made = try CLIImportTests.run(["from-model", "<out>/block.nativecam", "--outline", "--slices", "0.25", "--section",
                                           "-o", "<out>/derived.nativecam"], out: out)
        #expect(made.status == 0, "\(made.text)")
        try CLIImportTests.checkText(made.text, golden: "cli-from-model-test-block.txt")
        let again = try CLIImportTests.run(["from-model", "<out>/derived.nativecam", "--outline", "--slices", "0.25", "--section",
                                            "-o", "<out>/again.nativecam"], out: out)
        #expect(again.status == 0 && again.text.contains("Kept “test-block outline”") && !again.text.contains("Added toolpath"))
        let posted = try CLIImportTests.run(["post", "<out>/derived.nativecam", "-o", "<out>/derived.tap"], out: out)
        #expect(posted.status == 0, "\(posted.text)")

        // Refusals: no model; two models and no --model; a slice below the model; --section without --slices.
        let none = try CLIImportTests.run(["from-model", target, "-o", "<out>/x.nativecam"], out: out)
        _ = try CLIImportTests.run(["import", "<out>/block.nativecam", "from-model/draft-pocket.stl", "--true-size", "-o", "<out>/two.nativecam"], out: out)
        let two = try CLIImportTests.run(["from-model", "<out>/two.nativecam", "-o", "<out>/x.nativecam"], out: out)
        let deep = try CLIImportTests.run(["from-model", "<out>/block.nativecam", "--slices", "1", "-o", "<out>/x.nativecam"], out: out)
        let bare = try CLIImportTests.run(["from-model", "<out>/block.nativecam", "--section", "-o", "<out>/x.nativecam"], out: out)
        for r in [none, two, deep, bare] { #expect(r.status == 1, "\(r.text)") }
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent("x.nativecam").path))
        try CLIImportTests.checkText([none, two, deep, bare].map(\.text).joined(), golden: "cli-from-model-refusals.txt")

        // A planted gouge, posted: refused, and the deviation map exits 1 too.
        let planted = out.appendingPathComponent("planted.nativecam")
        try Self.planted("inside", try Self.job("test-block.stl")).encoded().write(to: planted)
        let refused = try CLIImportTests.run(["post", "<out>/planted.nativecam", "-o", "<out>/planted.tap"], out: out)
        #expect(refused.status == 1 && refused.text.contains("into the 3D model"), "\(refused.text)")
        let sim = try CLIImportTests.run(["sim", "<out>/planted.nativecam", "--deviation", "--fail-on-gouge"], out: out)
        #expect(sim.status == 1, "\(sim.text)")
    }
}
