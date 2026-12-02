import Foundation
import Testing
@testable import CAMCore

/// The CAM test catalog for two-sided (flip) machining (#175): a shelf side turned over top to bottom and a sign's back
/// turned over left to right, saved at format 33 with their per-side goldens (Mach4, Grbl in mm, OpenSBP) and setup
/// sheet, and a saved project for each case the checks handle (`Fixtures/flip`).
struct FlipCatalogTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("flip")

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "F1750000-0000-4000-8000-%012d", n))! }

    /// Loads an edge-case project. Update mode writes a missing one from `make`, but never replaces one.
    static func edgeCase(_ name: String, make: () -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// The posts and the setup sheet stamp local time: the goldens hold the stamp in UTC.
    static func pinned(_ text: String) -> String {
        func stamp(_ zone: TimeZone) -> String {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = zone
            df.dateFormat = "yyyy-MM-dd HH:mm"
            return df.string(from: GoldenPostTests.date)
        }
        return text.replacingOccurrences(of: stamp(.current), with: stamp(TimeZone(identifier: "UTC")!))
    }

    /// Checks `text` against the golden `name` (with its extension) in `Fixtures/flip`; update mode writes it.
    static func check(_ text: String, golden name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let actual = Data(pinned(text).utf8)
        let url = folder.appendingPathComponent(name)
        if GoldenPostTests.updating {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if (try? Data(contentsOf: url)) != actual { try actual.write(to: url) }
            return
        }
        guard let expected = try? Data(contentsOf: url) else {
            Issue.record("No golden file flip/\(name). Run with NATIVECAM_UPDATE_GOLDENS=1 to create it.", sourceLocation: sourceLocation)
            return
        }
        guard expected != actual else { return }
        try FileManager.default.createDirectory(at: GoldenPostTests.actualOutput, withIntermediateDirectories: true)
        let saved = GoldenPostTests.actualOutput.appendingPathComponent("flip-" + name)
        try actual.write(to: saved)
        let e = String(decoding: expected, as: UTF8.self).components(separatedBy: "\n")
        let a = String(decoding: actual, as: UTF8.self).components(separatedBy: "\n")
        let i = (0..<min(e.count, a.count)).first { e[$0] != a[$0] } ?? min(e.count, a.count)
        let message = "flip/\(name) changed at line \(i + 1): expected “\(i < e.count ? e[i] : "end")”, got "
            + "“\(i < a.count ? a[i] : "end")”. New output: \(saved.path)."
        Issue.record(Comment(rawValue: message), sourceLocation: sourceLocation)
    }

    // MARK: Builders

    static let quarter = ToolLibrary.starter.tool(number: 1)!   // 1/4" upcut
    static let eighth = ToolLibrary.starter.tool(number: 2)!    // 1/8" upcut
    static let vBit = ToolLibrary.starter.tool(number: 6)!      // 90° V-bit

    static func stock(_ w: Double, _ h: Double) -> Stock {
        Stock(width: w, height: h, thickness: 0.75.inch, materialName: "Baltic birch plywood", clearanceHeight: 0.5.inch,
              plungeHeight: 0.1.inch, materialKind: .plywood)
    }

    static func rect(_ n: Int, _ name: String, w: Double, h: Double, at p: Vec2, radius: Double = 0, side: FlipSide? = nil) -> DesignShape {
        var s = DesignShape(id: id(n), name: name, kind: .rectangle(width: w, height: h, cornerRadius: radius), position: p)
        s.side = side
        return s
    }

    static func circle(_ n: Int, _ name: String, diameter: Double, at p: Vec2, side: FlipSide? = nil) -> DesignShape {
        var s = DesignShape(id: id(n), name: name, kind: .circle(radius: diameter / 2), position: p)
        s.side = side
        return s
    }

    static func op(_ n: Int, _ name: String, _ kind: OperationKind, shapes: [DesignShape], tool: Tool = quarter, side: FlipSide? = nil) -> CAMOperation {
        var o = CAMOperation(id: id(n), name: name, kind: kind, shapeIDs: shapes.map(\.id), tool: tool)
        o.side = side
        return o
    }

    static func through(tabs: Bool, tabThickness: Double = 0.125.inch) -> OperationKind {
        .profile(ProfileParams(side: .outside, depth: DepthSettings(cutDepth: 0.77.inch, passDepth: 0.25.inch),
                               tabs: TabSettings(enabled: tabs, count: 4, thickness: tabThickness)))
    }

    /// The shelf's tabs: 0.25" over the 0.77" cut, so 0.23" of board, which side A's 0.125" chamfer on the same outline
    /// leaves 0.105" of where they join the part (#272; 0.125" tabs were only 0.105" of board and the chamfer cut them).
    static let shelfTabs = 0.25.inch

    static func pocket(_ depth: Double) -> OperationKind {
        .pocket(PocketParams(depth: DepthSettings(cutDepth: depth, passDepth: 0.125.inch)))
    }

    /// Where the hinge cup is, seen from side A.
    static let hingeFromA = Vec2(4.inch, 9.inch)

    /// A 24 × 12 × 0.75" shelf side turned over top to bottom (about X). Side A: six shelf-pin holes and a chamfer round
    /// the top edge of the side's outline. Side B: a 35 mm hinge cup, bored helically, and the tabbed cut-out, its tabs
    /// thick enough to stand under the chamfer (`shelfTabs`).
    static func shelf() -> Project {
        let st = stock(24.inch, 12.inch)
        let flip = FlipSetup(axis: .aboutX)
        let pins = [(3.0, 4.0), (3, 6), (3, 8), (21, 4), (21, 6), (21, 8)].enumerated().map { k, p in
            circle(1 + k, "Shelf pin", diameter: 0.25.inch, at: Vec2(p.0.inch, p.1.inch))
        }
        let outlineA = rect(10, "Side outline", w: 20.inch, h: 8.inch, at: Vec2(12.inch, 6.inch))
        let outlineB = rect(11, "Side outline (back)", w: 20.inch, h: 8.inch, at: Vec2(12.inch, 6.inch), side: .b)
        let cup = circle(12, "Hinge cup", diameter: 35, at: flip.map(hingeFromA, stock: st), side: .b)
        var p = Project(name: "Flip shelf", displayUnits: .inch, stock: st, machine: .avidPRO6060,
                        shapes: pins + [outlineA, outlineB, cup], operations: [
            op(20, "Shelf pins", .drill(DrillParams(depth: 0.375.inch, peckDepth: 0.125.inch)), shapes: pins),
            op(21, "Chamfer top edge", .chamfer(ChamferParams(side: .outside, edge: .top, width: 0.125.inch)), shapes: [outlineA], tool: vBit),
            op(22, "Hinge cup", .drill(DrillParams(depth: 13, helix: HelixBore())), shapes: [cup], side: .b),
            op(23, "Cut out side", through(tabs: true, tabThickness: shelfTabs), shapes: [outlineB], side: .b),
        ])
        p.flip = flip
        return p
    }

    /// An 18 × 12 × 0.75" sign turned over left to right (about Y). Side A: a V-carved title. Side B: a keyhole slot (a
    /// 1/8" pocket) and a recess.
    static func signBack() -> Project {
        let st = stock(18.inch, 12.inch)
        let title = DesignShape(id: id(30), name: "Title", kind: .text(TextSpec(string: "OAK", fontName: "Helvetica-Bold", capHeight: 2.inch)),
                                position: Vec2(9.inch, 6.inch))
        let keyhole = rect(31, "Keyhole", w: 0.375.inch, h: 1.25.inch, at: Vec2(9.inch, 9.inch), radius: 0.1875.inch, side: .b)
        let recess = rect(32, "Recess", w: 4.inch, h: 2.inch, at: Vec2(9.inch, 4.inch), radius: 0.25.inch, side: .b)
        var p = Project(name: "Flip sign back", displayUnits: .inch, stock: st, machine: .avidPRO6060,
                        shapes: [title, keyhole, recess], operations: [
            op(40, "V-carve title", .vcarve(VCarveParams()), shapes: [title], tool: vBit),
            op(41, "Keyhole slot", pocket(0.375.inch), shapes: [keyhole], tool: eighth, side: .b),
            op(42, "Recess", pocket(0.25.inch), shapes: [recess], side: .b),
        ])
        p.flip = FlipSetup(axis: .aboutY)
        return p
    }

    static func on(_ family: ControllerFamily, units: LengthUnit, _ p: Project) -> Project {
        var q = p
        var machine = MachineProfile(model: .custom, outputUnits: units)
        machine.controller = ControllerProfile(family: family)
        q.machine = machine
        return q
    }

    /// The job's files, as Export writes them, each checked: no errors or warnings in its read-back.
    static func files(_ p: Project, job: JobResult? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws -> [JobExport.File] {
        let job = job ?? CAMEngine.generate(p)
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date), sourceLocation: sourceLocation)
        for f in export.files {
            let issues = GCodeCheck.run(f.gcode, toolpaths: f.toolpaths, project: f.project, dialect: export.post.dialect)
                .filter { $0.severity != .info }
            #expect(issues.isEmpty, "\(f.suffix ?? ""): \(issues.map(\.text))", sourceLocation: sourceLocation)
        }
        return export.files
    }

    /// A file's lines, without line endings (Mach4's are CR LF).
    static func lines(_ gcode: String) -> [String] { gcode.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) }

    static func errors(_ job: JobResult) -> [String] { job.issues.filter { $0.severity == .error }.map(\.message) }
    static func warnings(_ job: JobResult) -> [String] { job.issues.filter { $0.severity == .warning }.map(\.message) }

    // MARK: The map

    @Test func mapIsAnInvolutionOnBothAxes() {
        let st = Self.stock(24.inch, 12.inch)
        for axis in FlipSetup.Axis.allCases {
            let f = FlipSetup(axis: axis)
            for p in [Vec2(0, 0), Vec2(17.3, 251.9), Vec2(609.6, 304.8), Vec2(-3.25, 400.125), Vec2(123.456789, 0.000123)] {
                #expect(f.map(f.map(p, stock: st), stock: st).distance(to: p) < 1e-9)
                let m = f.map(p, stock: st)
                if axis == .aboutX { #expect(m.x == p.x && abs(m.y - (st.height - p.y)) < 1e-12) } else {
                    #expect(m.y == p.y && abs(m.x - (st.width - p.x)) < 1e-12)
                }
            }
        }
    }

    // MARK: Saved projects

    // `projects/flip-shelf-v33b` is the shelf example to copy. `projects/flip-shelf-v33` is the shelf as format 33 first
    // saved it, kept on purpose as that file and as the tabs-cut-through case (#272): its side A chamfer cuts through
    // side B's 0.125" tabs, so the part comes free. Don't copy it, or the shelf-based edge cases in `Fixtures/flip`
    // built from it (they test other checks).

    @Test func savedProjectsRoundTripAtFormat33() throws {
        for (name, make) in [("flip-shelf-v33", Self.shelf), ("flip-shelf-v33b", Self.shelf), ("flip-sign-back-v33", Self.signBack)] {
            let url = GoldenPostTests.projects.appendingPathComponent(name + ".nativecam")
            let p = try GoldenPostTests.savedProject(name, make: make)
            #expect(p.formatVersion == FlipSetup.formatVersion)
            #expect(try p.encoded() == Data(contentsOf: url))
            // Without the second side the content's own format is left.
            var one = p
            one.flip = nil
            one.shapes = one.shapes.map { var s = $0; s.side = nil; return s }
            one.operations = one.operations.map { var o = $0; o.side = nil; return o }
            #expect(one.formatVersion < FlipSetup.formatVersion)
            let json = String(decoding: try one.encoded(), as: UTF8.self)
            #expect(!json.contains("\"side\" : \"b\"") && !json.contains("\"flip\""))
        }
        #expect(Project.currentFormatVersion >= FlipSetup.formatVersion)
    }

    // MARK: Goldens

    /// #272: side B's cut-out leaves its tabs at the bottom of side B, which is side A's face, where side A's chamfer
    /// runs round the same outline. The tabs' board less the chamfer's depth is what joins the part to the sheet: with
    /// 0.125" tabs it was less than nothing (0.105" of board under a 0.125" chamfer) and the part came free on side B.
    @Test func shelfTabsStandUnderTheChamfer() throws {
        // What joins the part to the sheet at each tab, mm: the tabs' board less side A's chamfer over them.
        func joined(_ p: Project) throws -> Double {
            let t = p.stock.thickness
            let sides = try #require(CAMEngine.generate(p).sides)
            let chamferOp = try #require(p.operations.first { $0.name == "Chamfer top edge" })
            let chamfer = try #require(sides[0].job.toolpaths.first { $0.sourceOperationID == chamferOp.id })
            var deepest = 0.0
            chamfer.forEachMotion { _, m in if m.kind != .rapid { deepest = min(deepest, m.end.z) } }
            let cutOut = try #require(p.operations.first { $0.name == "Cut out side" })
            guard case let .profile(params) = cutOut.kind else { throw CocoaError(.featureUnsupported) }
            #expect(params.tabs.enabled)
            // The chamfer and the cut-out follow the same outline, seen through the board.
            let outlineA = try #require(p.shapes(for: chamferOp).first), outlineB = try #require(p.shapes(for: cutOut).first)
            let flip = try #require(p.flip)
            #expect(flip.map(outlineB.position, stock: p.stock).distance(to: outlineA.position) < 1e-6)
            return params.tabs.thickness - (params.depth.cutDepth - t) + deepest
        }
        for p in [try GoldenPostTests.savedProject("flip-shelf-v33b", make: Self.shelf), Self.shelf()] {
            let left = try joined(p)
            #expect(left >= 0.1.inch, "\(p.name): \(left / 25.4) in joins the part at its tabs")
        }
        // The example as format 33 first saved it (kept as saved): 0.105" of tab under a 0.125" chamfer.
        let old = try GoldenPostTests.savedProject("flip-shelf-v33", make: Self.shelf)
        let oldLeft = try joined(old)
        #expect(oldLeft < 0)
    }

    @Test func shelfGoldensAndShape() throws {
        let p = try GoldenPostTests.savedProject("flip-shelf-v33b", make: Self.shelf)
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(Self.errors(job))")
        let sides = try #require(job.sides)
        #expect(sides.map(\.side) == [.a, .b])
        let files = try Self.files(p, job: job)
        #expect(files.map(\.suffix) == [" - side A of 2", " - side B of 2"])
        try Self.check(files[0].gcode, golden: "flip-shelf-side-a.tap")
        try Self.check(files[1].gcode, golden: "flip-shelf-side-b.tap")

        // Side A opens with the bore: 4 holes through the board and 1/4" into the spoilboard.
        let bore = try #require(sides[0].job.toolpaths.first)
        #expect(bore.sourceOperationID == FlipRegistration.operation)
        let a = Self.lines(files[0].gcode)
        let firstToolpath = try #require(a.firstIndex { $0.hasPrefix("(Toolpath: ") })
        #expect(a[firstToolpath].hasPrefix("(Toolpath: Registration holes"))
        #expect(a[0].contains("Side A of 2"))
        var deepest = 0.0
        bore.forEachMotion { _, m in deepest = min(deepest, m.end.z) }
        #expect(abs(deepest + 1.inch) < 1e-6)

        // Side B opens with the spindle off, the stop naming the turn, then the normal tool change.
        let b = Self.lines(files[1].gcode)
        let m05 = try #require(b.firstIndex(of: "M05"))
        #expect(b[m05 + 1].hasPrefix("(MSG,Side B of 2, spindle off: turn the board over top to bottom, about X"))
        #expect(b[m05 + 1].contains("Re-zero Z on the new top"))
        #expect(b[m05 + 2] == "M00")
        let m6 = try #require(b.firstIndex { $0.hasSuffix("M6") && $0.hasPrefix("T") })
        #expect(m6 > m05 + 2)
        #expect(!b[..<m05].contains { $0.hasPrefix("T") && $0.hasSuffix("M6") })

        // The hinge cup is bored where it lines up with side A's mark: map(p).
        let cup = try #require(sides[1].job.toolpaths.first { $0.sourceOperationID == Self.id(22) })
        var lo = Vec2(.infinity, .infinity), hi = Vec2(-.infinity, -.infinity)
        cup.forEachMotion { _, m in
            guard m.end.z < -1 else { return }
            lo = Vec2(min(lo.x, m.end.x), min(lo.y, m.end.y))
            hi = Vec2(max(hi.x, m.end.x), max(hi.y, m.end.y))
        }
        let centre = (lo + hi) * 0.5
        #expect(centre.distance(to: p.flip!.map(Self.hingeFromA, stock: p.stock)) < 0.05)

        // No side B move goes below the material top within a dowel's keep-out.
        let dowels = sides[1].project.shapes.filter { FlipRegistration.isDowel($0.id) }
        #expect(dowels.count == 4)
        var intrusions = 0
        for tp in sides[1].job.toolpaths {
            tp.forEachMotion { s, m in
                guard m.kind != .dwell, min(s.z, m.end.z) < 0 else { return }
                for d in dowels where distancePointSegment(d.position, s.xy, m.end.xy) < 0.125.inch + 0.5 + tp.tool.radius { intrusions += 1 }
            }
        }
        #expect(intrusions == 0)
        // The holes are clear of a wrong turn by at least a hole diameter.
        let holes = dowels.map(\.position)
        #expect(FlipRegistration.wrongTurnClearance(holes, axis: .aboutX, stock: p.stock).distance >= 0.25.inch)
    }

    @Test func shelfSetupSheetGolden() throws {
        let p = try GoldenPostTests.savedProject("flip-shelf-v33b", make: Self.shelf)
        let job = CAMEngine.generate(p)
        let html = SetupSheet.html(project: p, job: job, gcodeFile: "Flip shelf.tap", date: GoldenPostTests.date)
        try Self.check(html, golden: "flip-shelf-setup.html")
        #expect(html.contains("Turning the board over"))
        #expect(html.contains("Before side B: turn the board over"))
        #expect(html.contains("Flip shelf - side A of 2.tap") && html.contains("Flip shelf - side B of 2.tap"))
        #expect(html.components(separatedBy: "<section class=\"tile\">").count == 3)
    }

    @Test func signBackGoldensOnGrblAndOpenSBP() throws {
        let p = try GoldenPostTests.savedProject("flip-sign-back-v33", make: Self.signBack)
        // Side A has only a V-bit: the holes are bored with side B's 1/4" end mill, which side A changes to first.
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(Self.errors(job))")
        #expect(job.sides?.first?.job.toolpaths.first?.tool.number == 1)
        #expect(job.issues.contains { $0.message.contains("which isn't side A's first bit") })
        let grbl = Self.on(.grbl, units: .mm, p)
        let gFiles = try Self.files(grbl).filter { $0.side == .b }
        #expect(gFiles.count == 2)   // Grbl can't stop for a tool change: a file per tool on side B
        try Self.check(gFiles[0].gcode, golden: "flip-sign-back-side-b.nc")
        let sbp = Self.on(.openSBP, units: .inch, p)
        let sFiles = try Self.files(sbp).filter { $0.side == .b }
        try Self.check(sFiles[0].gcode, golden: "flip-sign-back-side-b.sbp")
        #expect(sFiles[0].gcode.contains("left to right, about Y"))
        // The OpenSBP stop comes before the first tool's prompt.
        let lines = Self.lines(sFiles[0].gcode)
        let stop = try #require(lines.firstIndex { $0.contains("Side B of 2, spindle off") })
        #expect(lines[stop + 1] == "PAUSE")
        let load = try #require(lines.firstIndex { $0.contains("Load T") || $0.contains("&Tool") })
        #expect(load > stop)
    }

    // MARK: Edge cases: registration

    @Test func wrongFlipLayoutsNeverSeat() throws {
        for axis in FlipSetup.Axis.allCases {
            for w in stride(from: 12.0, through: 48, by: 6) {
                for h in stride(from: 12.0, through: 36, by: 6) {
                    var p = Project(name: "Layout", stock: Self.stock(w.inch, h.inch))
                    p.flip = FlipSetup(axis: axis)
                    let placed = FlipRegistration.place(p, sideA: p.sideProject(.a), sideB: p.sideProject(.b), toolpathsA: [])
                    #expect(placed.issues.isEmpty, "\(w)×\(h) \(axis): \(placed.issues.map(\.message))")
                    #expect(placed.holes.count == 4)
                    let clear = FlipRegistration.wrongTurnClearance(placed.holes, axis: axis, stock: p.stock)
                    #expect(clear.distance >= 0.25.inch, "\(w)×\(h) \(axis): \(clear)")
                    // The correct turn puts every hole on a spoilboard hole.
                    for hole in placed.holes {
                        #expect(placed.holes.contains { $0.distance(to: p.flip!.map(hole, stock: p.stock)) < 1e-9 })
                    }
                }
            }
        }
        // A waste free only at the four corners: the holes would mirror each other, so a wrong turn would seat.
        let narrow = try Self.edgeCase("wrong-flip-layouts") {
            let outline = Self.rect(50, "Panel", w: 22.inch, h: 10.inch, at: Vec2(12.inch, 6.inch), radius: 1.inch)
            let back = Self.rect(51, "Back pocket", w: 4.inch, h: 2.inch, at: Vec2(12.inch, 6.inch), side: .b)
            var p = Project(name: "Narrow waste", displayUnits: .inch, stock: Self.stock(24.inch, 12.inch), shapes: [outline, back],
                            operations: [Self.op(52, "Cut out", Self.through(tabs: true), shapes: [outline]),
                                         Self.op(53, "Back pocket", Self.pocket(0.25.inch), shapes: [back], side: .b)])
            p.flip = FlipSetup(axis: .aboutX)
            return p
        }
        let job = CAMEngine.generate(narrow)
        #expect(Self.errors(job).contains { $0.contains("only fit where a board turned the wrong way would also go onto the dowels") })
    }

    @Test func dowelChecks() throws {
        // On the design: holes placed by hand on side A's panel.
        let inPart = try Self.edgeCase("dowel-in-part") {
            var p = Self.shelf()
            p.flip?.holes = [Vec2(6.inch, 3.inch), Vec2(17.inch, 3.inch)]
            return p
        }
        #expect(Self.errors(CAMEngine.generate(inPart)).contains { $0.contains("drills through the design") || $0.contains("is where") })
        // Under a clamp on side B.
        let clamped = try Self.edgeCase("dowel-under-clamp") {
            var p = Self.shelf()
            p.flip?.holes = [Vec2(6.inch, 1.inch), Vec2(17.inch, 1.inch)]
            var clamp = Self.rect(60, "Clamp", w: 1.inch, h: 1.inch, at: Vec2(17.inch, 11.inch), side: .b)
            clamp.keepOutHeight = 0.5.inch
            p.shapes.append(clamp)
            return p
        }
        #expect(Self.errors(CAMEngine.generate(clamped)).contains { $0.contains("under a clamp or keep-out area") })
        // Too deep into the spoilboard.
        let deep = try Self.edgeCase("dowel-too-deep") {
            var p = Self.shelf()
            p.flip?.dowels.spoilboardDepth = 0.5.inch
            return p
        }
        #expect(Self.errors(CAMEngine.generate(deep)).contains { $0.contains("into the spoilboard, past the limit") })
        // Near the edge: a warning.
        // (With the shelf's tabs thick enough for side A's chamfer, #272: as first saved it cut them through, an error now.)
        let edge = try Self.edgeCase("dowel-near-edge-thick-tabs") {
            var p = Self.shelf()
            p.flip?.dowels.edgeOffset = 0.17.inch
            return p
        }
        let edgeJob = CAMEngine.generate(edge)
        #expect(Self.errors(edgeJob).isEmpty, "\(Self.errors(edgeJob))")
        #expect(Self.warnings(edgeJob).contains { $0.contains("too close to hold a dowel") })
    }

    @Test func sideBLinksClearTheDowels() throws {
        let p = try Self.edgeCase("dowel-proud-link") {
            var p = Self.shelf()
            p.flip?.holes = [Vec2(6.inch, 1.inch), Vec2(17.inch, 1.inch)]
            let left = Self.circle(70, "Left peg", diameter: 0.25.inch, at: Vec2(5.inch, 1.inch), side: .b)
            let right = Self.circle(71, "Right peg", diameter: 0.25.inch, at: Vec2(7.inch, 1.inch), side: .b)
            p.shapes += [left, right]
            p.operations.append(Self.op(72, "Pegs", .drill(DrillParams(depth: 0.25.inch)), shapes: [left, right], side: .b))
            return p
        }
        let job = CAMEngine.generate(p)
        let b = try #require(job.sides?.last)
        let dowel = Vec2(6.inch, 1.inch)
        var low: [Double] = []
        for tp in b.job.toolpaths {
            tp.forEachMotion { s, m in
                guard m.kind != .dwell, distancePointSegment(dowel, s.xy, m.end.xy) < 0.125.inch + 0.5 + tp.tool.radius else { return }
                low.append(min(s.z, m.end.z))
            }
        }
        #expect(!low.isEmpty)
        #expect(low.allSatisfy { $0 >= p.stock.clearanceHeight - 1e-6 }, "\(low)")
    }

    @Test func clampsAreCopiedNotMirrored() throws {
        let p = try Self.edgeCase("keepouts-not-mirrored") {
            var clamp = Self.rect(80, "Clamp", w: 2.inch, h: 1.inch, at: Vec2(3.inch, 1.5.inch))
            clamp.keepOutHeight = 0.75.inch
            var p = Project(name: "Clamps", displayUnits: .inch, stock: Self.stock(24.inch, 12.inch), shapes: [clamp])
            p.enableTwoSides(axis: .aboutX)
            return p
        }
        let a = try #require(p.shapes.first { $0.isKeepOut && $0.flipSide == .a })
        let b = try #require(p.shapes.first { $0.isKeepOut && $0.flipSide == .b })
        #expect(a.position == b.position && a.kind == b.kind && a.id != b.id)
        #expect(p.sideProject(.b).shapes.contains { $0.isKeepOut && $0.position == a.position })
    }

    // MARK: Edge cases: part freed

    @Test func partFreedBySideA() throws {
        func freed(tabs: Bool) -> Project {
            var p = Self.shelf()
            // Side A cuts the outline out; side B's hinge cup and cut-out are inside it.
            p.operations.insert(Self.op(90, "Cut out on side A", Self.through(tabs: tabs), shapes: [p.shape(id: Self.id(10))!]), at: 2)
            return p
        }
        let untabbed = try Self.edgeCase("part-freed-untabbed") { freed(tabs: false) }
        #expect(Self.errors(CAMEngine.generate(untabbed)).contains { $0.contains("cuts its part free, but side B still machines") })
        let tabbed = try Self.edgeCase("part-freed-tabbed") { freed(tabs: true) }
        let tabbedJob = CAMEngine.generate(tabbed)
        #expect(!Self.errors(tabbedJob).contains { $0.contains("cuts its part free") })
        #expect(Self.warnings(tabbedJob).contains { $0.contains("with the part held only by its tabs") })
        let none = try Self.edgeCase("through-hole-no-b-work") {
            var p = Self.shelf()
            let hole = Self.circle(91, "Through hole", diameter: 1.inch, at: Vec2(12.inch, 3.inch))
            p.shapes.append(hole)
            p.operations.insert(Self.op(92, "Through hole", Self.through(tabs: false), shapes: [hole]), at: 2)
            return p
        }
        let noneJob = CAMEngine.generate(none)
        #expect(!noneJob.issues.contains { $0.message.contains("side B still machines") || $0.message.contains("held only by its tabs") })
    }

    // MARK: Edge cases: sides

    @Test func sideMismatchAndSideBWithoutFlip() throws {
        let mismatch = try Self.edgeCase("side-mismatch") {
            var p = Self.shelf()
            p.operations.append(Self.op(100, "Pins from B", .drill(DrillParams(depth: 0.25.inch)), shapes: [p.shape(id: Self.id(1))!], side: .b))
            return p
        }
        #expect(Self.errors(CAMEngine.generate(mismatch)).contains { $0.contains("a shape on side A") })
        let oneSided = try Self.edgeCase("side-b-without-flip") {
            var p = Self.shelf()
            p.flip = nil
            return p
        }
        #expect(oneSided.formatVersion == FlipSetup.formatVersion)
        #expect(Self.errors(CAMEngine.generate(oneSided)).contains { $0.contains("but the job is one-sided") })
    }

    @Test func refusedCombinations() throws {
        let rotary = try Self.edgeCase("refuse-rotary") {
            var p = Self.shelf()
            p.stock.setRotary(RotaryStock(shape: .cylinder, diameter: 2.inch, length: 12.inch, chuckGrip: 0))
            return p
        }
        #expect(Self.errors(CAMEngine.generate(rotary)).contains { $0.contains("Two sides can't be combined with a rotary blank") })
        let tiled = try Self.edgeCase("refuse-tiling") {
            var p = Self.shelf()
            p.tiling = TilingSettings(enabled: true, mode: .feedThroughY, tileHeight: 6.inch)
            return p
        }
        #expect(Self.errors(CAMEngine.generate(tiled)).contains { $0.contains("Two sides can't be combined with tiling") })
        let sheets = try Self.edgeCase("refuse-sheets") {
            var p = Self.shelf()
            p.additionalSheets = [MaterialSheet(width: 24.inch, height: 12.inch)]
            return p
        }
        #expect(Self.errors(CAMEngine.generate(sheets)).contains { $0.contains("nested onto several sheets") })
    }

    @Test func groupsKeepToOneSide() throws {
        let p = try Self.edgeCase("groups-mixed-sides") {
            var p = Self.shelf()
            let g = ToolpathGroup(id: Self.id(110), name: "Hardware")
            p.toolpathGroups = [g]
            for i in p.operations.indices where [Self.id(20), Self.id(22)].contains(p.operations[i].id) { p.operations[i].groupID = g.id }
            return p
        }
        // Loading split the mixed group: its side B member is in a group of its own, and side A runs first.
        let sides = p.operations.map(\.flipSide)
        #expect(!sides.drop(while: { $0 == .a }).contains(.a))
        let hardware = p.members(ofGroup: Self.id(110))
        #expect(hardware.map(\.id) == [Self.id(20)])
        let split = try #require(p.toolpathGroups.first { $0.id != Self.id(110) })
        #expect(p.members(ofGroup: split.id).map(\.id) == [Self.id(22)])
        // Export Group inside side B keeps side B's frame and file, without the bore.
        let subset = try JobSubset.make(p, request: try #require(JobSubset.Request.group(split.id, in: p)), date: GoldenPostTests.date)
        #expect(subset.files.count == 1)
        #expect(subset.files[0].side == .b && subset.files[0].suffix == " - side B of 2")
        #expect(!subset.files[0].toolpaths.contains { $0.sourceOperationID == FlipRegistration.operation })
        #expect(subset.issues.filter { $0.severity == .error }.isEmpty, "\(subset.issues.map(\.text))")
    }

    @Test func restartInSideB() throws {
        let p = try Self.edgeCase("restart-side-b") { Self.shelf() }
        let job = CAMEngine.generate(p)
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date))
        let fileB = try #require(export.files.firstIndex { $0.side == .b })
        // From the cut-out, side B's second toolpath.
        let restart = try Restart.make(p, job: job, request: Restart.Request(file: fileB, toolpath: 1, start: .toolpath), date: GoldenPostTests.date)
        #expect(restart.header.contains("Side B up: the board must already be turned over and on its dowels"))
        #expect(!restart.file.gcode.contains("Side B of 2, spindle off"))
    }

    @Test func perToolFilesStopOnlyInSideBsFirst() throws {
        let p = try Self.edgeCase("per-tool-files") { Self.on(.grbl, units: .mm, Self.signBack()) }
        let b = try Self.files(p).filter { $0.side == .b }
        #expect(b.count == 2)
        #expect(b[0].gcode.contains("Side B of 2, spindle off"))
        #expect(!b[1].gcode.contains("Side B of 2, spindle off"))
        // Grbl's 80-character lines: the stop's message is written whole, over several comment lines, never cut short.
        let lines = Self.lines(b[0].gcode)
        #expect(lines.allSatisfy { $0.count <= 80 })
        let first = try #require(lines.firstIndex { $0.contains("Side B of 2, spindle off") })
        let stop = lines[first...].prefix { $0.hasPrefix("(") }.map { String($0.dropFirst().dropLast()) }.joined(separator: " ")
        #expect(stop == FlipRegistration.turnMessage(p.flip!, stock: p.stock), "\(stop)")
    }

    @Test func edgeProfileUnderDowelsWarns() throws {
        let p = try Self.edgeCase("edge-profile-under-dowels") {
            var p = Self.shelf()
            let edge = Self.rect(120, "Board edge", w: 24.inch, h: 12.inch, at: Vec2(12.inch, 6.inch), side: .b)
            p.shapes.append(edge)
            p.operations.append(Self.op(121, "Chamfer board edge", .chamfer(ChamferParams(side: .inside, edge: .top, width: 0.0625.inch)),
                                        shapes: [edge], tool: Self.vBit, side: .b))
            return p
        }
        #expect(Self.warnings(CAMEngine.generate(p)).contains { $0.contains("cuts at the board's edge") })
    }

    @Test func rebindFindsShapesOnTheToolpathsSide() throws {
        var p = Self.shelf()
        for i in p.shapes.indices { p.shapes[i].layer = "Holes" }
        p.operations[0].vectorSelection = .layers(["Holes"])
        p.bindVectors()
        let pins = p.operations[0]
        #expect(!pins.shapeIDs.isEmpty)
        #expect(pins.shapeIDs.allSatisfy { p.shape(id: $0)?.flipSide == .a })
        #expect(!pins.shapeIDs.contains(Self.id(12)))
    }

    @Test func copyToOtherSideLinesUpThroughTheBoard() {
        var p = Self.shelf()
        let made = p.copyToOtherSide([Self.id(1)])
        #expect(made.count == 1)
        let copy = p.shape(id: made[0].to)!
        #expect(copy.flipSide == .b)
        #expect(copy.position == p.flip!.map(p.shape(id: Self.id(1))!.position, stock: p.stock))
    }

    // MARK: Command line

    @Test func commandLineFlipAndPostSide() throws {
        let dir = try CommandLineTests.folder()
        let demo = dir.appendingPathComponent("sign.nativecam").path
        let flipped = dir.appendingPathComponent("flip.nativecam").path
        _ = try CommandLineTests.run(["demo", demo])
        // The demo's only free waste is its four corners, so the offset brings the holes inside the cut-out's margin.
        let on = try CommandLineTests.run(["flip", demo, "--axis", "x", "--offset", "0.5", "-o", flipped])
        #expect(on.status == 0, "\(on.output)")
        #expect(on.output.contains("Two sides on, turned over top to bottom, about X."))
        let p = try Project.decode(Data(contentsOf: URL(fileURLWithPath: flipped)))
        #expect(p.flip?.axis == .aboutX && p.formatVersion == FlipSetup.formatVersion)
        // Copy the plaque pocket's shape to side B, and give it a toolpath there by hand.
        let copied = dir.appendingPathComponent("copied.nativecam").path
        let copy = try CommandLineTests.run(["flip", flipped, "--copy-to-other-side", "Plaque pocket", "-o", copied])
        #expect(copy.status == 0, "\(copy.output)")
        #expect(copy.output.contains("Copied “Plaque pocket” (side A) to side B"))
        var q = try Project.decode(Data(contentsOf: URL(fileURLWithPath: copied)))
        let back = try #require(q.shapes.first { $0.flipSide == .b })
        var pocketOp = try #require(q.operations.first { if case .pocket = $0.kind { true } else { false } })
        pocketOp.id = UUID()
        pocketOp.name = "Back pocket"
        pocketOp.shapeIDs = [back.id]
        pocketOp.vectorSelection = nil
        pocketOp.side = .b
        q.operations.append(pocketOp)
        let job = dir.appendingPathComponent("job.nativecam").path
        try q.encoded().write(to: URL(fileURLWithPath: job))
        let out = dir.appendingPathComponent("job.tap").path
        let post = try CommandLineTests.run(["post", job, "-o", out])
        #expect(post.status == 0, "\(post.output)")
        let a = dir.appendingPathComponent("job - side A of 2.tap").path, b = dir.appendingPathComponent("job - side B of 2.tap").path
        #expect(FileManager.default.fileExists(atPath: a) && FileManager.default.fileExists(atPath: b))
        // --side B writes side B's file only.
        let only = dir.appendingPathComponent("only").path
        let side = try CommandLineTests.run(["post", job, "-o", only + ".tap", "--side", "B"])
        #expect(side.status == 0, "\(side.output)")
        #expect(FileManager.default.fileExists(atPath: only + " - side B of 2.tap"))
        #expect(!FileManager.default.fileExists(atPath: only + " - side A of 2.tap"))
        let bad = try CommandLineTests.run(["post", demo, "--side", "B"])
        #expect(bad.status == 1 && bad.output.contains("--side is for a two-sided job"))
    }
}
