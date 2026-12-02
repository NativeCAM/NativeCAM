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
        /// speed, or moving the tip faster than the machine's maximum feed.
        case inverseTimeFeed = "g93-feed"
        /// A line longer than the controller reads.
        case lineLength = "line-length"
        /// A message with a length in the other unit system from the project's.
        case units = "units"
        /// The header's "Program extents" disagree with the feed moves the file makes.
        case headerExtents = "header-extents"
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
                if why == nil, let s0 = along0, let s1 = along1, let r0 = z, let r1 = nz, let a0 = a, let a1 = na {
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
        // The header samples arcs every millimetre (`Toolpath.cuttingExtents`), so it can fall short of an arc's bulge
        // by its sagitta; 0.05 mm covers a 2.5 mm radius. Plus the last decimal on both sides.
        let tol = 0.05 + u.toMM(pow(10, -Double(dialect.coordinateDecimals(u))))
        let names = ["X min", "X max", "Y min", "Y max", "Z min", "Z max"]
        let off = zip(names, zip(header, posted)).filter { abs($0.1.0 - $0.1.1) > tol }
        guard !off.isEmpty else { return [] }
        return [Violation(invariant: .headerExtents, post: dialect.id, detail: off.map {
            String(format: "%@ header %.4f mm, moves %.4f mm", $0.0, $0.1.0, $0.1.1)
        }.joined(separator: "; "))]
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
        // A length given in both systems on purpose: "1.2000 in (30.480 mm)".
        let both = #"[0-9][0-9.,]*\s?(mm|in)\s?\([0-9][0-9.,]*\s?(mm|in)\)"#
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
