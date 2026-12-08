import Foundation
import simd

/// What the simulated stock should be, cell by cell, for the deviation map (issue #172): the design surface a job's 3D
/// toolpaths cut to, sampled on the simulation's own cells so cell (c, r) of the target is cell (c, r) of the
/// `HeightGrid`.
///
/// - **Model** cells: where a 3D model covers the cell centre, its top surface there (grown by the roughing allowance
///   all round when comparing against it, `GrownModel`). Every toolpath's cuts count against it.
/// - **Base** cells: with Boundary: Selected vectors or Whole material, inside the boundary and off the model, the
///   model's base, which the 3D toolpaths cut down to.
/// - **Surround** cells: with Boundary: Model outline, the material round the model, within the bit's radius and the
///   boundary margin of the model's exact outline. It must stay at the material top, so only gouges count. A cell a
///   2.5D toolpath of the job cuts by design (a cut-out round the relief, a pocket) isn't compared.
/// - **Derived** cells: where a 3D model that no 3D toolpath uses covers the cell centre, but a profile, pocket or drill
///   cuts vectors derived from it (#180): its top surface, gouges only.
/// - **Part** cells: the 2.5D design (`DeviationTarget2D.swift`), wherever no 3D toolpath reaches: a profile's part and
///   the material beside a pocket, a hole or a groove stay at the material top, and nothing goes deeper than the cut
///   depth it's designed to; a V-carve's, prism's, chamfer's or edge profile's sloped surface is followed cell by cell.
///   Only gouges count.
///
/// The target only reads the project and its toolpaths: it never changes what's cut.
public struct DeviationTarget: Sendable {
    public enum Kind: UInt8, Sendable {
        case none = 0, model, base, surround, part
        /// A 3D model that only 2.5D toolpaths on vectors derived from it cut (#180): its surface, gouges only (the
        /// material over it is theirs to leave).
        case derived

        /// Only gouges count here: material left standing is the design's own (round a model, beside a 2.5D cut, over a
        /// model only derived toolpaths cut).
        public var gougeOnly: Bool { self == .surround || self == .part || self == .derived }
    }

    /// What the stock is compared with.
    public enum Against: Sendable, Equatable {
        /// The model itself.
        case model
        /// The model plus this allowance, mm: what 3D roughing leaves.
        case allowance(Double)

        public var allowance: Double {
            if case let .allowance(a) = self { return a }
            return 0
        }
    }

    public let columns: Int
    public let rows: Int
    public let cellSize: Double
    /// Design XY of the centre of cell (0, 0), the `HeightGrid`'s.
    public let origin: Vec2
    /// Target Z per cell, mm; +infinity where nothing is compared.
    public var z: [Float]
    /// Cosine of the model surface's slope per cell (the up-normal's Z, from the triangle that's highest there); 1 off the model.
    public var cosine: [Float]
    public var kind: [Kind]
    public let against: Against
    /// Cells off the model (base or surround) left out because a 2.5D toolpath cuts them below the target by design.
    public let excludedCut: Int
    /// Cells compared with the 2.5D design (`Kind.part`).
    public let designCells: Int
    /// Whether the job has a 3D model to compare with; false when only its 2.5D design is compared.
    public let hasModel: Bool
    /// The 3D toolpaths' tools, for the grid's sampling error (`DeviationMap.toleranceFloor`).
    public let tools: [Tool]
    /// The 2.5D design's sloped surfaces' share of the tolerance floor (`DeviationTarget.slopeError`), mm.
    public let slopeFloor: Double
    /// On a rotary job (#250), how the unrolled cells map back onto the blank; nil on a flat job.
    public var radial: Radial? = nil
    /// The project whose 2.5D design this is, for telling a design conflict from a gouge (#404, `DesignConflicts`); nil
    /// on an indexed face.
    public var designProject: Project? = nil

    @inlinable public func index(_ c: Int, _ r: Int) -> Int { r * columns + c }
    public func center(_ c: Int, _ r: Int) -> Vec2 { Vec2(origin.x + Double(c) * cellSize, origin.y + Double(r) * cellSize) }

    /// Why a job can't be compared.
    public enum Refusal: Error, Equatable, CustomStringConvertible {
        case rotary
        case sheets
        case nothing

        public var description: String {
            switch self {
            case .rotary: "nothing to compare: on a rotary job the deviation map compares 3D rotary toolpaths, Turned Profiles, Rounding, and wrapped profiles, pockets, drilled holes, flutes, chamfers and edge profiles round the blank, and the 2.5D toolpaths on each indexed face, so far; not wrapped V-carves or prisms, or a 3D toolpath on a face yet"
            case .sheets: "nothing to compare: the deviation map isn't available on jobs nested onto several sheets yet"
            case .nothing: "nothing to compare: the job has no 3D toolpath with a model, and no 2.5D toolpath it can judge (rounding and mouldings aren't)"
            }
        }
    }

    /// Why `build` would refuse `project`, without simulating: what the app's Compare toggle says when it's disabled.
    /// Nil when there's something to compare (a model the boundary rules can't place still makes `build` refuse).
    public static func refusal(for project: Project) -> Refusal? {
        if project.stock.rotary != nil { return rotaryComparable(project) ? nil : .rotary }
        if project.sheetCount > 1 { return .sheets }
        let comparable = project.operations.contains { op in
            guard op.enabled else { return false }
            switch op.kind {
            case .rough3D, .finish3D: return project.shapes(for: op).contains { $0.modelSpec != nil }
            case .profile, .pocket, .drill: return project.shapes(for: op).contains { !$0.isKeepOut }
            case .vcarve, .prism: return op.tool.shape.isTapered && project.shapes(for: op).contains { !$0.isKeepOut }
            case let .fluting(p): return FlutingParams.suits(op.tool.shape) && p.depth > 1e-6
                && project.shapes(for: op).contains { !$0.isKeepOut && $0.modelSpec == nil }
            case .chamfer: return (op.tool.shape.isTapered || op.tool.shape == .form) && project.shapes(for: op).contains { !$0.isKeepOut }
            case .edgeProfile: return !op.tool.cuttingEdge.isEmpty && project.shapes(for: op).contains { !$0.isKeepOut }
            default: return false
            }
        }
        return comparable ? nil : .nothing
    }

    /// The target packed for the GPU, a pair per cell: the target Z and the slope's cosine, with the cosine negated on
    /// surround cells (gouges only) and the Z +infinity where nothing is compared. `DeviationMap`'s value for a cell is
    /// (height − Z) × |cosine|, kept at or below 0 when the cosine is negative.
    public func packed() -> [SIMD2<Float>] {
        var out = [SIMD2<Float>](repeating: SIMD2(.infinity, 1), count: z.count)
        for i in out.indices where kind[i] != .none {
            out[i] = SIMD2(z[i], kind[i].gougeOnly ? -cosine[i] : cosine[i])
        }
        return out
    }

    /// One cell of the comparison, as the app's probe reads it under the pointer.
    public struct Reading: Sendable, Equatable {
        public var column: Int
        public var row: Int
        public var kind: Kind
        /// The simulated stock's height there, mm.
        public var height: Float
        /// What it should be, mm.
        public var target: Float
        /// Height − target, mm: the vertical difference.
        public var vertical: Float
        /// The vertical difference times the slope's cosine (kept at or below 0 where only gouges count): `DeviationMap`'s
        /// value for the cell, mm. + left, − gouge.
        public var value: Float
        /// Steeper than `DeviationMap.steepAngle`, so `value` is an estimate.
        public var steep: Bool
    }

    /// The comparison at the cell whose centre is nearest `p` on `grid` (the simulation at any moment, on the cells this
    /// target was built on); nil off the grid or where nothing is compared.
    public func reading(at p: Vec2, grid: HeightGrid) -> Reading? {
        guard grid.columns == columns, grid.rows == rows else { return nil }
        let c = Int(((p.x - origin.x) / cellSize).rounded()), r = Int(((p.y - origin.y) / cellSize).rounded())
        guard c >= 0, r >= 0, c < columns, r < rows else { return nil }
        let i = index(c, r)
        guard kind[i] != .none else { return nil }
        let h = max(grid.heights[i], grid.floorZ)
        let vertical = h - z[i]
        var value = vertical * cosine[i]
        if kind[i].gougeOnly { value = min(value, 0) }
        let steep = cosine[i] < Float(cos(DeviationMap.steepAngle * .pi / 180))
        return Reading(column: c, row: r, kind: kind[i], height: h, target: z[i], vertical: vertical, value: value, steep: steep)
    }

    /// The largest allowance among the job's enabled 3D roughing toolpaths; nil when there are none.
    /// On a rotary job (#250), 3D rotary roughing's counts too, a negative one as 0, as it cuts it (#350): a target inside
    /// the part would read a gouge as material left. A Turned Profile's roughing doesn't (#355): its finish always runs
    /// with it, in one toolpath, so the stock the map sees is already finished and its allowance would read as a gouge.
    public static func roughingAllowance(_ project: Project) -> Double? {
        project.operations.compactMap { op -> Double? in
            guard op.enabled else { return nil }
            switch op.kind {
            case let .rough3D(p): return p.allowance
            case let .rotaryRough(p) where project.stock.rotary != nil: return max(0, p.allowance)
            default: return nil
            }
        }.max()
    }

    /// Why `--against allowance` has nothing to compare with on `project`, or nil when it has (`roughingAllowance`).
    public static func allowanceRefusal(_ project: Project) -> String? {
        guard roughingAllowance(project) == nil else { return nil }
        let turned = project.stock.rotary != nil && project.operations.contains { op in
            guard op.enabled, case let .turning(t) = op.kind else { return false }
            return t.roughing != nil
        }
        if turned {
            return "against the roughing allowance: the job's only roughing is a Turned Profile's, whose finish always runs with "
                + "it, so the simulated stock is already finished. Compare against the turned profile (the default) instead"
        }
        return "against the roughing allowance: the job has no 3D roughing toolpath, so there's no roughing allowance to add"
    }

    /// Builds the target for `project` on `grid`'s cells. `job` is the project's generated job: its 2.5D toolpaths
    /// mark the surround cells cut by design. Where no 3D toolpath reaches, the 2.5D design fills in (`design2D`). The simulated toolpaths themselves (the job's, or a G-code file's) play
    /// no part, so a posted file is compared with the design, not with itself.
    public static func build(project: Project, job: JobResult, grid: HeightGrid, against: Against = .model) throws -> DeviationTarget {
        if project.stock.rotary != nil { throw Refusal.rotary }
        if project.sheetCount > 1 { throw Refusal.sheets }
        let stock = project.stock

        struct Op { var models: [DesignShape]; var regions: [Region]; var mode: ModelBoundary; var band: Double; var tool: Tool }
        var ops: [Op] = []
        var ids = Set<UUID>()
        for op in project.operations where op.enabled {
            let boundary: ModelBoundary, margin: Double
            switch op.kind {
            case let .rough3D(p): boundary = p.boundary; margin = p.boundaryMargin ?? Rough3DParams.autoMargin(tool: op.tool)
            case let .finish3D(p): boundary = p.boundary; margin = p.boundaryMargin ?? Finish3DParams.autoMargin(tool: op.tool)
            default: continue
            }
            let shapes = project.shapes(for: op).filter { !$0.isKeepOut }
            var warnings: [String] = []
            guard let (models, regions, mode) = Model3DGenerator.boundaryRegions(shapes: shapes, boundary: boundary, margin: margin,
                                                                                stock: stock, warnings: &warnings) else { continue }
            ops.append(Op(models: models, regions: regions, mode: mode, band: op.tool.radius + margin, tool: op.tool))
            ids.insert(op.id)
        }
        let design = design2D(project)
        guard !ops.isEmpty || !design.isEmpty else { throw Refusal.nothing }
        // The models only derived 2.5D toolpaths cut (#180): without them those toolpaths would be judged against their
        // own vectors alone.
        var derivedModels: [DesignShape] = []
        do {
            var used = Set(ops.flatMap { $0.models.map(\.id) })
            for op in project.operations where op.enabled && !op.kind.is3D {
                for m in project.derivedSources(for: op).models where used.insert(m.id).inserted { derivedModels.append(m) }
            }
        }

        let cols = grid.columns, rws = grid.rows, cell = grid.cellSize
        var surface = SurfaceGrid(origin: grid.origin, cellSize: cell, columns: cols, rows: rws)
        var cosine = [Float](repeating: 1, count: cols * rws)
        var seen = Set<UUID>()
        var models: [DesignShape] = []
        for op in ops {
            for m in op.models where seen.insert(m.id).inserted {
                models.append(m)
                m.forEachModelTriangle { a, b, c in rasterize(&surface, &cosine, a, b, c) }
            }
        }

        var derivedSurface = SurfaceGrid(origin: grid.origin, cellSize: cell, columns: cols, rows: rws)
        var derivedCosine = [Float](repeating: 1, count: cols * rws)
        for m in derivedModels { m.forEachModelTriangle { a, b, c in rasterize(&derivedSurface, &derivedCosine, a, b, c) } }

        let a = Float(against.allowance)
        let floor = grid.floorZ
        var z = [Float](repeating: .infinity, count: cols * rws)
        var kind = [Kind](repeating: .none, count: cols * rws)
        let stockRect = stock.bounds
        // The model itself, where it covers the cell centre. Against the allowance, the model grown by it all round, as 3D
        // roughing leaves it (`GrownModel`, #357): raised only upward, a steep wall's correct allowance read as left (#362).
        let grown = GrownModel(triangles: a > 0 ? Model3DGenerator.triangles(of: models) : [], allowance: Double(a))
        var hint: Int32 = -1
        for i in z.indices where surface.covered[i] {
            var t = surface.heights[i] + a
            if let grown {
                let g = grown.z(at: surface.center(i % cols, i / cols), hint: &hint)
                if g.isFinite { t = max(t, Float(g)) }
            }
            z[i] = max(floor, min(0, t))
            kind[i] = .model
        }
        // A model only derived toolpaths cut: its surface, gouges only, where no 3D toolpath's model is.
        for i in z.indices where derivedSurface.covered[i] && kind[i] == .none {
            z[i] = max(floor, min(0, derivedSurface.heights[i]))
            cosine[i] = derivedCosine[i]
            kind[i] = .derived
        }
        // Selected vectors / Whole material: inside the boundary, off the model, down to the model's base. The tool's centre
        // stays inside the boundary, so only cells a radius in from its edge are surely reached.
        var offModel = [Bool](repeating: false, count: cols * rws)
        for op in ops where op.mode != .model {
            let base = max(floor, Float(op.models.compactMap { $0.modelSpec?.bottomZ }.min() ?? 0) + a)
            let mask = Model3DGenerator.regionMask(op.regions.flatMap { $0.offset(by: -op.tool.radius) }, surface)
            for i in mask.indices where mask[i] && kind[i] != .model && kind[i] != .derived {
                // Two boundaries over one cell: the deeper base is what's cut there.
                if kind[i] == .none || base < z[i] { z[i] = min(0, base); kind[i] = .base; offModel[i] = true }
            }
        }
        // Model outline: the uncut material round the model, gouges only.
        for op in ops where op.mode == .model {
            let band = Model3DGenerator.regionMask(op.regions.flatMap { $0.offset(by: op.band) }, surface)
            let inside = Model3DGenerator.regionMask(op.regions, surface)
            for r in 0..<rws {
                for c in 0..<cols {
                    let i = r * cols + c
                    guard band[i], !inside[i], kind[i] == .none, stockRect.contains(surface.center(c, r)) else { continue }
                    z[i] = 0
                    kind[i] = .surround
                    offModel[i] = true
                }
            }
        }
        // Off the model, a cell a 2.5D toolpath of the job cuts below the target by design (the cut-out round the relief, a
        // pocket beside it) isn't the 3D toolpaths' to keep: it isn't compared. On the model every cut counts.
        var excluded = 0
        let others = job.toolpaths.filter { !ids.contains($0.id) && !$0.isEmpty }
        if !others.isEmpty && offModel.contains(true) {
            var sim = MaterialSimulator(stock: stock, cellSize: cell)
            for tp in others { tp.forEachMotion { s, m in sim.apply(m, from: s, tool: tp.tool) } }
            let cut = sim.grid.heights
            // And a cell either side of such a cut: a posted file's arcs, stepped as chords, put the kerf's edge a hair
            // from where the job's own toolpath puts it, which would read as a one-cell gouge along every cut-out.
            var byDesign = [Bool](repeating: false, count: cols * rws)
            for r in 0..<rws {
                for c in 0..<cols where cut[r * cols + c] < -1e-4 {
                    for rr in max(0, r - 1)...min(rws - 1, r + 1) {
                        for cc in max(0, c - 1)...min(cols - 1, c + 1) {
                            let k = rr * cols + cc
                            if offModel[k] && cut[r * cols + c] < z[k] - 1e-4 { byDesign[k] = true }
                        }
                    }
                }
            }
            for i in byDesign.indices where byDesign[i] {
                z[i] = .infinity
                kind[i] = .none
                excluded += 1
            }
        }
        // The 2.5D design, wherever no 3D toolpath reaches: on the model, inside a boundary and a bit's radius round it, or
        // in the band round a model outline.
        var reach = surface.covered
        for i in reach.indices where derivedSurface.covered[i] { reach[i] = true }
        for op in ops {
            let m = Model3DGenerator.regionMask(op.regions.flatMap { $0.offset(by: op.mode == .model ? op.band : op.tool.radius) }, surface)
            for i in m.indices where m[i] { reach[i] = true }
        }
        let designCells = apply(design, surface: surface, reach: reach, stock: stockRect, floor: floor, z: &z, kind: &kind,
                                cosine: &cosine)
            + applyModelFlutes(design, surface: surface, stock: stockRect, floor: floor, z: &z, kind: &kind, cosine: &cosine)
        // Nothing compared at all is a refusal, never a clean result.
        guard kind.contains(where: { $0 != .none }) else { throw Refusal.nothing }
        var target = DeviationTarget(columns: cols, rows: rws, cellSize: cell, origin: grid.origin, z: z, cosine: cosine, kind: kind,
                                     against: against, excludedCut: excluded, designCells: designCells,
                                     hasModel: !ops.isEmpty || !derivedModels.isEmpty,
                                     tools: ops.map(\.tool), slopeFloor: designCells > 0 ? design.slopeFloor : 0)
        if designCells > 0 { target.designProject = project }
        return target
    }

    /// Z-buffers one triangle like `SurfaceGrid.rasterizeTriangle`, keeping the winning triangle's slope per cell.
    static func rasterize(_ g: inout SurfaceGrid, _ cosine: inout [Float], _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) {
        let area2 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        guard abs(area2) > 1e-12 else { return }
        let n = simd_cross(b - a, c - a)
        let len = simd_length(n)
        guard len > 0 else { return }
        let cz = Float(abs(n.z) / len)
        let inv = 1 / area2
        let cs = g.cellSize, ox = g.origin.x, oy = g.origin.y
        let c0 = max(0, Int(((min(a.x, b.x, c.x) - ox) / cs).rounded(.up)))
        let c1 = min(g.columns - 1, Int(((max(a.x, b.x, c.x) - ox) / cs).rounded(.down)))
        let r0 = max(0, Int(((min(a.y, b.y, c.y) - oy) / cs).rounded(.up)))
        let r1 = min(g.rows - 1, Int(((max(a.y, b.y, c.y) - oy) / cs).rounded(.down)))
        guard c0 <= c1, r0 <= r1 else { return }
        let cols = g.columns
        for r in r0...r1 {
            let py = oy + Double(r) * cs
            for col in c0...c1 {
                let px = ox + Double(col) * cs
                let w0 = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) * inv
                let w1 = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) * inv
                let w2 = 1 - w0 - w1
                if w0 < -1e-9 || w1 < -1e-9 || w2 < -1e-9 { continue }
                let z = Float(w0 * a.z + w1 * b.z + w2 * c.z)
                let k = r * cols + col
                // On a shared edge the steeper face wins a tie: a wall's edge reads as the wall.
                if z > g.heights[k] || (z == g.heights[k] && cz < cosine[k]) {
                    g.heights[k] = z
                    cosine[k] = cz
                }
                g.covered[k] = true
            }
        }
    }
}
