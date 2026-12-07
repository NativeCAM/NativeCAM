import Foundation

/// A rotary file read back round the blank (#342): the inverse of what the posts write for a rotary job, so a posted
/// file simulates the way the project does.
///
/// The parser gives each motion in machine work coordinates with the rotary axis's position. On a rotary blank that's
/// turned back into the blank's frame, toolpath by toolpath:
///
/// - **Wrapped** moves (`RotaryWrap`): the tool stays over the axis centreline and the blank turns as it cuts. Each
///   point's A goes back to the sheet's Y, y = y_c + A·R (A in radians, R the sheet's radius, y_c the sheet's line at
///   A0), its Z back to a height above that radius, and the toolpath is marked wrapped, so it carves the radial grid.
/// - **Indexed** moves (`RotaryIndex`): A turns only between cuts, and each cut is a flat cut into the face under the
///   spindle. They're read back as before, with the face's angle, so they carve that face's grid.
///
/// A file doesn't say which a toolpath is, and the parser splits it only at tool changes, so each tool's moves are cut
/// into runs at every rapid that turns the blank, and each run is classed by what it does:
///
/// - a feed that turns the blank: wrapped;
/// - a feed off the axis centreline: indexed;
/// - neither (rapids, plunges, a cut straight along the top): the class of the run before it with the same tool, else
///   the one after; with neither, indexed when the project cuts a face at that angle, else wrapped when it has a
///   toolpath that turns the whole blank, else indexed.
///
/// On a wrapped blank every toolpath is wrapped (`CAMEngine`), so every run is. A reversed axis flips A back. On a blank
/// turned by hand the file has no A words: each stop that asks for a turn ("Turn the blank to 90deg",
/// `RotaryOutput.turnMessage`) sets the angle for the moves after it, and every run is indexed.
extension GCodeProgram {
    /// Toolpaths read back from a program, with the source line (1-based) of each one's motions.
    public struct ReadBack: Sendable {
        public var toolpaths: [Toolpath]
        public var lines: [[Int]]
    }

    /// True when any motion moves the rotary axis.
    public var turnsRotary: Bool { segments.contains { $0.motions.contains { $0.a != nil } } }

    /// The program with each motion after a stop that asks for a turn by hand given that dial reading as its A
    /// (`RotaryOutput.manualTurn`); nil when no stop asks for one.
    func turnedByHand() -> GCodeProgram? {
        let turns = pauses.compactMap { p in p.message.flatMap(RotaryOutput.manualTurn(in:)).map { (line: p.line, reading: $0) } }
        guard !turns.isEmpty else { return nil }
        var program = self
        for s in program.segments.indices {
            for k in program.segments[s].motions.indices where program.segments[s].motions[k].a == nil {
                let line = k < program.segments[s].lines.count ? program.segments[s].lines[k] : 0
                program.segments[s].motions[k].a = turns.last { $0.line < line }?.reading ?? 0
            }
        }
        return program
    }

    /// The program as toolpaths in `project`'s frame, with `tools` (matched by number) for geometry: on a rotary blank,
    /// read back round it (wrapped toolpaths on the radial grid, indexed ones on their faces); otherwise as
    /// `toolpaths(tools:frame:fallback:)` reads it.
    public func readBack(tools: [Tool], project: Project, fallback: Tool) -> ReadBack {
        let frame = RotaryFrame(project)
        let byHand = project.machine.rotary?.turnsByHand == true
        if project.stock.rotary != nil, byHand, !turnsRotary, let turned = turnedByHand() {
            return turned.readBack(tools: tools, project: project, fallback: fallback)
        }
        guard let blank = project.stock.rotary, turnsRotary else {
            return ReadBack(toolpaths: toolpaths(tools: tools, frame: frame, fallback: fallback),
                            lines: segments.filter { !$0.motions.isEmpty }.map(\.lines))
        }
        let reversed = project.machine.rotary?.reversed ?? false
        /// The blank's angle (right-hand rule, degrees) of a value written for the rotary axis.
        func angle(_ written: Double) -> Double { reversed ? -written : written }
        let radius = blank.topRadius
        let centerY = project.stock.originPoint.y
        // The faces the project cuts, and whether it turns the whole blank anywhere: for runs nothing else classes.
        let enabled = project.operations.filter(\.enabled)
        let faceAngles = Set(enabled.filter { !$0.kind.turnsWholeBlank }.flatMap(\.rotaryAngles).map(RotaryIndex.normalized))
        let turnsWhole = enabled.contains { $0.kind.turnsWholeBlank }
        func across(_ w: Vec3) -> Double { frame.alignment == .x ? w.y : w.x }

        enum Kind { case wrapped, indexed, either }
        struct Run {
            var motions: [Int] = []
            var kind = Kind.either
            /// The rotary axis's written value while the run cuts (the end of the turn that starts it).
            var a: Double
            var start: Vec3
            var startA: Double
        }

        var out = ReadBack(toolpaths: [], lines: [])
        var lastA = 0.0
        var number = 0
        for seg in segments where !seg.motions.isEmpty {
            number += 1
            let known = tools.first { $0.number == seg.toolNumber }
            var tool = known ?? fallback
            if known == nil { tool.number = seg.toolNumber }

            var runs: [Run] = []
            var p = seg.start, pa = lastA
            // Before its first move a program's position is unknown, and the parser's zero is on the axis, inside the
            // blank: the tool starts at the height of the program's first rapid.
            if number == 1, let first = seg.motions.first, first.kind == .rapid, seg.start == .zero {
                p = Vec3(p.x, p.y, first.end.z)
            }
            for (k, m) in seg.motions.enumerated() {
                let ma = m.a ?? pa
                let turns = abs(ma - pa) > 1e-9
                if runs.isEmpty || (m.kind == .rapid && turns && !runs[runs.count - 1].motions.isEmpty) {
                    runs.append(Run(a: ma, start: p, startA: pa))
                }
                runs[runs.count - 1].motions.append(k)
                if m.kind == .feed || m.kind.isArc {
                    if turns {
                        runs[runs.count - 1].kind = .wrapped
                    } else if runs[runs.count - 1].kind == .either, abs(across(p)) > 1e-4 || abs(across(m.end)) > 1e-4 {
                        runs[runs.count - 1].kind = .indexed
                    }
                }
                if m.kind != .dwell { p = m.end }
                pa = ma
            }
            lastA = pa
            if blank.isWrapped {
                for i in runs.indices { runs[i].kind = .wrapped }
            } else if byHand {
                // Nothing turns the blank while the tool cuts.
                for i in runs.indices { runs[i].kind = .indexed }
            }
            // Runs nothing classed: their neighbours with the same tool, else what the project cuts at that angle.
            let classed = runs.map(\.kind)
            for i in runs.indices where classed[i] == .either {
                if let k = classed[..<i].last(where: { $0 != .either }) ?? classed[(i + 1)...].first(where: { $0 != .either }) {
                    runs[i].kind = k
                } else if faceAngles.contains(RotaryIndex.normalized(angle(runs[i].a))) {
                    runs[i].kind = .indexed
                } else {
                    runs[i].kind = turnsWhole ? .wrapped : .indexed
                }
            }
            // Next to each other, wrapped runs are one toolpath; indexed runs one per face.
            var groups: [Run] = []
            for run in runs {
                if let last = groups.last, last.kind == run.kind,
                   run.kind == .wrapped || abs(last.a - run.a) < 1e-9 {
                    groups[groups.count - 1].motions += run.motions
                } else {
                    groups.append(run)
                }
            }

            for (g, group) in groups.enumerated() {
                let name = groups.count == 1 ? "Segment \(number) (T\(seg.toolNumber))"
                    : "Segment \(number).\(g + 1) (T\(seg.toolNumber))"
                let lines = group.motions.map { $0 < seg.lines.count ? seg.lines[$0] : 0 }
                var tp: Toolpath
                if group.kind == .wrapped {
                    /// A point of the toolpath on the unrolled sheet: along the blank, A round it, Z from the sheet's radius.
                    func sheet(_ w: Vec3, _ a: Double) -> Vec3 {
                        let d = frame.fromWork(Vec3(frame.alignment == .x ? w.x : 0, frame.alignment == .x ? 0 : w.y, w.z))
                        return Vec3(d.x, centerY + angle(a) * .pi / 180 * radius, d.z)
                    }
                    var a = group.startA
                    var motions: [Motion] = []
                    for k in group.motions {
                        var m = seg.motions[k]
                        a = m.a ?? a
                        m.end = sheet(m.end, a)
                        // No controller arcs round a blank: an arc in a wrapped run is read as a line to its end.
                        if m.kind.isArc { m.kind = .feed }
                        motions.append(m)
                    }
                    tp = Toolpath(id: UUID(), name: name, tool: tool, spindleRPM: seg.spindleRPM,
                                  start: sheet(group.start, group.startA), motions: motions)
                    tp.wrapDiameter = 2 * radius
                } else {
                    let motions = group.motions.map { k -> Motion in
                        var d = seg.motions[k]
                        d.end = frame.fromWork(d.end)
                        if d.kind.isArc { d.center = frame.fromWork(Vec3(d.center, 0)).xy }
                        return d
                    }
                    tp = Toolpath(id: UUID(), name: name, tool: tool, spindleRPM: seg.spindleRPM,
                                  start: frame.fromWork(group.start), motions: motions)
                    tp.indexAngle = angle(group.a)
                }
                out.toolpaths.append(tp)
                out.lines.append(lines)
            }
        }
        return out
    }
}
