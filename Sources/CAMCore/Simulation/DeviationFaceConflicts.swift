import Foundation

/// Where a rotary job's passes round the blank meet its indexed faces (#378).
///
/// A pass round the blank (a Turned Profile, a Rounding, a 3D rotary toolpath) is judged round the blank against its own
/// design wherever it goes, over a face's cuts too: a pass that cuts below that design over a face reads as a gouge
/// there. A face's design can't add to that. Laid onto the cells round the blank, a face's cut floor either sits inside
/// what the round design keeps (so a pass cutting below it is already below its own design) or above the round design,
/// which has removed it already. Measured on #378: no cell of the first kind had a pass below it that the round
/// design's own comparison missed. And a face's keep band only says the face didn't cut there; a round pass takes it
/// away by design.
///
/// What the meeting does tell is a **design conflict**: a face's cut that the round design removes, entirely (holes
/// drilled into a turned neck, ending above it) or in part (a Rounding through a face's pocket). It isn't a gouge,
/// and isn't compared; the report names each face toolpath it happens to, with the share of its cut removed.
public struct FaceConflict: Sendable, Codable, Equatable {
    /// The face's normalized index angle, degrees.
    public var face: Double
    /// The face operation's name.
    public var toolpath: String
    /// The share of its cut (its floors laid onto the cells round the blank) the round design removes, 0…1, to 0.001.
    public var share: Double
    /// What's cut round the blank there: "the turning", "the rounding", "the 3D rotary toolpath" or "the passes round
    /// the blank" when there are several kinds.
    public var by: String

    /// The whole cut: the face toolpath cuts nothing.
    public var entire: Bool { share >= 0.999 }

    /// Below this share a conflict isn't reported: a cell or two where the face's raster meets the round design's.
    public static let threshold = 0.01
    /// Nor with fewer cells removed than this, whatever the share: a sliver where a small cut's raster meets the round
    /// design's.
    public static let minimumCells = 10

    /// Whether `by` names several kinds of pass, which take the plural verb.
    var byIsPlural: Bool { by.hasPrefix("the passes") }

    /// The line the report gives it.
    public var line: String {
        let what = "\"\(toolpath)\" on the face at \(RotaryIndex.label(face)) — \(by) remove\(byIsPlural ? "" : "s") "
        if entire { return what + "this cut entirely; it cuts nothing" }
        return what + "\(max(1, Int((share * 100).rounded())))% of this cut"
    }
}

extension DeviationTarget {
    /// Where the ray from the axis at angle `theta` (degrees), design X `x`, first meets face `alpha`'s (degrees) cut
    /// surface in `target` (the face's flat target), coming in from `outer`: the radius, and nil when the ray meets the
    /// face's material top (or a keep band, or a wall) first, or leaves the face's cells. `top` is the face's Z0 above
    /// the axis (the blank's radius) and `centreY` the face's design Y of the axis, as `RotaryBreakthrough` maps a face.
    static func faceCutRadius(_ target: DeviationTarget, x: Double, theta: Double, alpha: Double, outer: Double,
                              top: Double, centreY: Double) -> Double? {
        var d = (theta - alpha).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        // Past this, the face's frame meets the ray side-on: nothing of the face's cut is there to find.
        guard abs(d) < 80 else { return nil }
        let dr = d * .pi / 180
        let s = sin(dr), c = cos(dr)
        let step = target.cellSize / 4
        func cell(_ rho: Double) -> Int? {
            let tc = Int(((x - target.origin.x) / target.cellSize).rounded())
            let tr = Int(((centreY + rho * s - target.origin.y) / target.cellSize).rounded())
            guard tc >= 0, tr >= 0, tc < target.columns, tr < target.rows else { return nil }
            let k = target.index(tc, tr)
            return target.kind[k] == .part ? k : nil
        }
        var rho = outer
        while rho > 0 {
            guard let k = cell(rho) else { return nil }
            let zt = Double(target.z[k])
            if rho * c - top <= zt + 1e-6 {
                // The material top, a keep band, or a wall the ray reached from beside it: not a cut floor.
                guard zt < -0.05 else { return nil }
                // The cut's rim, the cells next to its wall margin or its edge: where the face's raster and the round
                // design's meet, so not counted either way (#396 tryout: a one-cell rim row read as a 3% conflict).
                let kc = k % target.columns, kr = k / target.columns
                for dc in -1...1 {
                    for dj in -1...1 where dc != 0 || dj != 0 {
                        let nc = kc + dc, nr = kr + dj
                        guard nc >= 0, nr >= 0, nc < target.columns, nr < target.rows else { return nil }
                        let n = target.index(nc, nr)
                        if target.kind[n] != .part || target.z[n] >= -0.05 { return nil }
                    }
                }
                // The floor itself, exactly, when it's in the same cell; else where the walk found it.
                let exact = (top + zt) / c
                return exact <= rho + step && cell(exact) == k ? exact : rho
            }
            rho -= step
        }
        return nil
    }
}

extension DeviationJob {
    /// The face cuts `round` (the target round the blank, on `grid`) removes: for each face operation on a compared
    /// face, the share of its cut floors, laid onto `grid`'s cells, that sit at or above the round design. The cut's rim
    /// isn't counted (`faceCutRadius`); shares under `FaceConflict.threshold`, or with fewer than
    /// `FaceConflict.minimumCells` cells removed, are left out.
    static func faceConflicts(project: Project, job: JobResult, grid: RadialGrid, round: DeviationTarget,
                              faces: [(angle: Double, grid: HeightGrid)], against: DeviationTarget.Against) -> [FaceConflict] {
        guard let blank = project.stock.rotary, !blank.isWrapped else { return [] }
        let ops = project.operations.filter(\.enabled)
        var kinds: [String] = []
        for op in ops {
            let name: String? = switch op.kind {
            case .turning: "the turning"
            case .rounding: "the rounding"
            case .rotaryFinish, .rotaryRough: "the 3D rotary toolpath"
            default: nil
            }
            if let name, !kinds.contains(name) { kinds.append(name) }
        }
        let by = kinds.count == 1 ? kinds[0] : "the passes round the blank"
        let top = blank.radius
        let centreY = project.stock.bounds.min.y + project.stock.height / 2
        let cols = grid.columns
        var out: [FaceConflict] = []
        for (angle, faceGrid) in faces where DeviationTarget.faceComparable(project, angle: angle) {
            let own = DeviationTarget.faceToolpaths(job.toolpaths, angle: angle).filter { !$0.isEmpty }
            var seen = Set<UUID>()
            for tp in own where seen.insert(tp.sourceOperationID).inserted {
                guard let op = ops.first(where: { $0.id == tp.sourceOperationID }),
                      let t = try? DeviationTarget.buildFace(project: project, job: job, angle: angle, grid: faceGrid,
                                                             against: against, operation: op.id) else { continue }
                // Only the columns along the blank this operation's cut reaches.
                var lo = Int.max, hi = Int.min
                for r in 0..<t.rows {
                    for c in 0..<t.columns where t.kind[t.index(c, r)] == .part && t.z[t.index(c, r)] < -0.05 {
                        let gc = Int(((t.origin.x + Double(c) * t.cellSize - grid.originX) / grid.cellSize).rounded())
                        lo = min(lo, gc)
                        hi = max(hi, gc)
                    }
                }
                lo = max(0, lo)
                hi = min(cols - 1, hi)
                guard lo <= hi else { continue }
                var cut = 0, removed = 0
                for j in 0..<grid.rows {
                    let theta = grid.angle(row: j) * 180 / .pi
                    let outer = blank.surfaceRadius(atDegrees: theta)
                    for c in lo...hi {
                        let i = j * cols + c
                        guard round.kind[i] != .none else { continue }
                        let x = grid.originX + Double(c) * grid.cellSize
                        guard let rho = DeviationTarget.faceCutRadius(t, x: x, theta: theta, alpha: angle, outer: outer,
                                                                      top: top, centreY: centreY) else { continue }
                        cut += 1
                        if rho >= Double(round.z[i]) + grid.radius - 0.05 { removed += 1 }
                    }
                }
                guard cut > 0 else { continue }
                let share = Double(removed) / Double(cut)
                guard share >= FaceConflict.threshold, removed >= FaceConflict.minimumCells else { continue }
                out.append(FaceConflict(face: angle, toolpath: op.name, share: (share * 1000).rounded() / 1000, by: by))
            }
        }
        return out
    }
}
