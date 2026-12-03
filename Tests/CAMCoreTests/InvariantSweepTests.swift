import Foundation
import Testing
@testable import CAMCore

/// The invariant sweep (#303). Every `Fixtures/**/*.nativecam` file and every demo is generated and posted, and the
/// output is checked against rules that hold for any job, not against bytes (goldens only prove the output hasn't
/// changed). A new fixture joins just by existing. One that's meant to trip warnings or errors, or that a known bug
/// breaks, says so in a `<fixture>.expect` sidecar next to it (`InvariantSweep.Expectations`); anything it doesn't list
/// fails, and so does a line nothing matches any more.
///
/// For each case:
/// - every warning and error from the job's checks and from `GCodeCheck` on each exported file is listed in the sidecar;
/// - each file, posted for Avid's Mach4 profile and every other controller NativeCAM writes, keeps the invariants in
///   `InvariantSweep.Invariant` (no rapid below the stock, no stop with the spindle on, no zero feed, G93 feeds in
///   bounds, lines within the controller's limit, header extents that match the moves);
/// - every message is in the project's units, generated as saved and again with the display units flipped;
/// - the posted file doesn't go into the models its toolpaths follow (`InvariantSweep.gouges`), and a rotary job's setup
///   sheet gives the X along the blank the file cuts (`InvariantSweep.sheetX`).
///
/// One case per fixture, so they run side by side (#246). A sample of them also runs on every catalogue machine
/// (`everyCatalogueMachine`).
struct InvariantSweepTests {
    @Test func theSweepFindsTheFixturesAndDemos() {
        #expect(InvariantSweep.cases.count > 300, "\(InvariantSweep.cases.count)")
        #expect(InvariantSweep.cases.filter { $0.hasPrefix("demo: ") }.count == InvariantSweep.demos.count)
    }

    /// Every sidecar sits next to a fixture (or names a demo), and reads cleanly.
    @Test func everySidecarBelongsToACaseAndReads() {
        let root = InvariantSweep.fixturesRoot
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let sidecars = files.filter { $0.pathExtension == "expect" }.map { $0.resolvingSymlinksInPath() }
        let owned = Set(InvariantSweep.cases.map { InvariantSweep.expectationsURL($0).resolvingSymlinksInPath().path })
        let orphans = sidecars.filter { !owned.contains($0.path) }.map(\.lastPathComponent)
        #expect(orphans.isEmpty, "sidecars with no fixture or demo: \(orphans)")
        for url in sidecars {
            let e = InvariantSweep.Expectations.load(url)
            #expect(e.problems.isEmpty, "\(url.lastPathComponent): \(e.problems)")
            #expect(!e.entries.isEmpty, "\(url.lastPathComponent) lists nothing; delete it")
        }
    }

    @Test func theSidecarFormat() {
        let e = InvariantSweep.Expectations.parse("""
            # A comment.

            warning: Cuts 0.0200 in into the spoilboard
            error: more than the machine's [#151]
            broken: rapid-below-stock #999 the post's park move
            broken: line-length@grbl #998
            broken: rapid-below-stock
            broken: no-such-rule #1
            note: what
            """)
        #expect(e.entries.map(\.kind) == [.warning, .error, .broken, .broken])
        #expect(e.entries[1].text == "more than the machine's" && e.entries[1].issue == 151)
        #expect(e.entries[2].text == "rapid-below-stock" && e.entries[2].issue == 999 && e.entries[2].post == nil)
        #expect(e.entries[3].post == "grbl" && e.entries[3].issue == 998)
        #expect(e.problems.count == 3, "\(e.problems)")
    }

    @Test func theUnitScanIgnoresNamesAndQuotes() {
        let names = ["1/4 in Down-cut", "6 mm End Mill"]
        #expect(InvariantSweep.foreignUnit(in: "Cuts 0.5 mm into the spoilboard.", units: .inch, names: []) == "0.5 mm")
        #expect(InvariantSweep.foreignUnit(in: "Cuts 0.0200 in into the spoilboard.", units: .inch, names: []) == nil)
        #expect(InvariantSweep.foreignUnit(in: "Cuts 0.0200 in into the spoilboard.", units: .mm, names: []) == "0.0200 in")
        #expect(InvariantSweep.foreignUnit(in: "Depth exceeds the cutting length of 6 mm End Mill.", units: .inch, names: names) == nil)
        #expect(InvariantSweep.foreignUnit(in: "Uses “6 mm bit” here.", units: .inch, names: []) == nil)
        #expect(InvariantSweep.foreignUnit(in: "Cuts 3 in a row.", units: .mm, names: []) == "3 in")
        #expect(InvariantSweep.foreignUnit(in: "It reaches 1.2000 in (30.480 mm) from the axis.", units: .inch, names: []) == nil)
        #expect(InvariantSweep.foreignUnit(in: "It reaches 30.480 mm (1.2000 in) from the axis.", units: .mm, names: []) == nil)
        // A range in both systems (#309); a range in the other system alone is still caught.
        #expect(InvariantSweep.foreignUnit(in: "No circles 7.5–8.5 mm (0.295–0.335 in) across.", units: .inch, names: []) == nil)
        #expect(InvariantSweep.foreignUnit(in: "No circles 7.5–8.5 mm across.", units: .inch, names: []) == "8.5 mm")
    }

    /// Each invariant fires on a file that breaks it, and stays quiet on one that doesn't.
    @Test func eachInvariantCatchesABadFile() {
        let flat = Project.demoSign()
        func broken(_ gcode: String, _ p: Project = flat, _ d: Dialect = .avidMach4) -> Set<String> {
            Set(InvariantSweep.check(gcode, project: p, dialect: d, tools: [1: 3.175]).map(\.invariant.rawValue))
        }
        let top = flat.stock.toWork(Vec3(0, 0, 0)).z
        func z(_ belowTop: Double) -> String { String(format: "Z%.3f", top + belowTop) }
        let head = "G21 G90\nT1 M6\nG00 \(z(10))\nM03 S18000\n"
        let end = "G00 \(z(10))\nM05\nM30\n"

        // A clean file: down at a feed, back up, over, down a rapid into what was cut, and on.
        let clean = head + "G00 X10 Y10\nG00 \(z(1))\nG01 \(z(-3)) F500\nG01 X30\nG00 \(z(1))\nG00 X20\nG00 \(z(-2.5))\nG01 \(z(-3))\n" + end
        #expect(broken(clean).isEmpty, "\(InvariantSweep.check(clean, project: flat, dialect: .avidMach4, tools: [1: 3.175]))")
        // A rapid down into uncut material, and one sideways below the top.
        #expect(broken(head + "G00 X10 Y10\nG00 \(z(-2))\nG01 \(z(-3)) F500\n" + end) == ["rapid-below-stock"])
        #expect(broken(head + "G00 X10 Y10\nG00 \(z(1))\nG01 \(z(-3)) F500\nG00 X40\n" + end) == ["rapid-below-stock"])
        // Clear of the stock's edge, a rapid may go down: the bit's in the air.
        #expect(broken(head + "G00 X-10 Y10\nG00 \(z(-2))\nG01 \(z(-3)) F500\n" + end).isEmpty)
        // A stop with the spindle on; F0.
        #expect(broken(head + "M00\n" + end) == ["stop-spindle-on"])
        #expect(broken(head + "M05\nM00\nM03\n" + end).isEmpty)
        #expect(broken(head + "G00 X10 Y10\nG00 \(z(1))\nG01 \(z(-3)) F0\n" + end) == ["feed"])
        // A line too long for Grbl.
        #expect(broken("(" + String(repeating: "x", count: 100) + ")\n" + head + end, flat, Dialect.for(flat.machine.onController("grbl"))!).contains("line-length"))
        // Header extents that miss the cut.
        let extents = "(Program extents: X10.000 to X30.000  Y10.000 to Y10.000  \(z(-3)) to \(z(1)))\n"
        #expect(broken(extents + clean).isEmpty)
        #expect(broken(extents + head + "G00 X10 Y10\nG00 \(z(1))\nG01 \(z(-3)) F500\nG01 X50\n" + end) == ["header-extents"])

        // G93 on a rotary job: a turn of 360° at radius 10 mm in 1/1000 min is 62,832 mm/min at the tip.
        var rotary = Project.demoPawn().heldAtJawFace()
        rotary.machine.rotary?.turnSpeed = 36000
        let r0 = "G21 G90\nM03 S18000\nG00 X0 Y0 Z30 A0\nG01 Z10 F500\n"
        #expect(broken(r0 + "G93 G01 X1 A360 F1000\nG94\nM05\nM30\n", rotary) == ["g93-feed"])
        #expect(broken(r0 + "G93 G01 X1 A3.6 F1\nG94\nM05\nM30\n", rotary).isEmpty)
        // Turning faster than the axis: 360° in a hundredth of a minute is 36,000°/min, at its limit; 720° isn't.
        #expect(broken(r0 + "G93 G01 X0 Z0 A720 F100\nG94\nM05\nM30\n", rotary) == ["g93-feed"])
    }

    /// The setup sheet's X check fires when the sheet and the file disagree along the blank, and on a sheet that
    /// disagrees with itself; it's quiet on the real pair.
    @Test func theSheetXCheckCatchesAMismatch() throws {
        let p = try InvariantSweep.project("turned-profile/candlestick-mm.nativecam")
        let job = CAMEngine.generate(p)
        let output = try #require(JobExport.files(p, job: job))
        let gcode = output.files.map(\.gcode), d = output.post.dialect
        let html = SetupSheet.html(project: p, job: job)
        func check(_ html: String, _ gcode: [String]) -> [String] {
            InvariantSweep.sheetX(html, gcode: gcode, project: p, job: job, dialect: d).map(\.detail)
        }
        #expect(check(html, gcode).isEmpty, "\(check(html, gcode))")
        // The checks must have something to read: the cutting extents and the turned part.
        #expect(html.contains("along the blank") && html.contains("turns a part"))

        // The file 25 mm along, the grip's length: the #296 mistake, X counted from the blank's end.
        let shifted = gcode.map { g in
            g.components(separatedBy: "\n").map { line -> String in
                guard !line.hasPrefix("("), let r = line.range(of: #"X-?\d+\.\d+"#, options: .regularExpression),
                      let x = Double(line[r].dropFirst()) else { return line }
                return line.replacingCharacters(in: r, with: String(format: "X%.3f", x + 25))
            }.joined(separator: "\n")
        }
        let found = check(html, shifted)
        #expect(found.contains { $0.contains("cutting extents") }, "\(found)")
        #expect(found.contains { $0.contains("the sheet turns") }, "\(found)")

        // A sheet whose stub doesn't add up: 45.0 mm at the chuck end, 25.0 mm in the jaws, 20.0 mm showing.
        let badStub = html.replacingOccurrences(of: "stub of 45.0 mm", with: "stub of 47.0 mm")
        #expect(badStub != html)
        #expect(check(badStub, gcode).contains { $0.contains("in the jaws isn't") }, "\(check(badStub, gcode))")
        // A part that starts where the jaws hide it.
        let badStart = html.replacingOccurrences(of: "from X 20.0 mm to", with: "from X 45.0 mm to")
        #expect(badStart != html)
        #expect(check(badStart, gcode).contains { $0.contains("chuck stub puts it") }, "\(check(badStart, gcode))")
    }

    /// The gouge check fires on a finish move lowered into the model, and is quiet on the file as posted.
    @Test func theGougeCheckCatchesALoweredMove() throws {
        let p = Project.demoRelief()
        let job = CAMEngine.generate(p)
        let output = try #require(JobExport.files(p, job: job))
        let f = try #require(output.files.first)
        let d = output.post.dialect
        func gouges(_ g: String) -> [InvariantSweep.Violation] { InvariantSweep.gouges(g, toolpaths: f.toolpaths, project: f.project, dialect: d) }
        #expect(gouges(f.gcode).isEmpty, "\(gouges(f.gcode))")

        // Lower one Z move of the finish, well inside the relief, by 0.004 in (0.10 mm), then by 0.0005 in (0.0127 mm,
        // under the tolerance).
        let rows = f.gcode.components(separatedBy: "\n")
        let start = try #require(rows.firstIndex { $0.contains("Toolpath: Finish relief") })
        let units = p.machine.outputUnits
        func lowered(by drop: Double) throws -> (String, Int) {
            var r = rows
            for i in (start + 400)..<r.count {
                guard r[i].hasPrefix("G01"), let z = r[i].range(of: #"Z-?\d+\.\d+"#, options: .regularExpression),
                      let v = Double(r[i][z].dropFirst()), v < -0.05 else { continue }
                r[i] = r[i].replacingCharacters(in: z, with: String(format: "Z%.4f", v - drop))
                return (r.joined(separator: "\n"), i + 1)
            }
            throw CancellationError()
        }
        let (deep, line) = try lowered(by: units == .inch ? 0.004 : 0.1)
        let found = gouges(deep)
        #expect(found.count == 1 && found[0].invariant == .gouge && found[0].detail.hasPrefix("Finish relief: line \(line) "), "\(found)")
        #expect(gouges(try lowered(by: units == .inch ? 0.0005 : 0.0127).0).isEmpty)
    }

    /// The depth is measured square to the surface: on a 45° slope, the vertical depth over √2; a hair into a wall,
    /// the hair, not the wall's height.
    @Test func theGougeDepthIsSquareToTheSurface() {
        let slope = InvariantSweep.gougeDepth(Vec3(0, 0, -1), vertical: 1) { $0.x }
        #expect(abs(slope - 1 / 2.0.squareRoot()) < 1e-3, "\(slope)")
        let wall = InvariantSweep.gougeDepth(Vec3(0.02, 0, 0), vertical: 10) { $0.x > 0 ? 10 : 0 }
        #expect(abs(wall - 0.02) < 1e-3, "\(wall)")
        let flat = InvariantSweep.gougeDepth(Vec3(5, 5, -0.3), vertical: 0.3) { _ in 0 }
        #expect(abs(flat - 0.3) < 1e-6, "\(flat)")
    }

    @Test(arguments: InvariantSweep.cases)
    func invariants(_ name: String) throws {
        let project = try InvariantSweep.project(name)
        let expected = InvariantSweep.Expectations.load(InvariantSweep.expectationsURL(name))
        #expect(expected.problems.isEmpty, "\(name).expect: \(expected.problems)")

        let found = Self.outcome(project, everyPost: true, flippedUnits: true)
        let (unexpected, used) = Self.match(found, expected)
        #expect(unexpected.isEmpty, "\(name) trips what its .expect doesn't list:\n\(unexpected.joined(separator: "\n"))")
        let stale = expected.entries.indices.filter { !used.contains($0) }.map { expected.entries[$0] }
        let staleLines = stale.map { "line \($0.line): \($0.kind.rawValue): \($0.text)\($0.post.map { "@" + $0 } ?? "")" }
        #expect(stale.isEmpty, "\(name).expect lists what no longer happens (fixed? delete the line):\n\(staleLines.joined(separator: "\n"))")
    }

    /// What a project trips: its warnings and errors (as "<toolpath>: <message>" and "G-code: <message>"), and the
    /// invariants its files break, posted through its own machine's post and, with `everyPost`, every other; with
    /// `flippedUnits`, the units scan runs again on the job generated with the display units flipped; with `gouges`,
    /// the posted moves are checked against the models they follow.
    static func outcome(_ project: Project, everyPost: Bool, flippedUnits: Bool, gouges: Bool = true) -> (reported: [(Severity, String)], violations: [InvariantSweep.Violation]) {
        let job = CAMEngine.generate(project)
        // No files: the machine has no post (nil, reported as `post` reports it), or nothing to cut anywhere (no files, #305).
        let output = JobExport.files(project, job: job)
        let files = output?.files ?? []
        let dialect = output?.post.dialect ?? Dialect.for(project.machine) ?? .avidMach4

        var reported: [(Severity, String)] = job.issues.filter { $0.severity != .info }
            .map { ($0.severity, ($0.operation.map { $0 + ": " } ?? "") + $0.message) }
        var messages = job.issues.map(\.message)
        if output == nil {
            let why = PostProcessors.unavailableReason(for: project.machine) ?? "No post processor for this machine."
            reported.append((.error, "G-code: " + why))
            messages.append(why)
        }
        for file in files {
            let checks = GCodeCheck.run(file.gcode, toolpaths: file.toolpaths, project: file.project, dialect: dialect)
            reported += checks.filter { $0.severity != .info }.map { ($0.severity, "G-code: " + $0.message) }
            messages += checks.map(\.message)
        }

        // The invariants, through this machine's post.
        var violations = Self.check(files, dialect: dialect)
        // The posted moves against the models they follow, after arc fitting and rounding.
        for f in files where gouges {
            violations += InvariantSweep.gouges(f.gcode, toolpaths: f.toolpaths, project: f.project, dialect: dialect)
        }
        // Every order dependency between toolpaths prints on the setup sheet (#374).
        violations += InvariantSweep.sheetDepends(SetupSheet.html(project: project, job: job), job: job)
        // A rotary job's setup sheet against its file.
        if project.stock.rotary != nil, !files.isEmpty {
            violations += InvariantSweep.sheetX(SetupSheet.html(project: project, job: job), gcode: files.map(\.gcode),
                                                project: project, job: job, dialect: dialect)
        }
        // And through every other post.
        if everyPost {
            for family in InvariantSweep.controllerFamilies {
                var machine = project.machine
                machine.customPost = nil
                machine = machine.onController(family)
                guard let other = Dialect.for(machine), other.id != output?.post.dialect.id else { continue }
                var p = project
                p.machine = machine
                guard let files = JobExport.files(p, job: Self.onMachine(job, machine))?.files else { continue }
                violations += Self.check(files, dialect: other)
            }
        }

        // Messages in the project's units, and again with the display units flipped.
        let names = InvariantSweep.names(project)
        func units(_ messages: [String], _ u: LengthUnit) {
            for m in Set(messages) {
                if let token = InvariantSweep.foreignUnit(in: m, units: u, names: names) {
                    violations.append(.init(invariant: .units, post: dialect.id, detail: "“\(token)” in a \(u.symbol) project: \(m)"))
                }
            }
        }
        units(messages, project.displayUnits)
        if flippedUnits {
            var flipped = project
            flipped.displayUnits = project.displayUnits == .inch ? .mm : .inch
            let flippedJob = CAMEngine.generate(flipped)
            var flippedMessages = flippedJob.issues.map(\.message)
            if let files = JobExport.files(flipped, job: flippedJob)?.files {
                for f in files {
                    flippedMessages += GCodeCheck.run(f.gcode, toolpaths: f.toolpaths, project: f.project, dialect: dialect).map(\.message)
                }
            }
            units(flippedMessages, flipped.displayUnits)
        }
        return (reported, violations)
    }

    /// `found` against a sidecar: what it doesn't list (as "warning: …", "error: …" and "broken: …" lines, sorted), and
    /// the indices of the entries something matched.
    static func match(_ found: (reported: [(Severity, String)], violations: [InvariantSweep.Violation]),
                      _ expected: InvariantSweep.Expectations) -> (unexpected: [String], used: Set<Int>) {
        var used = Set<Int>()
        var unexpected: [String] = []
        for (severity, text) in Set(found.reported.map { "\($0.0.rawValue)\u{1}\($0.1)" }).sorted().map({ s -> (Severity, String) in
            let parts = s.components(separatedBy: "\u{1}")
            return (Severity(rawValue: parts[0])!, parts[1])
        }) {
            let kind: InvariantSweep.Expectations.Entry.Kind = severity == .error ? .error : .warning
            let hits = expected.entries.indices.filter { expected.entries[$0].kind == kind && text.contains(expected.entries[$0].text) }
            if hits.isEmpty { unexpected.append("\(kind.rawValue): \(text)") }
            used.formUnion(hits)
        }
        var seen = Set<String>()
        for v in found.violations where seen.insert(v.description).inserted {
            let hits = expected.entries.indices.filter {
                let e = expected.entries[$0]
                return e.kind == .broken && e.text == v.invariant.rawValue && (e.post == nil || e.post == v.post)
            }
            if hits.isEmpty { unexpected.append("broken: \(v)") }
            used.formUnion(hits)
        }
        return (unexpected, used)
    }

    // MARK: Every catalogue machine

    /// The cases every catalogue machine runs in each test run: the demo sign (V-carve, pocket, drill and profile), the
    /// 3D relief, nesting on one sheet and on several, the turned pawn, a two-sided job and a stepped chamfer. The
    /// table leg's wrapped rotary work is left to the full sweep: it alone would double the cost.
    /// `NATIVECAM_SWEEP_FULL=1` runs every case on every machine instead.
    static let machineSample = ["demo: demo-sign", "demo: demo-relief", "demo: demo-nesting", "demo: demo-nesting-sheets",
                                "demo: demo-pawn", "flip/meet-through.nativecam", "chamfer/overcut-laps-stepped.nativecam"]
    static let fullSweep = ProcessInfo.processInfo.environment["NATIVECAM_SWEEP_FULL"] == "1"
    static let updating = ProcessInfo.processInfo.environment["NATIVECAM_UPDATE_GOLDENS"] == "1"
    static let machineGoldens = InvariantSweep.fixturesRoot.appendingPathComponent("invariant-sweep/machines")

    /// Each case on each machine in the catalogue (its default controller, keeping the case's rotary axis), posted
    /// with that machine's post: what it trips beyond the case's sidecar is that machine's fallout, a smaller
    /// machine's travel errors say. The gouge check is left out: it depends on the machine only through the file's
    /// units, decimals and arc fitting, and the main sweep runs it on every case. The sample's fallout is pinned in `invariant-sweep/machines/<id>.golden`; accept an
    /// intended change with `NATIVECAM_UPDATE_GOLDENS=1` (the golden's `#` lines are kept, for the issue behind any
    /// `broken:` line). The full sweep writes each machine's to `.build/invariant-sweep-machines/<id>.txt` and fails on
    /// a `broken:` line only.
    @Test(arguments: MachineCatalogue.builtIn.entries.map(\.id))
    func everyCatalogueMachine(_ id: String) throws {
        let entry = try #require(MachineCatalogue.builtIn.entries.first { $0.id == id })
        var lines: [String] = []
        for name in Self.fullSweep ? InvariantSweep.cases : Self.machineSample {
            var project = try InvariantSweep.project(name)
            var machine = entry.profile()
            machine.rotary = project.machine.rotary
            project.machine = machine
            let expected = InvariantSweep.Expectations.load(InvariantSweep.expectationsURL(name))
            lines += Self.match(Self.outcome(project, everyPost: false, flippedUnits: false, gouges: false), expected).unexpected.map { "\(name) | \($0)" }
        }
        let body = lines.joined(separator: "\n")
        if Self.fullSweep {
            let dir = InvariantSweep.fixturesRoot.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(".build/invariant-sweep-machines")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try (body + "\n").write(to: dir.appendingPathComponent(id + ".txt"), atomically: true, encoding: .utf8)
            let broken = lines.filter { $0.contains(" | broken: ") }
            #expect(broken.isEmpty, "\(entry.displayName) breaks invariants:\n\(broken.joined(separator: "\n"))")
            return
        }
        let url = Self.machineGoldens.appendingPathComponent(id + ".golden")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let comments = old.components(separatedBy: "\n").filter { $0.hasPrefix("#") }
        let header = comments.isEmpty
            ? ["# Invariant sweep (#303): what \(entry.displayName) trips in the machine sample beyond each case's sidecar.",
               "# Written by NATIVECAM_UPDATE_GOLDENS=1 scripts/test.sh --filter InvariantSweepTests; these # lines are kept."]
            : comments
        let text = (header + lines).joined(separator: "\n") + "\n"
        if Self.updating {
            try FileManager.default.createDirectory(at: Self.machineGoldens, withIntermediateDirectories: true)
            if old != text { try text.write(to: url, atomically: true, encoding: .utf8) }
            return
        }
        guard !old.isEmpty else {
            Issue.record("No golden invariant-sweep/machines/\(id).golden. Run with NATIVECAM_UPDATE_GOLDENS=1 to create it.")
            return
        }
        let was = Set(old.components(separatedBy: "\n").filter { !$0.hasPrefix("#") && !$0.isEmpty })
        let now = Set(lines)
        #expect(now.subtracting(was).isEmpty, "\(entry.displayName) newly trips:\n\(now.subtracting(was).sorted().joined(separator: "\n"))")
        #expect(was.subtracting(now).isEmpty, "\(entry.displayName) no longer trips:\n\(was.subtracting(now).sorted().joined(separator: "\n"))")
    }

    /// Checks a job's files in order, each tile, sheet and side's files sharing what they've cut.
    static func check(_ files: [JobExport.File], dialect: Dialect) -> [InvariantSweep.Violation] {
        var cleared: [String: InvariantSweep.Cleared] = [:]
        return files.flatMap { f in
            let frame = "\(f.tile ?? -1) \(f.sheet ?? -1) \(f.side.map { "\($0)" } ?? "")"
            var tools: [Int: Double] = [:]
            for tp in f.toolpaths { tools[tp.tool.number] = tp.tool.radius }
            return InvariantSweep.check(f.gcode, project: f.project, dialect: dialect, tools: tools,
                                        cleared: &cleared[frame, default: InvariantSweep.Cleared()])
        }
    }

    /// `job` for a project on `machine`: each sheet's and side's own project too, as their files are posted from them.
    static func onMachine(_ job: JobResult, _ machine: MachineProfile) -> JobResult {
        var j = job
        j.sheets = job.sheets?.map { s in
            var s = s
            s.project.machine = machine
            s.job = onMachine(s.job, machine)
            return s
        }
        j.sides = job.sides?.map { s in
            var s = s
            s.project.machine = machine
            s.job = onMachine(s.job, machine)
            return s
        }
        return j
    }
}
