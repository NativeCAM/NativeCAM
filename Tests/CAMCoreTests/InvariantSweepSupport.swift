import Foundation
@testable import CAMCore

/// The invariant sweep (#303): every saved fixture and every demo, posted, checked against rules that hold for any job,
/// rather than against bytes. See `InvariantSweepTests` and docs/development.md ("The invariant sweep").
enum InvariantSweep {
    // MARK: The cases

    static let fixturesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures").resolvingSymlinksInPath()
    /// Where the demos' sidecars live, as `<demo>.expect` (a demo has no file to sit next to).
    static let demoExpectations = fixturesRoot.appendingPathComponent("invariant-sweep").appendingPathComponent("demos")

    /// The demos the CLI writes (`demo`, `demo3d`, `demonest`, `demosheets`) and the app's rotary demos.
    static let demos: [String: @Sendable () -> Project] = [
        "demo-sign": { .demoSign() },
        "demo-relief": { .demoRelief() },
        "demo-nesting": { .demoNesting() },
        "demo-nesting-sheets": { .demoNestingSheets() },
        "demo-pawn": { .demoPawn().heldAtJawFace() },
        "demo-table-leg": { .demoTableLeg().heldAtJawFace() },
    ]

    /// Every case: "demo: <name>" for the demos, then each fixture's path under Fixtures/, sorted.
    static let cases: [String] = {
        let files = FileManager.default.enumerator(at: fixturesRoot, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        let saved = files.filter { $0.pathExtension == "nativecam" }
            .map { String($0.resolvingSymlinksInPath().path.dropFirst(fixturesRoot.path.count + 1)) }.sorted()
        return demos.keys.sorted().map { "demo: " + $0 } + saved
    }()

    static func project(_ name: String) throws -> Project {
        if name.hasPrefix("demo: "), let make = demos[String(name.dropFirst(6))] { return make() }
        return try Project.decode(Data(contentsOf: fixturesRoot.appendingPathComponent(name)))
    }

    static func expectationsURL(_ name: String) -> URL {
        if name.hasPrefix("demo: ") { return demoExpectations.appendingPathComponent(String(name.dropFirst(6)) + ".expect") }
        return fixturesRoot.appendingPathComponent(name).deletingPathExtension().appendingPathExtension("expect")
    }

    // MARK: The sidecar

    /// A fixture's `.expect` sidecar: what it's meant (or known) to trip. One entry per line; `#` starts a comment line.
    ///
    ///     error: <text>                    an error whose "<toolpath>: <message>" contains <text>
    ///     warning: <text>                  the same for a warning
    ///     broken: <invariant>[@<post>] #<issue>   an invariant the fixture breaks, because of the bug in <issue>
    ///
    /// Any line may end in `[#<issue>]` naming the bug behind it. A `broken:` line must name one. Every warning and
    /// error the job and the export checks report must match an `error:` or `warning:` line, every broken invariant a
    /// `broken:` line, and every line something it matches, so a line goes stale (and fails) once its bug is fixed.
    struct Expectations: Equatable {
        struct Entry: Equatable {
            enum Kind: String { case error, warning, broken }
            var kind: Kind
            /// The message text to look for, or the invariant's name.
            var text: String
            /// For `broken:`, the post it's limited to (`Dialect.id`); nil for every post.
            var post: String?
            var issue: Int?
            var line: Int
        }

        var entries: [Entry] = []
        /// Lines that couldn't be read, as "line n: why".
        var problems: [String] = []

        static func parse(_ text: String) -> Expectations {
            var out = Expectations()
            for (i, raw) in text.components(separatedBy: .newlines).enumerated() {
                var line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                guard let colon = line.firstIndex(of: ":"), let kind = Entry.Kind(rawValue: String(line[..<colon])) else {
                    out.problems.append("line \(i + 1): starts with neither error:, warning: nor broken:")
                    continue
                }
                line = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                var issue: Int?
                if kind == .broken {
                    // broken: <invariant>[@post] #<n> [note]
                    let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
                    if parts.count >= 2, parts[1].hasPrefix("#"), let n = Int(parts[1].dropFirst()) { issue = n }
                    guard let name = parts.first, issue != nil else {
                        out.problems.append("line \(i + 1): a broken: line must name its bug as #<issue>")
                        continue
                    }
                    let scoped = name.split(separator: "@", maxSplits: 1).map(String.init)
                    guard Invariant(rawValue: scoped[0]) != nil else {
                        out.problems.append("line \(i + 1): no invariant called \(scoped[0])")
                        continue
                    }
                    out.entries.append(Entry(kind: kind, text: scoped[0], post: scoped.count > 1 ? scoped[1] : nil,
                                             issue: issue, line: i + 1))
                    continue
                }
                if line.hasSuffix("]"), let open = line.range(of: "[#", options: .backwards),
                   let n = Int(line[open.upperBound..<line.index(before: line.endIndex)]) {
                    issue = n
                    line = String(line[..<open.lowerBound]).trimmingCharacters(in: .whitespaces)
                }
                guard !line.isEmpty else {
                    out.problems.append("line \(i + 1): no message text")
                    continue
                }
                out.entries.append(Entry(kind: kind, text: line, post: nil, issue: issue, line: i + 1))
            }
            return out
        }

        static func load(_ url: URL) -> Expectations {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return Expectations() }
            return parse(text)
        }
    }

    // MARK: The invariants

    /// The rules PR 1 of #303 checks. The raw value is the name a `broken:` line uses.
    enum Invariant: String, CaseIterable {
        /// A G00 moves sideways below the stock top, or down below it where nothing has been cut yet.
        case rapidBelowStock = "rapid-below-stock"
        /// An M00 or M01 (OpenSBP: a bare PAUSE) with the spindle running.
        case stopWithSpindleOn = "stop-spindle-on"
        /// An F word (OpenSBP: an MS or JS speed) of zero or less.
        case feed = "feed"
        /// A G93 move whose F is out of bounds: above `RotaryWrap.maxInverseTime`, turning the axis faster than its turn
        /// speed, or moving the tip faster than the machine's maximum feed with no warning from `GCodeCheck` (#317).
        case inverseTimeFeed = "g93-feed"
        /// A line longer than the controller reads.
        case lineLength = "line-length"
        /// A message with a length in the other unit system from the project's.
        case units = "units"
        /// The header's "Program extents" disagree with the feed moves the file makes.
        case headerExtents = "header-extents"
        /// A rotary setup sheet's X along the blank (cutting extents, a turned part's ends and stubs) disagrees with the
        /// X the G-code moves to, or with itself (#296).
        case sheetX = "sheet-x"
        /// A note or check that says one toolpath relies on another (`JobIssue.dependsOn`) isn't in the setup sheet's
        /// “Depends on other toolpaths” section, with what it depends on (#374).
        case sheetDepends = "sheet-depends"
        /// A feed move of the posted file (after arc fitting and rounding) cuts into the model it finishes, roughs, flutes
        /// or profiles round, by more than `gougeTolerance` square to its surface.
        case gouge = "gouge"
    }

    struct Violation: Hashable, CustomStringConvertible {
        var invariant: Invariant
        /// The post's `Dialect.id`.
        var post: String
        var detail: String
        var description: String { "\(invariant.rawValue)@\(post): \(detail)" }
    }

    /// The posts every fixture is posted through: Avid's Mach4 profile and each controller NativeCAM writes.
    static let controllerFamilies = ["mach4", "grbl", "grblHAL", "fluidNC", "carbideMotion", "linuxCNC", "masso",
                                     "centroid", "buildbotics", "openSBP", "richAuto"]

    /// Where earlier files of the same job (on the same tile, sheet and side) have cut: the lowest Z reached in each 2 mm
    /// cell, in work coordinates. A controller that can't stop for a tool change gets a file per tool, and the second
    /// one's rapids go down into what the first cut.
    struct Cleared {
        var cells: [Int64: Double] = [:]
        static let cell = 2.0
        static func key(_ i: Int, _ j: Int) -> Int64 { Int64(i) << 32 ^ Int64(UInt32(bitPattern: Int32(j))) }
        static func index(_ v: Double) -> Int { Int((v / cell).rounded(.down)) }

        /// Every cell the bit (radius `r`) covers with its tip at `p`.
        mutating func cut(_ p: Vec3, radius r: Double) {
            let reach = Int((r / Self.cell).rounded(.up))
            let i = Self.index(p.x), j = Self.index(p.y)
            for di in -reach...reach {
                for dj in -reach...reach {
                    let cx = (Double(i + di) + 0.5) * Self.cell, cy = (Double(j + dj) + 0.5) * Self.cell
                    // The cell's nearest point to the tip within the radius.
                    let nx = min(max(p.x, cx - Self.cell / 2), cx + Self.cell / 2), ny = min(max(p.y, cy - Self.cell / 2), cy + Self.cell / 2)
                    guard hypot(nx - p.x, ny - p.y) <= r else { continue }
                    let k = Self.key(i + di, j + dj)
                    if let z = cells[k], z <= p.z { continue }
                    cells[k] = p.z
                }
            }
        }

        /// Whether the cell under `p` has been cut down to its Z.
        func isCut(_ p: Vec3, tolerance: Double) -> Bool {
            cells[Self.key(Self.index(p.x), Self.index(p.y))].map { $0 <= p.z + tolerance } ?? false
        }
    }

    /// Checks one posted file. `tools` gives each tool number's radius (mm); `cleared` carries what earlier files of the
    /// same frame cut, and gains what this one cuts.
    static func check(_ gcode: String, project: Project, dialect: Dialect, tools: [Int: Double] = [:]) -> [Violation] {
        var cleared = Cleared()
        return check(gcode, project: project, dialect: dialect, tools: tools, cleared: &cleared)
    }

    static func check(_ gcode: String, project: Project, dialect: Dialect, tools: [Int: Double], cleared: inout Cleared) -> [Violation] {
        var out: [Violation] = []
        func add(_ i: Invariant, _ detail: String) { out.append(Violation(invariant: i, post: dialect.id, detail: detail)) }

        var rows = gcode.components(separatedBy: "\n")
        if rows.last == "" { rows.removeLast() }
        rows = rows.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }

        if let limit = dialect.maxLineLength, let n = rows.firstIndex(where: { $0.count > limit }) {
            add(.lineLength, "line \(n + 1) is \(rows[n].count) characters; \(dialect.name) reads at most \(limit)")
        }

        if dialect.language == .openSBP {
            out += checkOpenSBP(rows, dialect: dialect)
            out += rapids(OpenSBPParser.parse(gcode, units: project.machine.outputUnits), rows: rows, project: project,
                          dialect: dialect, machineMoves: [], tools: tools, cleared: &cleared)
            return out
        }

        // A G93 move over the machine's maximum feed is a finding only when `GCodeCheck` doesn't warn of it (#317).
        let tipWarned = dialect.readsBack && (try? GCodeParser.parse(gcode, dwellUnit: dialect.dwell.parserUnit)).map {
            !GCodeCheck.inverseTimeSpeed($0, project: project, dialect: dialect).isEmpty } == true

        // Stops, spindle and feeds, line by line.
        var spindleOn = false
        var inverse = false
        var units: LengthUnit = project.machine.outputUnits
        var absolute = true
        var x: Double?, y: Double?, z: Double?, a: Double?
        let frame = RotaryFrame(project)
        let turnSpeed = project.machine.rotary?.turnSpeed
        let q = units.toMM(pow(10, -Double(dialect.coordinateDecimals(units))))
        var reported = Set<Invariant>()
        var machineMoves = Set<Int>()
        for (index, raw) in rows.enumerated() {
            let n = index + 1
            let code = GCodeParser.stripComments(raw).uppercased().trimmingCharacters(in: .whitespaces)
            guard !code.isEmpty, !code.hasPrefix("%"), let words = try? GCodeParser.tokenize(code, lineNo: n) else { continue }
            var gs: [Double] = [], ms: [Int] = [], v: [Character: Double] = [:]
            for (letter, value) in words {
                switch letter {
                case "G": gs.append(value)
                case "M": ms.append(Int(value))
                default: v[letter] = value
                }
            }
            for g in gs {
                switch g {
                case 20: units = .inch
                case 21: units = .mm
                case 90: absolute = true
                case 91: absolute = false
                case 93: inverse = true
                case 94: inverse = false
                case 28, 30, 53: machineMoves.insert(n)
                default: break
                }
            }
            for m in ms {
                switch m {
                case 3, 4: spindleOn = true
                case 5: spindleOn = false
                case 0, 1:
                    if spindleOn && reported.insert(.stopWithSpindleOn).inserted {
                        add(.stopWithSpindleOn, "line \(n): M\(m) with the spindle running")
                    }
                default: break
                }
            }
            if let f = v["F"], f <= 0, reported.insert(.feed).inserted { add(.feed, "line \(n): F\(f)") }
            func next(_ c: Character, _ cur: Double?) -> Double? {
                guard let w = v[c] else { return cur }
                return absolute ? w : (cur ?? 0) + w
            }
            let nx = next("X", x), ny = next("Y", y), nz = next("Z", z), na = next("A", a) ?? next("B", a)
            // G93: F is one over the move's time in minutes.
            if inverse, let f = v["F"], f > 0, !gs.contains(0) {
                var why: String?
                if f > RotaryWrap.maxInverseTime + 1e-9 { why = "F\(f) is above \(RotaryWrap.maxInverseTime)" }
                // Rounding: F to 4 places, the coordinates to the file's decimals.
                let slowest = max(f - 0.00005, 0)
                if why == nil, let a0 = a, let a1 = na, let turn = turnSpeed, turn > 0, abs(a1 - a0) * slowest > turn * 1.001 + 1e-6 {
                    why = String(format: "turns %.3f° at F%.4f, %.0f°/min, faster than the axis's %.0f°/min", abs(a1 - a0), f,
                                 abs(a1 - a0) * slowest, turn)
                }
                let along0 = frame.alignment == .x ? x : y, along1 = frame.alignment == .x ? nx : ny
                if why == nil, !tipWarned, let s0 = along0, let s1 = along1, let r0 = z, let r1 = nz, let a0 = a, let a1 = na {
                    let length = RotaryWrap.tipLength(x0: units.toMM(s0), r0: units.toMM(r0), degrees0: a0,
                                                      x1: units.toMM(s1), r1: units.toMM(r1), degrees1: a1)
                    let speed = max(0, length - 4 * q) * slowest
                    if speed > project.machine.maxFeedRate * 1.001 + 1e-6 {
                        why = String(format: "moves the tip %.3f mm at F%.4f, %.0f mm/min, faster than the machine's %.0f mm/min",
                                     length, f, speed, project.machine.maxFeedRate)
                    }
                }
                if let why, reported.insert(.inverseTimeFeed).inserted { add(.inverseTimeFeed, "line \(n): \(why)") }
            }
            if !gs.contains(4) { x = nx; y = ny; z = nz; a = na }
        }

        if dialect.readsBack, let program = try? GCodeParser.parse(gcode, dwellUnit: dialect.dwell.parserUnit, controller: dialect) {
            out += rapids(program, rows: rows, project: project, dialect: dialect, machineMoves: machineMoves, tools: tools,
                          cleared: &cleared)
            out += extents(program, rows: rows, project: project, dialect: dialect)
        }
        return out
    }

    /// OpenSBP: `C6` starts the spindle and `C7` stops it; a bare `PAUSE` is a stop (`PAUSE n` a dwell); `MS` and `JS`
    /// set the speeds.
    static func checkOpenSBP(_ rows: [String], dialect: Dialect) -> [Violation] {
        var out: [Violation] = []
        var spindleOn = false
        var reported = Set<Invariant>()
        for (i, raw) in rows.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("'") || line.isEmpty { continue }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            let command = fields[0].uppercased()
            switch command {
            case "C6": spindleOn = true
            case "C7": spindleOn = false
            case "PAUSE":
                if spindleOn && reported.insert(.stopWithSpindleOn).inserted {
                    out.append(Violation(invariant: .stopWithSpindleOn, post: dialect.id, detail: "line \(i + 1): PAUSE with the spindle running"))
                }
            case "MS", "JS":
                if fields.dropFirst().contains(where: { Double($0).map { $0 <= 0 } ?? false }), reported.insert(.feed).inserted {
                    out.append(Violation(invariant: .feed, post: dialect.id, detail: "line \(i + 1): \(line)"))
                }
            default: break
            }
        }
        return out
    }

    /// No G00 sideways below the stock top, nor down below it into material no feed move has cut yet (`Cleared`, with
    /// each bit's radius) unless the bit is clear of the stock's edge. Rotary jobs get only the sideways rule (a turn of A
    /// counts as sideways), as Z there is a radius.
    static func rapids(_ program: GCodeProgram, rows: [String], project: Project, dialect: Dialect, machineMoves: Set<Int>,
                       tools: [Int: Double], cleared: inout Cleared) -> [Violation] {
        let stock = project.stock
        let top = stock.toWork(Vec3(0, 0, 0)).z
        let corner0 = stock.toWork(Vec3(0, 0, 0)), corner1 = stock.toWork(Vec3(stock.width, stock.height, 0))
        let units = program.units
        // Half the file's last decimal, and a micron.
        let tol = max(1e-3, units.toMM(pow(10, -Double(dialect.coordinateDecimals(units)))) / 2 + 1e-6)
        let rotary = stock.rotary != nil
        // Whether a line sets Z, so the parser's Z (0 until then) is the real one.
        func setsZ(_ line: Int) -> Bool {
            guard line >= 1, line <= rows.count else { return false }
            let code = GCodeParser.stripComments(rows[line - 1]).uppercased()
            if dialect.language == .openSBP {
                let f = code.split(separator: ",", omittingEmptySubsequences: false)
                let c = f.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                switch c {
                case "J3", "M3": return f.count > 3 && !f[3].trimmingCharacters(in: .whitespaces).isEmpty
                case "JZ", "MZ": return true
                default: return false
                }
            }
            return (try? GCodeParser.tokenize(code, lineNo: line))?.contains { $0.0 == "Z" } ?? false
        }
        func clearOfStock(_ p: Vec3, _ r: Double) -> Bool {
            p.x <= min(corner0.x, corner1.x) - r || p.x >= max(corner0.x, corner1.x) + r
                || p.y <= min(corner0.y, corner1.y) - r || p.y >= max(corner0.y, corner1.y) + r
        }
        var out: [Violation] = []
        var zKnown = false
        var lastLine = 0
        let sortedMachineMoves = machineMoves.sorted()
        for seg in program.segments {
            var pos = seg.start
            var a: Double?
            let radius = tools[seg.toolNumber] ?? 3.175
            for (i, m) in seg.motions.enumerated() {
                let line = i < seg.lines.count ? seg.lines[i] : lastLine
                // A G53 (or G28/G30) since the last move took Z somewhere the parser didn't follow.
                if sortedMachineMoves.contains(where: { $0 > lastLine && $0 <= line }) { zKnown = false }
                lastLine = line
                defer {
                    if setsZ(line) { zKnown = true }
                    pos = m.end
                    if m.a != nil { a = m.a }
                }
                switch m.kind {
                case .dwell: continue
                case .feed, .arcCW, .arcCCW:
                    if !rotary { for p in Self.samples(m, from: pos, step: Cleared.cell / 2) { cleared.cut(p, radius: radius) } }
                case .rapid:
                    guard zKnown || setsZ(line) else { continue }
                    let sideways = pos.xy.distance(to: m.end.xy) > tol || (m.a != nil && a != nil && abs(m.a! - a!) > 1e-6)
                    let fromZ = zKnown ? pos.z : m.end.z
                    if sideways, min(fromZ, m.end.z) < top - tol {
                        out.append(Violation(invariant: .rapidBelowStock, post: dialect.id, detail: String(
                            format: "line %d: G00 sideways at Z%.4f mm, below the stock top at Z%.4f mm", line, min(fromZ, m.end.z), top)))
                        return out
                    }
                    if !sideways, !rotary, zKnown, m.end.z < pos.z - tol, m.end.z < top - tol,
                       !cleared.isCut(m.end, tolerance: tol), !clearOfStock(m.end, radius) {
                        out.append(Violation(invariant: .rapidBelowStock, post: dialect.id, detail: String(
                            format: "line %d: G00 down to Z%.4f mm at X%.3f Y%.3f, below the stock top (Z%.4f mm) where nothing is cut yet",
                            line, m.end.z, m.end.x, m.end.y, top)))
                        return out
                    }
                }
            }
        }
        return out
    }

    /// Points along a move, `step` apart or closer, both ends included (`Motion.samples` splits only arcs).
    static func samples(_ m: Motion, from start: Vec3, step: Double) -> [Vec3] {
        if m.kind.isArc { return [start] + m.samples(from: start, maxStep: step) }
        let n = max(1, Int((start.distance(to: m.end) / step).rounded(.up)))
        return (0...n).map { start.lerp(to: m.end, Double($0) / Double(n)) }
    }

    /// The Mach4 header's `Program extents: X… to X…  Y… to Y…  Z… to Z…` against the feed moves the file makes.
    static func extents(_ program: GCodeProgram, rows: [String], project: Project, dialect: Dialect) -> [Violation] {
        guard project.stock.rotary == nil,
              let row = rows.prefix(60).first(where: { $0.contains("Program extents:") }) else { return [] }
        let numbers = row.split(whereSeparator: { " ()".contains($0) }).compactMap { w -> Double? in
            guard let c = w.first, "XYZ".contains(c) else { return nil }
            return Double(w.dropFirst())
        }
        guard numbers.count == 6 else {
            return [Violation(invariant: .headerExtents, post: dialect.id, detail: "can't read “\(row)”")]
        }
        let u = program.units
        var lo = Vec3(.infinity, .infinity, .infinity), hi = Vec3(-.infinity, -.infinity, -.infinity)
        for seg in program.segments {
            var pos = seg.start
            for m in seg.motions {
                defer { pos = m.end }
                guard m.kind != .rapid, m.kind != .dwell else { continue }
                for p in [pos] + m.samples(from: pos, maxStep: 0.05) {
                    lo = Vec3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z))
                    hi = Vec3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
                }
            }
        }
        guard lo.x.isFinite else { return [] }
        let posted = [lo.x, hi.x, lo.y, hi.y, lo.z, hi.z]
        let header = numbers.map { u.toMM($0) }
        // The header takes each arc's box exactly (`Toolpath.cuttingExtents`, #408); the file's arcs are fitted to the
        // toolpath's lines, so they may bulge a little past them: 0.05 mm. Plus the last decimal on both sides.
        let tol = 0.05 + u.toMM(pow(10, -Double(dialect.coordinateDecimals(u))))
        let names = ["X min", "X max", "Y min", "Y max", "Z min", "Z max"]
        let off = zip(names, zip(header, posted)).filter { abs($0.1.0 - $0.1.1) > tol }
        guard !off.isEmpty else { return [] }
        return [Violation(invariant: .headerExtents, post: dialect.id, detail: off.map {
            String(format: "%@ header %.4f mm, moves %.4f mm", $0.0, $0.1.0, $0.1.1)
        }.joined(separator: "; "))]
    }

    // MARK: The setup sheet's X

    /// The setup sheet's X along a rotary blank against the posted file's (#296). The operator sets up from the sheet
    /// and the machine runs the file: where the sheet says the cut starts and ends along the blank, the file must cut
    /// there. Checked:
    /// - "Cutting extents X a to b along the blank" against the feed moves' range along the blank;
    /// - each turned part's "from X a to b along the blank" against that toolpath's feed moves, which must stay within
    ///   a tool diameter of a…b and reach within one of each end;
    /// - each turned part's stubs: chuck stub + part + tailstock stub is the blank's length, and the part starts at
    ///   the chuck stub showing out of the jaws (X zero at the jaw face) or at the whole stub (X zero at the blank's end);
    /// - each 3D rotary model's "X a to b" lies within the cutting extents, give or take the largest tool diameter.
    ///
    /// Tolerance: half the sheet's last digit (0.05 mm, or 0.0005 in), the file's last decimal, and 0.05 mm for the
    /// file's arcs fitted to the toolpath's lines, as for the header extents. Everything in mm.
    /// Every note of the job that says one toolpath relies on another is in the setup sheet's “Depends on other toolpaths” section, on whatever
    /// layout the job prints (one side, both sides, nested sheets), with what it depends on (#374).
    static func sheetDepends(_ html: String, job: JobResult) -> [Violation] {
        let section = html.components(separatedBy: "<h2>Depends on other toolpaths</h2>").dropFirst().first?.components(separatedBy: "</ul>").first ?? ""
        return job.issues.compactMap { i in
            guard let other = i.dependsOn else { return nil }
            let line = SetupSheet.esc(i.message) + " <b>Depends on " + SetupSheet.esc(other) + "</b>"
            return section.contains(line) ? nil
                : Violation(invariant: .sheetDepends, post: "sheet", detail: "\(i.operation ?? "job"): \(i.message) (depends on \(other))")
        }
    }

    static func sheetX(_ html: String, gcode: [String], project: Project, job: JobResult, dialect: Dialect) -> [Violation] {
        guard let blank = project.stock.rotary else { return [] }
        var out: [Violation] = []
        func add(_ detail: String) { out.append(Violation(invariant: .sheetX, post: dialect.id, detail: detail)) }
        // Tags become spaces ("<dt>Cutting extents</dt><dd>X …" reads "Cutting extents X …"), runs of spaces one.
        let text = html.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
        let sheetUnits = project.displayUnits
        let alongY = RotaryFrame(project).alignment == .y
        let axis = alongY ? "Y" : "X"
        let quantum = sheetUnits == .inch ? 0.0005 * 25.4 : 0.05
        let tol = quantum + 0.05 + project.machine.outputUnits.toMM(pow(10, -Double(dialect.coordinateDecimals(project.machine.outputUnits))))
        let num = #"(-?\d[\d,]*(?:\.\d+)?) (mm|in)"#
        func mm(_ m: [String], _ i: Int) -> Double? {
            guard let v = Double(m[i].replacingOccurrences(of: ",", with: "")) else { return nil }
            return m[i + 1] == "in" ? v * 25.4 : v
        }
        func matches(_ pattern: String, in s: String) -> [[String]] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = s as NSString
            return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { r in
                (0..<r.numberOfRanges).map { r.range(at: $0).location == NSNotFound ? "" : ns.substring(with: r.range(at: $0)) }
            }
        }

        // The feed moves along the blank, file by file, and by toolpath where the post marks each one.
        var all: ClosedRange<Double>?
        var byName: [String: ClosedRange<Double>] = [:]
        func widen(_ r: inout ClosedRange<Double>?, _ v: Double) { r = r.map { min($0.lowerBound, v)...max($0.upperBound, v) } ?? v...v }
        for g in gcode {
            let rows = g.components(separatedBy: "\n")
            guard let program = parsed(g, project: project, dialect: dialect) else { continue }
            let starts = toolpathStarts(rows, toolpaths: job.toolpaths)
            for seg in program.segments {
                var pos = seg.start
                for (i, m) in seg.motions.enumerated() {
                    defer { pos = m.end }
                    guard m.kind != .rapid, m.kind != .dwell else { continue }
                    let line = i < seg.lines.count ? seg.lines[i] : 0
                    let name = starts.last(where: { $0.line <= line })?.name
                    for p in [pos] + m.samples(from: pos, maxStep: 0.05) {
                        let v = alongY ? p.y : p.x
                        widen(&all, v)
                        if let name { var r = byName[name]; widen(&r, v); byName[name] = r }
                    }
                }
            }
        }
        guard let all else { return [] }
        let tools = job.toolpaths.map { 2 * $0.tool.radius }.max() ?? 0

        // Cutting extents. A sheet that has them along the blank but in words this can't read is reported, so the
        // check can't go quiet when the sheet's wording changes.
        let extents = matches("Cutting extents \(axis) \(num) to \(num) along the blank", in: text)
        if extents.isEmpty, let row = text.components(separatedBy: "\n").first(where: { $0.contains("Cutting extents") && $0.contains("along the blank") }) {
            add("can't read the sheet's “\(row.trimmingCharacters(in: .whitespaces))”")
        }
        for m in extents {
            guard let a = mm(m, 1), let b = mm(m, 3) else { continue }
            if abs(a - all.lowerBound) > tol || abs(b - all.upperBound) > tol {
                add(String(format: "the sheet's cutting extents are %@ %.3f to %.3f mm along the blank; the file cuts %.3f to %.3f mm",
                           axis, a, b, all.lowerBound, all.upperBound))
            }
        }
        // The blank's length, and where X zero is.
        let length = matches("rotary blank: [^)]*?\(num) long", in: text).first.flatMap { mm($0, 1) } ?? blank.length
        let jawZero = text.contains("zero \(axis) at the jaw face")
        // Turned parts.
        let turned = matches(#"(?m)^\s*(.+?) turns a part .*? from "# + axis + " \(num) to \(num) along the blank: .*? stub of \(num) at the chuck end "
                         + "\\(\(num) of it in the jaws, \(num) showing\\) and \(num) at the tailstock end", in: text)
        if turned.count < text.components(separatedBy: " turns a part ").count - 1 {
            add("can't read every turned part on the sheet: \(turned.count) of \(text.components(separatedBy: " turns a part ").count - 1)")
        }
        for m in turned {
            // The toolpath's name, the longest the text before "turns a part" ends with.
            let before = m[1].trimmingCharacters(in: .whitespaces)
            let name = job.toolpaths.map(\.name).filter { before.hasSuffix($0) }.max { $0.count < $1.count } ?? before
            guard let a = mm(m, 2), let b = mm(m, 4), let stub = mm(m, 6), let grip = mm(m, 8), let showing = mm(m, 10),
                  let tail = mm(m, 12) else { continue }
            let q = 3 * quantum
            if abs(stub - grip - showing) > q { add("\(name): the chuck stub \(m[6]) \(m[7]) less \(m[8]) \(m[9]) in the jaws isn't \(m[10]) \(m[11])") }
            if abs(stub + (b - a) + tail - length) > q {
                add(String(format: "%@: stubs %.3f + %.3f mm and the part %.3f mm make %.3f mm, not the blank's %.3f mm",
                           name, stub, tail, b - a, stub + (b - a) + tail, length))
            }
            let start = jawZero ? showing : stub
            if project.stock.xyOrigin == .lowerLeft || project.stock.xyOrigin == .upperLeft, abs(a - start) > q {
                add(String(format: "%@: the part starts at %@ %.3f mm, but its chuck stub puts it at %.3f mm", name, axis, a, start))
            }
            guard let posted = byName[name] else { continue }
            let d = job.toolpaths.first(where: { $0.name == name }).map { 2 * $0.tool.radius } ?? tools
            if posted.lowerBound < a - d - tol || posted.upperBound > b + d + tol || posted.lowerBound > a + d + tol || posted.upperBound < b - d - tol {
                add(String(format: "%@: the sheet turns %@ %.3f to %.3f mm; the file cuts %.3f to %.3f mm with a %.3f mm bit",
                           name, axis, a, b, posted.lowerBound, posted.upperBound, d))
            }
        }
        // 3D rotary models.
        let models = matches("“([^”]*)” \\(its [XYZ] axis along the blank, \(axis) \(num) to \(num)", in: text)
        let modelLines = text.components(separatedBy: " axis along the blank, ").count - 1
        if models.count < modelLines { add("can't read every 3D rotary model on the sheet: \(models.count) of \(modelLines)") }
        for m in models {
            guard let a = mm(m, 2), let b = mm(m, 4) else { continue }
            // A finish or roughing limited along the blank (its start and end X) cuts only part of the model: then
            // the model need only overlap the cut.
            let limited = project.operations.contains { op in
                guard project.shapes(for: op).contains(where: { $0.name == m[1] }) else { return false }
                switch op.kind {
                case let .rotaryFinish(p): return p.startX != nil || p.endX != nil
                case let .rotaryRough(p): return p.startX != nil || p.endX != nil
                default: return false
                }
            }
            if limited ? (b < all.lowerBound - tol || a > all.upperBound + tol)
                       : (a < all.lowerBound - tools - tol || b > all.upperBound + tools + tol) {
                add(String(format: "“%@” sits at %@ %.3f to %.3f mm on the sheet; the file cuts %.3f to %.3f mm",
                           m[1], axis, a, b, all.lowerBound, all.upperBound))
            }
        }
        return out
    }

    /// The line (1-based) each toolpath starts on in a posted file: its marker comment, "Toolpath: NAME  Tool: T1 …"
    /// (Mach4) or "NAME T1" (the other G-code posts). Where names overlap ("Finish" and "Finish 2"), the longest wins.
    /// Names are matched as the posts write them (`PostComment.cleaned`: a 1/8" bit's name reads "1/8in", #373), and
    /// the tool number as a whole word right after the name (T1 isn't T10).
    static func toolpathStarts(_ rows: [String], toolpaths: [Toolpath]) -> [(line: Int, name: String)] {
        var starts: [(line: Int, name: String)] = []
        for (n, row) in rows.enumerated() {
            guard let text = GCodeParser.commentText(row) else { continue }
            let c = PostComment.cleaned(text).lowercased()
            let hits = toolpaths.filter { names(c, toolpath: $0) }
            if let tp = hits.max(by: { $0.name.count < $1.name.count }) { starts.append((n + 1, tp.name)) }
        }
        return starts
    }

    /// Whether the cleaned, lowercased comment `c` marks the start of `tp`: its name as the post writes it, then its
    /// tool number ("  Tool: T7 …" on Mach4, " T7" on the other posts).
    static func names(_ c: String, toolpath tp: Toolpath) -> Bool {
        let name = PostComment.cleaned(tp.name).lowercased()
        guard !name.isEmpty else { return false }
        var from = c.startIndex
        while let r = c.range(of: name, range: from..<c.endIndex) {
            let rest = c[r.upperBound...]
            if rest.range(of: "^\\s+(tool:\\s+)?t\(tp.tool.number)(\\s|$)", options: .regularExpression) != nil { return true }
            from = c.index(after: r.lowerBound)
        }
        return false
    }

    // MARK: Gouges

    /// How far a posted move may go into the model's surface, measured as near square to it as can be (`gougeDepth`),
    /// mm: 0.025 mm, a quarter of the deviation map's 0.1 mm gouge. What the output is allowed, added up:
    /// - 0.01 mm: `refineDrops` splits a dropped move whose middle is more than the finish's tolerance (0.01 mm at
    ///   most, `min(0.01, arcTolerance × 2)`) below the drop-cutter surface;
    /// - 0.01 mm: `simplify3D` then drops points within that tolerance of the line through their neighbours;
    /// - 0.0005 mm: what arc fitting may dip below the surface (`ArcFitter.surfaceEpsilon`; fitted arcs are checked
    ///   against it every 0.02 mm);
    /// - 0.00127 mm: rounding to the file's last decimal, half of 0.0001 in in an inch file (0.0005 mm in a metric
    ///   one).
    /// That's 0.0218 mm. Measured, every fixture's finish stays within 0.015 mm before and after posting, and posting
    /// adds less than 0.001 mm. Any looser and a real gouge of a few hundredths hides under it; any tighter and it fires
    /// on what the finish is allowed to do.
    static let gougeTolerance = 0.025
    /// Sampling along every feed move, mm. Four times finer than `ArcFitter.surfaceStep`'s check of its own arcs.
    static let gougeStep = 0.05

    /// The surface a toolpath's tip mustn't go below: the drop-cutter surface of the models it cuts, for its own tool
    /// and allowance, lowered by a flute's depth. nil for a toolpath that doesn't follow a model. A model standing
    /// above the material top has nothing there to cut into: `gouges` takes the surface no higher than the top (as the
    /// finish does, `Finishing.z`).
    static func gougeSurface(_ tp: Toolpath, project: Project) -> (cutter: TriangleDropCutter, lowered: Double)? {
        guard let op = project.operations.first(where: { $0.id == tp.sourceOperationID }) else { return nil }
        if let s = ArcFitter.surface(for: op, tool: tp.tool, project: project) { return (s.cutter, s.lowered) }
        let models = project.shapes(for: op).filter { !$0.isKeepOut && $0.modelSpec != nil }
        guard !models.isEmpty else { return nil }
        let allowance: Double
        switch op.kind {
        case let .rough3D(p): allowance = p.allowance
        // A profile round a model's outline (#183) cuts beside it, down past it: it mustn't touch it.
        case .profile: allowance = 0
        default: return nil
        }
        return TriangleDropCutter(tool: tp.tool, allowance: allowance, triangles: Model3DGenerator.triangles(of: models)).map { ($0, 0) }
    }

    /// How far the bit, its tip at `d` and `vertical` below the surface `z`, is into the model, as near square to the
    /// surface as can be measured: the least of the vertical depth times the cosine of the slope there, and the
    /// shortest sideways move (in 16 directions) that clears it. Straight down overstates it on a slope, and grossly at
    /// a wall, where a bit a hair into the wall is the wall's whole height below its top.
    static func gougeDepth(_ d: Vec3, vertical: Double, z: (Vec2) -> Double) -> Double {
        let h = 0.05
        let gx = (z(d.xy + Vec2(h, 0)) - z(d.xy - Vec2(h, 0))) / (2 * h)
        let gy = (z(d.xy + Vec2(0, h)) - z(d.xy - Vec2(0, h))) / (2 * h)
        var depth = gx.isFinite && gy.isFinite ? vertical / (1 + gx * gx + gy * gy).squareRoot() : vertical
        func clear(_ p: Vec2) -> Bool { let s = z(p); return !s.isFinite || s <= d.z }
        for k in 0..<16 {
            let dir = Vec2.fromAngle(Double(k) * .pi / 8, length: 1)
            guard clear(d.xy + dir * depth) else { continue }
            var lo = 0.0, hi = depth
            for _ in 0..<24 {
                let mid = (lo + hi) / 2
                if clear(d.xy + dir * mid) { hi = mid } else { lo = mid }
            }
            depth = hi
        }
        return depth
    }

    /// Where the part is, for a toolpath that follows a model: the model outside it is scrap the job cuts away. A
    /// toolpath bounded by selected vectors keeps to them (`ModelBoundary.vectors`), and an outside profile round a
    /// closed vector (a cut-out) cuts away all the model beyond it. nil when the whole model is the part.
    static func part(_ tp: Toolpath, project: Project) -> [Region]? {
        guard let op = project.operations.first(where: { $0.id == tp.sourceOperationID }) else { return nil }
        var loops: [[Polyline]] = []
        func closed(_ shapes: [DesignShape]) -> [Polyline] {
            shapes.filter { $0.modelSpec == nil }.flatMap { $0.polylines(tolerance: 0.05) }.filter(\.isClosed)
        }
        switch op.kind {
        case let .rough3D(p) where p.boundary == .vectors: loops.append(closed(project.shapes(for: op)))
        case let .finish3D(p) where p.boundary == .vectors: loops.append(closed(project.shapes(for: op)))
        default: break
        }
        for cut in project.operations where cut.enabled {
            guard case let .profile(p) = cut.kind, p.side == .outside else { continue }
            let l = closed(project.shapes(for: cut))
            if !l.isEmpty { loops.append(l) }
        }
        loops = loops.filter { !$0.isEmpty }
        guard !loops.isEmpty else { return nil }
        // Inside all of them.
        var area = Region.build(from: loops[0], fill: .evenOdd).flatMap(\.loops)
        for l in loops.dropFirst() {
            area = Clipper.intersection(area, Region.build(from: l, fill: .evenOdd).flatMap(\.loops), fill: .nonZero)
        }
        return Region.nest(area)
    }

    /// Every toolpath of a posted file that cuts into its model: the worst place, how deep square to the surface, and
    /// on which line. Flat jobs only: a rotary job's models wrap round the axis.
    static func gouges(_ gcode: String, toolpaths: [Toolpath], project: Project, dialect: Dialect,
                       tolerance: Double = gougeTolerance) -> [Violation] {
        guard project.stock.rotary == nil else { return [] }
        var surfaces: [String: (cutter: TriangleDropCutter, lowered: Double)] = [:]
        // Where the bit is wholly over the part (`part`), as a region its centre stays in; nil for anywhere. Near the
        // part's edge, the model the bit touches may be scrap, so it isn't checked there.
        var inside: [String: [Region]] = [:]
        for tp in toolpaths where surfaces[tp.name] == nil {
            guard let s = gougeSurface(tp, project: project) else { continue }
            surfaces[tp.name] = s
            if let part = part(tp, project: project) { inside[tp.name] = part.flatMap { $0.offset(by: -tp.tool.radius) } }
        }
        guard !surfaces.isEmpty, let program = parsed(gcode, project: project, dialect: dialect) else { return [] }
        let starts = toolpathStarts(gcode.components(separatedBy: "\n"), toolpaths: toolpaths)
        var worst: [String: (depth: Double, line: Int, at: Vec3)] = [:]
        // The material top: design Z counts from it (`Stock.toWork`).
        let top = 0.0
        var hint: Int32 = -1
        for seg in program.segments {
            var pos = seg.start
            for (i, m) in seg.motions.enumerated() {
                defer { pos = m.end }
                guard m.kind != .rapid, m.kind != .dwell else { continue }
                let line = i < seg.lines.count ? seg.lines[i] : 0
                guard let name = starts.last(where: { $0.line <= line })?.name, let s = surfaces[name] else { continue }
                for q in samples(m, from: pos, step: gougeStep) {
                    let d = project.stock.fromWork(q)
                    if let area = inside[name], !area.contains(where: { $0.contains(d.xy) }) { continue }
                    let z = min(top, s.cutter.z(at: d.xy, hint: &hint) - s.lowered)
                    guard z.isFinite, z - d.z > tolerance else { continue }
                    let depth = gougeDepth(d, vertical: z - d.z) { min(top, s.cutter.z(at: $0) - s.lowered) }
                    if depth > tolerance, depth > worst[name]?.depth ?? 0 { worst[name] = (depth, line, d) }
                }
            }
        }
        return worst.sorted { $0.key < $1.key }.map { name, w in
            Violation(invariant: .gouge, post: dialect.id, detail: String(format: "%@: line %d goes %.4f mm into the model at X%.3f Y%.3f (design)",
                                                                           name, w.line, w.depth, w.at.x, w.at.y))
        }
    }

    /// A posted file read back, G-code or OpenSBP; nil when its dialect can't be read.
    static func parsed(_ text: String, project: Project, dialect: Dialect) -> GCodeProgram? {
        if dialect.language == .openSBP { return OpenSBPParser.parse(text, units: project.machine.outputUnits) }
        guard dialect.readsBack else { return nil }
        return try? GCodeParser.parse(text, dwellUnit: dialect.dwell.parserUnit, controller: dialect)
    }

    // MARK: Units in messages

    /// A length written in the unit system that isn't `units`: "3.2 mm" in an inch project, "0.125 in" in a metric one.
    /// Names the project gives (tools, toolpaths, layers, the material) and anything quoted are left out first: "1/4 in
    /// End Mill" is a name, not a length.
    static func foreignUnit(in message: String, units: LengthUnit, names: [String]) -> String? {
        var text = message
        for name in names.sorted(by: { $0.count > $1.count }) where name.count >= 2 {
            text = text.replacingOccurrences(of: name, with: "‹›")
        }
        for (open, close) in [("“", "”"), ("‘", "’"), ("'", "'"), ("\"", "\"")] {
            while let a = text.range(of: open), let b = text.range(of: close, range: a.upperBound..<text.endIndex) {
                text.replaceSubrange(a.lowerBound..<b.upperBound, with: "‹›")
            }
        }
        // A length, or a range of lengths, given in both systems on purpose: "1.2000 in (30.480 mm)", "7.5–8.5 mm
        // (0.295–0.335 in)" (#309).
        let both = #"[0-9][0-9.,]*(–[0-9][0-9.,]*)?\s?(mm|in)\s?\([0-9][0-9.,]*(–[0-9][0-9.,]*)?\s?(mm|in)\)"#
        while let r = text.range(of: both, options: .regularExpression) { text.replaceSubrange(r, with: "‹›") }
        let pattern = units == .inch
            ? #"(?<![A-Za-z0-9.])[0-9]+(\.[0-9]+)?\s?(mm|cm³|cm3|cm)(?![A-Za-z])"#
            : #"(?<![A-Za-z0-9.])[0-9]+(\.[0-9]+)?\s?(in|inch|inches|in³|ipm)(?![A-Za-z])|[0-9]\s?″"#
        guard let r = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[r])
    }

    /// The names a project's messages may quote.
    static func names(_ project: Project) -> [String] {
        var out: [String] = [project.name, project.stock.materialName]
        for op in project.operations {
            out.append(op.name)
            out.append(op.tool.name)
        }
        out += project.shapes.map(\.layer)
        out += project.operations.compactMap { $0.detailTool?.name }
        return out.filter { !$0.isEmpty }
    }
}
