import Foundation

/// The G-code files a job is saved as, exactly as File ▸ Export G-code (and the command-line tool) saves them: one
/// file, or one per tool where the controller can't stop for a tool change, on a tiled job that for every tile, and on
/// a job nested onto several sheets that for every sheet.
public enum JobExport {
    public struct File: Sendable {
        /// Added to the file's name, e.g. " - tile 1 of 2" or " 2 of 3 - T5"; nil for a job saved as one file.
        public var suffix: String?
        public var gcode: String
        /// The toolpaths the file cuts, in the file's coordinates, for checking it.
        public var toolpaths: [Toolpath]
        /// The project to check the file against: the job's, or on a tiled job the tile's (`tileProject`).
        public var project: Project
        /// The tile the file is for, from 0; nil when the job isn't tiled.
        public var tile: Int?
        /// The sheet the file is for, from 0; nil on a job of one sheet.
        public var sheet: Int?
        /// The side the file is for, on a two-sided job (#175); nil otherwise.
        public var side: FlipSide?
    }

    /// The files for `job`, raised for an air cut when `airCut` (mm) is set; nil when the machine has no post.
    ///
    /// A job, side, sheet or tile with nothing to cut gets no file, so a job with nothing to cut anywhere returns no files
    /// (with the post): callers say so with `nothingToCut(_:)` rather than taking it for a missing post (#305, #335).
    public static func files(_ project: Project, job: JobResult, airCut: Double? = nil, date: Date = Date())
        -> (files: [File], post: any PostProcessor)? {
        if let sides = job.sides, let flip = project.flip {
            // Each side as a job of its own (`Project.sideProject`): its files, named for the side, each with lines at the
            // top saying which side it is and what comes before or after. A side with nothing to cut gets none.
            var out: [File] = []
            var anyPost: (any PostProcessor)?
            for s in sides where s.cutsAnything {
                guard let own = files(s.project, job: s.job, airCut: airCut, date: date) else { return nil }
                anyPost = anyPost ?? own.post
                let dialect = own.post.dialect
                let header = FlipRegistration.header(s.side, flip: flip, stock: project.stock)
                    .compactMap { Restart.comment($0, dialect: dialect) }.map { $0 + dialect.lineEnding }.joined()
                for f in own.files {
                    var rest = f.suffix ?? ""
                    if airCut != nil, rest.hasPrefix(" (air cut)") { rest = String(rest.dropFirst(" (air cut)".count)) }
                    if !rest.isEmpty && !rest.hasPrefix(" - ") { rest = " -" + rest }
                    var file = f
                    file.suffix = (airCut == nil ? "" : " (air cut)") + Project.sideSuffix(s.side) + rest
                    file.side = s.side
                    // An air cut keeps its "AIR CUT" line first (`AirCut.files`).
                    if airCut != nil, let end = file.gcode.range(of: dialect.lineEnding) {
                        file.gcode.insert(contentsOf: header, at: end.upperBound)
                    } else {
                        file.gcode = header + file.gcode
                    }
                    out.append(file)
                }
            }
            guard let post = anyPost ?? PostProcessors.post(for: project, date: date) else { return nil }
            return (out, post)
        }
        if let sheets = job.sheets {
            // Each sheet as a job of its own (`Project.sheetProject`): its files, named for the sheet. A sheet with nothing
            // to cut gets none (the others keep their numbers).
            var out: [File] = []
            var anyPost: (any PostProcessor)?
            for s in sheets where s.cutsAnything {
                guard let own = files(s.project, job: s.job, airCut: airCut, date: date) else { return nil }
                anyPost = anyPost ?? own.post
                for f in own.files {
                    var rest = f.suffix ?? ""
                    if airCut != nil, rest.hasPrefix(" (air cut)") { rest = String(rest.dropFirst(" (air cut)".count)) }
                    if !rest.isEmpty && !rest.hasPrefix(" - ") { rest = " -" + rest }
                    var file = f
                    file.suffix = (airCut == nil ? "" : " (air cut)") + Project.sheetSuffix(s.index, of: sheets.count) + rest
                    file.sheet = s.index
                    out.append(file)
                }
            }
            guard let post = anyPost ?? PostProcessors.post(for: project, date: date) else { return nil }
            return (out, post)
        }
        guard let tiled = job.tiling else {
            if !job.toolpaths.contains(where: { !$0.isEmpty }) {
                guard let post = PostProcessors.post(for: project, date: date) else { return nil }
                return ([], post)
            }
            if let height = airCut {
                guard let air = AirCut.files(project, toolpaths: job.toolpaths, height: height, date: date) else { return nil }
                return (air.files.map { File(suffix: $0.suffix, gcode: $0.gcode, toolpaths: $0.toolpaths, project: air.project, tile: nil) }, air.post)
            }
            guard let post = PostProcessors.post(for: project, date: date) else { return nil }
            return (post.files(job.toolpaths).map { File(suffix: $0.suffix, gcode: $0.gcode, toolpaths: $0.toolpaths, project: project, tile: nil) }, post)
        }
        let layout = tiled.layout
        var out: [File] = []
        var anyPost: (any PostProcessor)?
        for tile in layout.tiles {
            // A tile with nothing to cut gets no file (the others keep their numbers), not one of just a header and an end.
            let tp = tiled.toolpaths(inTile: tile.index)
            guard tp.contains(where: { !$0.isEmpty }) else { continue }
            let p = tileProject(project, layout: layout, tile: tile.index)
            let posted: (files: [PostedFile], project: Project, post: any PostProcessor)
            if let height = airCut {
                guard let air = AirCut.files(p, toolpaths: tp, height: height, date: date) else { return nil }
                posted = air
            } else {
                guard let post = PostProcessors.post(for: p, date: date) else { return nil }
                posted = (post.files(tp), p, post)
            }
            anyPost = anyPost ?? posted.post
            for (i, f) in posted.files.enumerated() {
                let part = posted.files.count > 1
                    ? " - \(i + 1) of \(posted.files.count)\(f.toolpaths.first.map { " - T\($0.tool.number)" } ?? "")" : ""
                let suffix = (airCut == nil ? "" : " (air cut)") + tileSuffix(tile.index, of: layout.count) + part
                out.append(File(suffix: suffix, gcode: f.gcode, toolpaths: f.toolpaths, project: posted.project, tile: tile.index))
            }
        }
        guard let post = anyPost ?? PostProcessors.post(for: project, date: date) else { return nil }
        return (out, post)
    }

    /// What to say when `files` returns no files: the job has nothing to cut on any side, sheet or tile.
    public static func nothingToCut(_ job: JobResult) -> String {
        let where_ = job.sides != nil ? " on either side" : job.sheets != nil ? " on any sheet" : job.tiling != nil ? " in any tile" : ""
        return "Nothing to cut\(where_), so there's no G-code to save."
    }

    /// The tiles of a tiled job with nothing to cut, which get no file, from 0.
    public static func emptyTiles(_ tiled: TiledJob) -> [Int] {
        tiled.layout.tiles.map(\.index).filter { i in !tiled.tiles[i].contains { !$0.isEmpty } }
    }

    /// " - tile 1 of 2", zero-padded so the files sort in order.
    public static func tileSuffix(_ index: Int, of count: Int) -> String {
        let width = String(count).count
        let n = String(index + 1)
        return " - tile \(String(repeating: "0", count: max(0, width - n.count)) + n) of \(count)"
    }

    /// A tile's project, which its file is posted for: the job with the stock sized to the tile's frame (so the XY zero
    /// is at the same place on every tile) and the tile in its name.
    public static func tileProject(_ project: Project, layout: TileLayout, tile: Int) -> Project {
        var p = project
        p.stock = layout.tileStock(project.stock)
        p.name = (project.name.isEmpty ? "Untitled" : project.name) + tileSuffix(tile, of: layout.count)
        p.tiling = nil
        return p
    }

    /// The name of each file `files` saves, from the name chosen for the job's file (`base`, e.g. "Sign.tap").
    public static func fileNames(_ files: [File], base: String, fileExtension: String) -> [String] {
        let stem = (base as NSString).deletingPathExtension
        guard files.count > 1 || files.first?.side != nil else { return [stem + "." + fileExtension] }
        return files.map { stem + ($0.suffix ?? "") + "." + fileExtension }
    }
}
