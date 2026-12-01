import Foundation

/// A short program that exercises everything a post writes, for trying a new controller safely: run it first in
/// the controller's check mode (Grbl's `$C`), then as an air cut, then 0.5 mm deep in scrap. Measuring the circles
/// shows unit and arc errors, and the depth after each tool change shows re-zero errors.
///
/// It holds a 40 mm square; circles of 1, 5, 10, 25 and 50 mm radius, each as four quarter arcs starting in a
/// different quadrant; a helix; a three-second dwell; two tool changes (T1, T2, back to T1) with the dust collector
/// on after each; a toolpath whose name fills a comment to the line-length limit; and the park and program end.
///
/// On a machine too small for it (#237) it's fitted rather than refused (`Fit`): the layout scales down to the X and
/// Y travel, keeping the 1 mm and 5 mm circles, and on a short Z axis it parks and clears 5 mm up and expects a
/// shorter stickout. The travel checks stay as they are: a machine it still doesn't fit is refused it.
public enum AcceptanceTest {
    /// How the program is fitted to a small machine (#237). The full-size program, 300 × 200 mm, parked 25 mm up, with
    /// the starter bits' own stickout, is what every machine that can take it gets, unchanged.
    public struct Fit: Hashable, Sendable {
        /// The layout's scale: 1, or the largest of `scales` that fits the X and Y travel. The 1 mm and 5 mm circles
        /// keep their size; everything else (the square, the larger circles, the helix, where each sits) scales.
        public var scale: Double
        /// Clearance above the material, mm; the park is at this height too on a short Z axis.
        public var clearance: Double
        public var park: Double
        /// The bits' stickout on a short Z axis, mm; nil = the starter bits' own.
        public var stickout: Double?
        /// The scrap's thickness, mm.
        public var thickness: Double

        public static let fullSize = Fit(scale: 1, clearance: 10, park: 25, stickout: nil, thickness: 19)
        /// The scales tried in turn, largest first. The smallest is as far as it goes: a machine that can't take that is
        /// refused the program by its travel checks.
        public static let scales: [Double] = [1, 0.8, 0.6, 0.4]
        /// Clearance and park on a short Z axis, mm.
        public static let shortClearance = 5.0
        /// The shortest stickout it sets, mm: shorter leaves too little bit to hold a 1/4" end mill's flutes clear of
        /// the nut.
        public static let shortestStickout = 20.0

        public var isFullSize: Bool { self == .fullSize }

        /// What was changed from the full-size program, for the checks' list; empty at full size.
        public func notes(units: LengthUnit) -> [String] {
            func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
            var out: [String] = []
            if scale < 1 {
                out.append("Fitted to the machine's X and Y travel: the layout is scaled to \(Int((scale * 100).rounded()))% "
                    + "(the square \(Int((40 * scale).rounded())) mm, circles 1, 5, \(AcceptanceTest.radii(scale).dropFirst(2).map { AcceptanceTest.mm($0) }.joined(separator: ", ")) mm).")
            }
            if let stickout {
                out.append("Fitted to the machine's Z travel: the clearance and park are \(len(clearance)) above the material, "
                    + "the scrap is \(len(thickness)) thick, and the program expects each bit to stick out \(len(stickout)) "
                    + "from the collet. Set the bits that way before you run it.")
            }
            return out
        }

        /// The fit for `machine`: full size when it fits, else the largest scale whose layout fits the X and Y travel;
        /// and on a Z axis too short to park 25 mm up with the starter bits' stickout, a 5 mm clearance and park, and a
        /// shorter stickout (no shorter than `shortestStickout`) and, if need be, thinner scrap, so the scrap, the
        /// clearance and the bit fit under the Z travel.
        public static func best(for machine: MachineProfile) -> Fit {
            var fit = Fit.fullSize
            let travel = machine.travel
            fit.scale = scales.first { s in
                let size = AcceptanceTest.layoutSize(scale: s)
                return size.x <= travel.x + 1e-9 && size.y <= travel.y + 1e-9
            } ?? scales.last!
            let stickout = AcceptanceTest.tools.map(\.stickout).max() ?? 0
            // The program's Z span with the bit's stickout, as `GCodeCheck.envelope` measures it. A machine that only
            // gets the "may exceed the Z travel" warning keeps the full-size program, as it always has.
            guard max(fit.park, fit.clearance) + AcceptanceTest.depth + stickout > travel.z + 1e-3 else { return fit }
            fit.clearance = shortClearance
            fit.park = shortClearance
            // Whole millimetres, or sixteenths of an inch on an inch machine, rounded down.
            func floored(_ mm: Double) -> Double {
                machine.outputUnits == .inch ? (mm / (1.0 / 16).inch).rounded(.down) * (1.0 / 16).inch : mm.rounded(.down)
            }
            let room = travel.z - fit.clearance
            let s = floored(min(stickout, max(shortestStickout, room - fit.thickness)))
            fit.stickout = s
            fit.thickness = max(1, min(fit.thickness, floored(room - s)))
            return fit
        }
    }

    /// Depth of every cut, mm.
    static let depth = 0.5

    static var tools: [Tool] {
        let lib = ToolLibrary.starter
        return [lib.tool(number: 1)!, lib.tool(number: 2)!]
    }

    /// The circles' radii at `scale`: 1 and 5 mm always, the others scaled.
    static func radii(_ scale: Double) -> [Double] { [1, 5, 10 * scale, 25 * scale, 50 * scale] }

    static func mm(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%g", v) }

    /// How far the program reaches from the work origin (where it parks) at `scale`, in X and Y, mm: the end of the
    /// last line, and the top of the largest circle's or the helix's arcs.
    static func layoutSize(scale s: Double) -> Vec2 {
        let (_, toolpaths) = build(machine: MachineProfile(), fit: Fit(scale: s, clearance: 10, park: 25, stickout: nil, thickness: 19))
        var hi = Vec2(0, 0)
        for tp in toolpaths {
            for m in tp.motions where m.kind != .dwell { hi = Vec2(max(hi.x, m.end.x), max(hi.y, m.end.y)) }
        }
        return hi
    }

    public static func job(machine: MachineProfile) -> (Project, [Toolpath]) {
        build(machine: machine, fit: Fit.best(for: machine))
    }

    static func build(machine: MachineProfile, fit: Fit) -> (Project, [Toolpath]) {
        var quarter = tools[0], eighth = tools[1]
        if let s = fit.stickout {
            quarter.stickout = min(quarter.stickout, s)
            eighth.stickout = min(eighth.stickout, s)
        }
        let sc = fit.scale
        let stock = Stock(width: 300 * sc, height: 200 * sc, thickness: fit.thickness, materialName: "Scrap for testing",
                          clearanceHeight: fit.clearance, plungeHeight: 2, homePosition: Vec3(0, 0, fit.park))
        var project = Project(name: "NativeCAM acceptance test", displayUnits: machine.outputUnits, stock: stock, machine: machine)
        project.notes = "Run in check mode, then as an air cut, then 0.5 mm deep in scrap."
        for note in fit.notes(units: machine.outputUnits) { project.notes += " " + note }
        let depth = -Self.depth, feed = 1000.0, plunge = 300.0
        func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "AC0E0000-0000-0000-0000-%012d", n))! }
        func at(_ x: Double, _ y: Double, _ z: Double) -> Vec3 { Vec3(x * sc, y * sc, z) }

        // Square, then the circles.
        var motions: [Motion] = [.rapid(at(20, 20, 2)), .feed(at(20, 20, depth), plunge)]
        for p in [at(60, 20, depth), at(60, 60, depth), at(20, 60, depth), at(20, 20, depth)] { motions.append(.feed(p, feed)) }
        motions.append(.rapid(at(20, 20, 2)))
        let radii = radii(sc)
        let circles: [(r: Double, c: Vec2)] = zip(radii, [Vec2(90, 30), Vec2(110, 30), Vec2(140, 30), Vec2(200, 40), Vec2(110, 120)])
            .map { ($0, $1 * sc) }
        for (k, circle) in circles.enumerated() {
            // Start in a different quadrant each time, so every quadrant change is crossed both ways.
            let start = Double(k % 4) * .pi / 2 + .pi / 4
            func point(_ a: Double) -> Vec3 { Vec3(circle.c.x + circle.r * cos(a), circle.c.y + circle.r * sin(a), depth) }
            let s = point(start)
            motions += [.rapid(Vec3(s.x, s.y, 2)), .feed(s, plunge)]
            for q in 1...4 {
                let a = k % 2 == 0 ? start + Double(q) * .pi / 2 : start - Double(q) * .pi / 2
                motions.append(Motion(kind: k % 2 == 0 ? .arcCCW : .arcCW, end: point(a), center: circle.c, feed: feed))
            }
            motions.append(.rapid(Vec3(s.x, s.y, 2)))
        }
        let shapes = Toolpath(id: id(1), name: "Square and circles 1-\(mm(radii.last!)) mm", tool: quarter, spindleRPM: 18000,
                              start: at(20, 20, stock.clearanceHeight), motions: motions)

        // Helix: three turns of quarter arcs down to the test depth, then a three-second dwell.
        let hc = Vec2(250, 140) * sc, hr = 15.0 * sc
        var helix: [Motion] = [.rapid(Vec3(hc.x + hr, hc.y, 2)), .feed(Vec3(hc.x + hr, hc.y, 0), plunge)]
        for q in 1...12 {
            let a = Double(q) * .pi / 2
            helix.append(Motion(kind: .arcCCW, end: Vec3(hc.x + hr * cos(a), hc.y + hr * sin(a), depth * Double(q) / 12),
                                center: hc, feed: feed))
        }
        helix += [Motion(kind: .dwell, end: Vec3(hc.x + hr, hc.y, depth), feed: 3), .rapid(Vec3(hc.x + hr, hc.y, 2))]
        let helixPath = Toolpath(id: id(2), name: "Helix and 3 s dwell", tool: eighth, spindleRPM: 18000,
                                 start: Vec3(hc.x + hr, hc.y, stock.clearanceHeight), motions: helix)

        // Back to the first tool: a line whose comment fills the controller's line limit.
        let long = Toolpath(id: id(3), name: "Second change back to T1 with a long toolpath name to fill the comment to the line limit",
                            tool: quarter, spindleRPM: 16000, start: at(270, 20, stock.clearanceHeight),
                            motions: [.rapid(at(270, 20, 2)), .feed(at(270, 20, depth), plunge), .feed(at(290, 20, depth), feed),
                                      .rapid(at(290, 20, 2))])
        return (project, [shapes, helixPath, long])
    }
}

/// The acceptance test program, posted and checked as every other export is (#233): the job checks that apply to its
/// toolpaths (machine travel, the bit's reach, spindle range, maximum feed, rapids into the material, tool numbers, a post
/// for the controller) and `GCodeCheck` on each file. Errors stop the file being written; warnings are shown first.
public struct AcceptanceProgram: Sendable {
    public var project: Project
    public var toolpaths: [Toolpath]
    public var post: any PostProcessor
    public var files: [PostedFile]
    /// The job checks on the program's toolpaths.
    public var jobIssues: [JobIssue]
    /// `GCodeCheck` on each file, with the file's suffix when the program is saved as several.
    public var fileIssues: [(file: String?, issue: GCodeCheck.Issue)]

    public var errorCount: Int { jobIssues.count { $0.severity == .error } + fileIssues.count { $0.issue.severity == .error } }
    public var warningCount: Int { jobIssues.count { $0.severity == .warning } + fileIssues.count { $0.issue.severity == .warning } }
    /// An error: the program isn't written, with no override (as `post` without `--force`, and the app's export).
    public var blocked: Bool { errorCount > 0 }

    /// Every check, worst first, one line each: "[error] Helix and 3 s dwell: …", "[warning] G-code: Line 12: …".
    public var lines: [String] {
        let job = jobIssues.map { (s: $0.severity, t: "[\($0.severity.rawValue)] \($0.operation.map { "\($0): " } ?? "")\($0.message)") }
        let file = fileIssues.map { (s: $0.issue.severity, t: "[\($0.issue.severity.rawValue)] G-code\($0.file ?? ""): \($0.issue.text)") }
        func rank(_ s: Severity) -> Int { s == .error ? 0 : s == .warning ? 1 : 2 }
        return (job + file).enumerated().sorted { (rank($0.element.s), $0.offset) < (rank($1.element.s), $1.offset) }.map(\.element.t)
    }
}

extension AcceptanceTest {
    /// The program for `machine`, posted and checked; nil when there's no post for its controller.
    public static func program(machine: MachineProfile) -> AcceptanceProgram? {
        let fit = Fit.best(for: machine)
        let (project, toolpaths) = build(machine: machine, fit: fit)
        guard let post = PostProcessors.post(for: project) else { return nil }
        // How the program was fitted to a small machine: the stickout it expects is the human's to set.
        var jobIssues = fit.notes(units: project.displayUnits).map { JobIssue(.info, $0) }
        for tp in toolpaths {
            // Hand-built toolpaths, so each is checked as a plain 2.5D cut on the line at its own depth.
            let op = CAMOperation(id: tp.id, name: tp.name, kind: .profile(ProfileParams(side: .on, depth: DepthSettings(
                cutDepth: -(tp.cuttingExtents?.min.z ?? 0)))), shapeIDs: [], tool: tp.tool)
            jobIssues += (tp.errors ?? []).map { JobIssue(.error, $0, operation: tp.name) }
            jobIssues += tp.warnings.map { JobIssue(.warning, $0, operation: tp.name) }
            // Not the chip-load advice: the program's feeds and speeds are fixed so every controller runs the same moves,
            // and it cuts 0.5 mm in scrap. It's about the finish and the bit's life, not a crash, a gouge or wrong G-code.
            let chipLoad = Set(CAMEngine.chipLoadIssues(tp, project: project, operation: op))
            jobIssues += CAMEngine.validate(tp, operation: op, project: project).filter { !chipLoad.contains($0) }
        }
        jobIssues += CAMEngine.sharedToolNumberIssues(toolpaths, machine: machine)
        let files = post.files(toolpaths)
        let fileIssues = files.flatMap { file in
            GCodeCheck.run(file.gcode, toolpaths: file.toolpaths, project: project, dialect: post.dialect)
                .map { (file: files.count > 1 ? file.suffix : nil, issue: $0) }
        }
        return AcceptanceProgram(project: project, toolpaths: toolpaths, post: post, files: files, jobIssues: jobIssues,
                                 fileIssues: fileIssues)
    }
}
