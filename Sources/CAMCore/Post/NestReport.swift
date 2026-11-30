import Foundation

/// The nest report (#179): each sheet's parts with their IDs, sizes and counts by name, how much of the sheet they use,
/// the strip left over, and the closed shapes that aren't parts, with why. Built only from the job as it's posted
/// (`PartIdentity`) and the files it's saved as (`JobExport`), so the report, the labels and the G-code agree.
public struct NestReport: Sendable {
    public struct Sheet: Sendable {
        /// From 0.
        public var index: Int
        public var size: Vec2
        /// The files that cut it, as they're saved; empty when it has nothing to cut.
        public var files: [String]
        public var parts: [IdentifiedPart]
        public var uncounted: [UncountedPart]
        public var seconds: Double
        /// The counted parts' area (less their through holes) over the sheet's, 0…1.
        public var yield: Double
        /// The strip past the farthest cut, along the sheet's longer side, when its narrow side is at least
        /// `leftoverThreshold`: width × height, mm.
        public var leftover: Vec2?
    }

    /// The narrowest leftover strip worth reporting as reusable: 6 in.
    public static let leftoverThreshold = 6.inch

    public var projectName: String
    public var units: LengthUnit
    public var thickness: Double
    public var sheets: [Sheet]
    public var identity: PartIdentity
    /// Rotary jobs get no report.
    public var isRotary: Bool
    /// Tiles on a tiled job, for each part's row.
    public var tileFiles: [Int: [String]] = [:]

    public init(project: Project, job: JobResult, gcodeFile: String? = nil, date: Date = Date()) {
        projectName = project.name.isEmpty ? "Untitled" : project.name
        units = project.displayUnits
        thickness = project.stock.thickness
        isRotary = project.stock.rotary != nil
        identity = PartIdentity.identify(project, job: job)
        sheets = []
        guard !isRotary else { return }
        let export = JobExport.files(project, job: job, date: date)
        let base = gcodeFile ?? (projectName + "." + (export?.post.fileExtension ?? "tap"))
        let names = export.map { JobExport.fileNames($0.files, base: base, fileExtension: $0.post.fileExtension) } ?? []
        let files = export.map { Array(zip($0.files, names)) } ?? []
        let jobs: [(index: Int, project: Project, job: JobResult)] = job.sheets?.map { ($0.index, $0.project, $0.job) } ?? [(0, project, job)]
        for (k, p, j) in jobs {
            let size = Vec2(p.stock.width, p.stock.height)
            let mine = identity.parts(onSheet: k)
            let cuts = j.toolpaths.contains { !$0.isEmpty }
            let own = files.filter { ($0.0.sheet ?? 0) == k }.map(\.1)
            let area = mine.reduce(0) { $0 + $1.area }
            sheets.append(Sheet(index: k, size: size, files: cuts ? own : [], parts: mine,
                                uncounted: identity.uncounted.filter { $0.sheet == k }, seconds: j.estimatedSeconds,
                                yield: size.x * size.y > 0 ? area / (size.x * size.y) : 0,
                                leftover: Self.leftover(size: size, toolpaths: j.toolpaths)))
        }
        if job.tiling != nil {
            for (f, name) in files { if let t = f.tile { tileFiles[t, default: []].append(name) } }
        }
    }

    /// The strip past the farthest cut along the sheet's longer side (the way Nest Parts packs), when its narrow side is
    /// at least `leftoverThreshold`.
    static func leftover(size: Vec2, toolpaths: [Toolpath]) -> Vec2? {
        let alongX = size.x >= size.y
        var farthest = 0.0
        let sheet = Rect2(x: 0, y: 0, width: size.x, height: size.y)
        for tp in toolpaths {
            let r = tp.tool.radius
            tp.forEachMotion { start, m in
                guard m.kind != .rapid, m.kind != .dwell else { return }
                for q in [start, m.end] where q.z < -0.01 && sheet.insetBy(-r).contains(q.xy) {
                    farthest = max(farthest, (alongX ? q.x : q.y) + r)
                }
            }
        }
        let strip = (alongX ? size.x : size.y) - min(farthest, alongX ? size.x : size.y)
        let across = alongX ? size.y : size.x
        guard min(strip, across) >= leftoverThreshold - 1e-6 else { return nil }
        return alongX ? Vec2(strip, across) : Vec2(across, strip)
    }

    public var parts: [IdentifiedPart] { identity.parts }
    public var totalYield: Double {
        let sheetArea = sheets.reduce(0) { $0 + $1.size.x * $1.size.y }
        return sheetArea > 0 ? parts.reduce(0) { $0 + $1.area } / sheetArea : 0
    }

    // MARK: Text

    func len(_ mm: Double) -> String { "\(units.format(mm, decimals: units == .inch ? 3 : 1)) \(units.symbol)" }
    func size(_ v: Vec2) -> String { "\(units.format(v.x, decimals: units == .inch ? 3 : 1)) × \(len(v.y))" }
    func area(_ mm2: Double) -> String {
        units == .inch ? String(format: "%.1f in²", mm2 / (25.4 * 25.4)) : String(format: "%.3f m²", mm2 / 1e6)
    }
    static func percent(_ f: Double) -> String { String(format: "%.1f %%", f * 100) }
    static func time(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    static func esc(_ s: String) -> String { SetupSheet.esc(s) }

    /// "Shelf × 4, Side × 2".
    public static func countsText(_ parts: [IdentifiedPart]) -> String {
        PartIdentity.counts(parts).map { "\($0.name) × \($0.count)" }.joined(separator: ", ")
    }

    /// Why a part isn't counted, in a word or three (the CSV's status).
    static func status(_ s: NestJob.CutOut) -> String {
        switch s {
        case .cutFree: "cut free"
        case .notCutOut: "not cut out"
        case .offSheet: "off the sheet"
        case .partlyFreed: "partly cut free"
        }
    }

    /// `post`'s line: "Parts: 14 on 2 sheets (yield 71.2 %); not cut out: 1; off the sheet: 1".
    public func summaryLine() -> String {
        guard !isRotary else { return "No parts on a rotary job" }
        var s = "Parts: \(parts.count) on \(sheets.count) sheet\(sheets.count == 1 ? "" : "s") (yield \(Self.percent(totalYield)))"
        let notCut = identity.uncounted.count { $0.status == .notCutOut }
        let off = identity.uncounted.count { $0.status == .offSheet }
        let partly = identity.uncounted.count { if case .partlyFreed = $0.status { true } else { false } }
        if notCut > 0 { s += "; not cut out: \(notCut)" }
        if off > 0 { s += "; off the sheet: \(off)" }
        if partly > 0 { s += "; partly cut free: \(partly)" }
        return s
    }

    /// The files a part is cut in: its sheet's, or on a tiled job those of the tiles it touches.
    func files(of part: IdentifiedPart) -> [String] {
        if !part.tiles.isEmpty { return part.tiles.flatMap { tileFiles[$0] ?? [] } }
        return sheets.first { $0.index == part.sheet }?.files ?? []
    }

    // MARK: HTML

    /// One sheet's parts: the table (ID, name, size, area, part in part), then the counts by name.
    public func sheetHTML(_ k: Int) -> String {
        guard let s = sheets.first(where: { $0.index == k }), !s.parts.isEmpty else { return "" }
        let tiled = s.parts.contains { !$0.tiles.isEmpty }
        var h = "<h2>Parts</h2>\n<table><tr><th>ID</th><th>Name</th><th class=\"num\">W × H</th><th class=\"num\">Area</th><th>Notes</th>"
            + (tiled ? "<th>Tiles</th>" : "") + "</tr>\n"
        for p in s.parts {
            let notes = p.insideOf.map { "In the hole of \(Self.esc($0))" } ?? ""
            let tiles = tiled ? "<td>\(p.tiles.map { String($0 + 1) }.joined(separator: ", "))</td>" : ""
            h += "<tr><td><b>\(Self.esc(p.id))</b></td><td>\(Self.esc(p.name))</td><td class=\"num\">\(size(p.bounds.size))</td>"
                + "<td class=\"num\">\(area(p.area))</td><td>\(notes)</td>\(tiles)</tr>\n"
        }
        h += "</table>\n<p><b>Counts:</b> \(Self.esc(Self.countsText(s.parts)))</p>\n"
        h += "<p>Yield \(Self.percent(s.yield)), waste \(Self.percent(1 - s.yield))"
            + (s.leftover.map { "; leftover strip \(size($0))" } ?? "") + ".</p>\n"
        return h
    }

    /// The job's totals and the closed shapes that aren't parts, with why.
    public func totalsHTML() -> String {
        guard !isRotary else { return "" }
        var h = "<h2>Parts in the job</h2>\n<dl>\n"
        h += "<dt>Parts</dt><dd>\(parts.count) on \(sheets.count) sheet\(sheets.count == 1 ? "" : "s")"
            + (parts.isEmpty ? "" : ": \(Self.esc(Self.countsText(parts)))") + "</dd>\n"
        h += "<dt>Yield</dt><dd>\(Self.percent(totalYield)) of the material, waste \(Self.percent(1 - totalYield))</dd>\n"
        h += "</dl>\n"
        if identity.hasDefaultNames { h += "<p class=\"sub\">Rename shapes to name the parts.</p>\n" }
        h += "<p class=\"sub\">IDs are for the job as it is now: export the G-code again if you nest again.</p>\n"
        if !identity.uncounted.isEmpty {
            h += "<h2>Not counted as parts</h2>\n<ul>\n"
            for n in identity.uncounted {
                let warn: Bool
                if case .partlyFreed = n.status { warn = true } else { warn = false }
                h += "<li\(warn ? " class=\"warning\"" : "")>Sheet \(n.sheet + 1): \(Self.esc(n.name)): \(Self.esc(n.status.reason ?? ""))</li>\n"
            }
            h += "</ul>\n"
        }
        return h
    }

    /// The whole report as a fragment: the totals, then each sheet's parts.
    public func html() -> String {
        guard !isRotary else { return "" }
        var h = totalsHTML()
        for s in sheets where !s.parts.isEmpty {
            h += "<h2>Sheet \(s.index + 1) of \(sheets.count): \(size(s.size))</h2>\n"
            h += "<p>\(s.files.isEmpty ? "Nothing to cut: no file" : s.files.map(Self.esc).joined(separator: ", ")) · about \(Self.time(s.seconds))</p>\n"
            h += sheetHTML(s.index)
        }
        return h
    }

    // MARK: CSV

    /// One row per counted part, then the closed shapes that aren't parts (with no ID), in display units.
    public func csv() -> String {
        let u = units.symbol
        let a = units == .inch ? "in2" : "m2"
        var rows = ["sheet,id,name,width_\(u),height_\(u),area_\(a),inside_of,file,status"]
        func num(_ mm: Double) -> String { units.format(mm, decimals: units == .inch ? 3 : 1) }
        func areaNum(_ mm2: Double) -> String { units == .inch ? String(format: "%.1f", mm2 / (25.4 * 25.4)) : String(format: "%.4f", mm2 / 1e6) }
        func field(_ s: String) -> String {
            s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        for p in parts {
            rows.append([String(p.sheet + 1), p.id, field(p.name), num(p.bounds.width), num(p.bounds.height), areaNum(p.area),
                         p.insideOf ?? "", field(files(of: p).joined(separator: "; ")), "cut free"].joined(separator: ","))
        }
        for n in identity.uncounted {
            rows.append([String(n.sheet + 1), "", field(n.name), "", "", "", "", "", Self.status(n.status)].joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    /// A page of its own (File ▸ Export Nest Report…): the report with the job's name and the date.
    public func page(date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return SetupSheet.head(projectName).replacingOccurrences(of: " setup sheet</title>", with: " nest report</title>")
            + "<h1>\(Self.esc(projectName))</h1>\n<div class=\"sub\">Nest report · \(Self.esc(df.string(from: date)))</div>\n"
            + (isRotary ? "<p>No parts on a rotary job.</p>\n" : html()) + "</body></html>\n"
    }
}
