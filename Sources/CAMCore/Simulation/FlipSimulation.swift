import Foundation

/// The material of a two-sided (flip) job (#175), side by side.
///
/// Each side is simulated in its own frame, as its file is cut. Side A starts from the full blank. Side B starts from
/// the board turned over: side A's partial cuts are underneath it now, so its top is whole, but side A's through-cuts
/// go right through and are already empty (`sideBStart`, mirrored with `FlipSetup.map`).
///
/// **Both Sides** is side A's final grid on top, and side B's final grid mapped back into side A's frame underneath
/// (`underside`): its heights are how far side B cut up from the bottom face, which the 3D view draws as the carved
/// bottom (`CarvedStockBottom`). `remaining` is how much board is left at each cell, the two together.
public struct FlipSimulation: Sendable {
    /// Side A's material after side A, in side A's frame.
    public var a: HeightGrid
    /// Side B's material before side B's first cut: the whole top, with side A's through-cuts empty. Side B's frame.
    public var bStart: HeightGrid
    /// Side B's material after side B, in side B's frame (started from `bStart`).
    public var b: HeightGrid
    /// Side B's own cuts in side B's frame, as if cut into a fresh board (what side B removes by itself, for the checks);
    /// nil when built from finished grids (`init(flip:stock:a:b:)`).
    public var bAlone: HeightGrid?
    public var flip: FlipSetup
    public var stock: Stock

    /// Simulates both sides' toolpaths: `toolpathsA` in side A's frame, `toolpathsB` in side B's. Both grids share one
    /// cell size, so a cell of one side maps onto a cell of the other.
    public init(flip: FlipSetup, stock: Stock, toolpathsA: [Toolpath], toolpathsB: [Toolpath], cellSize: Double? = nil,
                maxCells: Int = 2_500_000) {
        self.flip = flip
        self.stock = stock
        let blank = HeightGrid(stock: stock, cellSize: cellSize, maxCells: maxCells)
        a = Self.carve(blank, toolpathsA)
        bStart = Self.sideBStart(sideA: a, flip: flip, stock: stock)
        let alone = Self.carve(blank, toolpathsB)
        bAlone = alone
        // Motions only ever lower the grid, so side B from its start is side B alone with side A's through-cuts taken out.
        var b = alone
        for i in b.heights.indices { b.heights[i] = min(b.heights[i], bStart.heights[i]) }
        self.b = b
    }

    /// From grids already simulated: side A's final grid, and side B's simulated from `sideBStart(sideA: a, …)` in the
    /// same cells (as the CLI's `sim` does, with a `SimulationSession` per side).
    public init(flip: FlipSetup, stock: Stock, a: HeightGrid, b: HeightGrid) {
        self.flip = flip
        self.stock = stock
        self.a = a
        self.b = b
        bStart = Self.sideBStart(sideA: a, flip: flip, stock: stock)
        bAlone = nil
    }

    /// Carves `toolpaths` into `grid`.
    static func carve(_ grid: HeightGrid, _ toolpaths: [Toolpath]) -> HeightGrid {
        var sim = MaterialSimulator(start: grid)
        for tp in toolpaths {
            tp.forEachMotion { s, m in sim.apply(m, from: s, tool: tp.tool) }
        }
        return sim.grid
    }

    /// How close to the floor a height must be to count as cut through, mm.
    static let throughSlack: Float = 0.01

    /// Whether `h` is cut through to the bottom of a grid whose floor is `floorZ`.
    static func isThrough(_ h: Float, floorZ: Float) -> Bool { h <= floorZ + throughSlack }

    /// The cell of `grid` nearest `p`, clamped onto the grid (the last column or row can reach past the material).
    static func cell(_ grid: HeightGrid, at p: Vec2) -> Int {
        let c = Int(((p.x - grid.origin.x) / grid.cellSize).rounded())
        let r = Int(((p.y - grid.origin.y) / grid.cellSize).rounded())
        return grid.index(min(max(c, 0), grid.columns - 1), min(max(r, 0), grid.rows - 1))
    }

    /// The centre of cell (`c`, `r`).
    static func centre(_ grid: HeightGrid, _ c: Int, _ r: Int) -> Vec2 {
        Vec2(grid.origin.x + Double(c) * grid.cellSize, grid.origin.y + Double(r) * grid.cellSize)
    }

    /// `grid` seen from the other side: each cell takes the height at its point mapped through the board.
    public static func mapped(_ grid: HeightGrid, flip: FlipSetup, stock: Stock) -> HeightGrid {
        var out = grid
        for r in 0..<grid.rows {
            for c in 0..<grid.columns {
                out.heights[grid.index(c, r)] = grid.heights[cell(grid, at: flip.map(centre(grid, c, r), stock: stock))]
            }
        }
        return out
    }

    /// Side B's starting grid: the whole top (height 0), with each cell that side A cut through set empty (the floor).
    /// Side A's partial cuts are on the face that's now down, so they don't show.
    public static func sideBStart(sideA: HeightGrid, flip: FlipSetup, stock: Stock) -> HeightGrid {
        var out = sideA
        for r in 0..<sideA.rows {
            for c in 0..<sideA.columns {
                let h = sideA.heights[cell(sideA, at: flip.map(centre(sideA, c, r), stock: stock))]
                out.heights[sideA.index(c, r)] = isThrough(h, floorZ: sideA.floorZ) ? sideA.floorZ : 0
            }
        }
        return out
    }

    /// Side B's final material mapped into side A's frame: each cell's height is how far side B cut up into the board
    /// from the bottom face (0 = untouched, `floorZ` = through), for drawing under side A.
    public var underside: HeightGrid { Self.mapped(b, flip: flip, stock: stock) }

    /// The board left at each cell of side A's frame, mm: the thickness less what side A cut from the top and side B
    /// from the bottom, never below 0.
    public var remaining: [Float] {
        let t = Float(stock.thickness)
        let under = underside
        return a.heights.indices.map { i in
            let fromTop = min(-a.heights[i], t), fromBottom = min(-under.heights[i], t)
            return max(0, t - max(0, fromTop) - max(0, fromBottom))
        }
    }

    /// The volume both sides remove together, mm³.
    public var removedVolume: Double {
        let t = Double(stock.thickness), area = a.cellSize * a.cellSize
        return remaining.reduce(0.0) { $0 + (t - Double($1)) } * area
    }

    /// Both Sides as one picture, for the CLI's PNG: side A from above on top, a gap, and side B's cuts underneath, mapped
    /// into side A's frame so each lines up with side A above it (side B as if seen through the board from side A).
    /// Where the two sides' cuts meet through the board, both halves show the hole.
    public var bothSidesImageGrid: HeightGrid {
        var under = underside
        var top = a
        for (i, left) in remaining.enumerated() where left <= Self.throughSlack {
            under.heights[i] = min(under.heights[i], under.floorZ)
            top.heights[i] = min(top.heights[i], top.floorZ)
        }
        let gap = max(2, a.rows / 20)
        var heights = under.heights
        heights += [Float](repeating: a.floorZ, count: gap * a.columns)
        heights += top.heights
        return HeightGrid(columns: a.columns, rows: 2 * a.rows + gap, cellSize: a.cellSize, origin: a.origin,
                          floorZ: a.floorZ, heights: heights)
    }
}
