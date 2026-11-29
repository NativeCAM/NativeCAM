import Foundation
import Testing
@testable import CAMCore

/// The 3D view closes the carved stock with a bottom face, open where a cut goes through (#218). The Metal shader
/// applies `CarvedStockBottom`'s rule; these check the rule itself, on small grids and on the simulated demo sign.
struct CarvedStockBottomTests {
    static let floorZ: Float = -19.05
    static let eps = CarvedStockBottom.epsilon(thickness: 19.05)

    static func covers(_ x: Float, _ y: Float, _ heights: [Float], _ columns: Int, _ rows: Int) -> Bool {
        CarvedStockBottom.covers(x: x, y: y, heights: heights, columns: columns, rows: rows, floorZ: floorZ, epsilon: eps)
    }

    @Test func uncutStockIsClosedUnderneath() {
        let h = [Float](repeating: 0, count: 16)
        for (x, y) in [(0, 0), (1.5, 1.5), (3, 3), (0.2, 2.9)] as [(Float, Float)] {
            #expect(Self.covers(x, y, h, 4, 4))
        }
        #expect(CarvedStockBottom.openFraction(heights: h, columns: 4, rows: 4, floorZ: Self.floorZ, epsilon: Self.eps) == 0)
    }

    @Test func aPocketThatStopsShortOfTheBottomIsClosedUnderneath() {
        // 1 mm of material left under the pocket.
        var h = [Float](repeating: 0, count: 25)
        for r in 1...3 { for c in 1...3 { h[r * 5 + c] = Self.floorZ + 1 } }
        #expect(Self.covers(2, 2, h, 5, 5))
        #expect(CarvedStockBottom.openFraction(heights: h, columns: 5, rows: 5, floorZ: Self.floorZ, epsilon: Self.eps) == 0)
    }

    @Test func aThroughHoleIsOpenUnderneath() {
        // A 3 × 3 block of cells cut through in a 7 × 7 grid; heights below the floor count as the floor.
        var h = [Float](repeating: 0, count: 49)
        for r in 2...4 { for c in 2...4 { h[r * 7 + c] = r == 3 && c == 3 ? Self.floorZ - 0.5 : Self.floorZ } }
        #expect(!Self.covers(3, 3, h, 7, 7))
        #expect(!Self.covers(2.5, 3.5, h, 7, 7))
        #expect(Self.covers(0.5, 0.5, h, 7, 7))
        #expect(Self.covers(6, 6, h, 7, 7))
        // Between a cut cell and an uncut one the top surface slopes down to the floor; the bottom stays closed
        // under the slope and opens only where it reaches the floor, so the two meet with no gap.
        #expect(Self.covers(1.5, 3, h, 7, 7))
        #expect(!Self.covers(2, 3, h, 7, 7))
        let open = CarvedStockBottom.openFraction(heights: h, columns: 7, rows: 7, floorZ: Self.floorZ, epsilon: Self.eps)
        #expect(open > 0 && open < 4.0 / 36.0 + 1e-9)
    }

    @Test func theSplitFollowsTheViewportsTriangleStrips() {
        // One cut corner, (1, 0), on the strips' diagonal from (1, 0) to (0, 1): both triangles touch it, so the
        // bottom is open at that corner and closed elsewhere, the diagonal's midpoint included.
        let h: [Float] = [0, Self.floorZ, 0, 0]  // row 0: (0,0) uncut, (1,0) cut; row 1: uncut
        #expect(!Self.covers(1, 0, h, 2, 2))
        #expect(Self.covers(0, 1, h, 2, 2))
        #expect(Self.covers(0.5, 0.5, h, 2, 2))
        // Mirror case: cut (0, 0), which only the lower-left triangle touches, so the upper-right one is fully closed.
        let g: [Float] = [Self.floorZ, 0, 0, 0]
        #expect(!Self.covers(0, 0, g, 2, 2))
        #expect(Self.covers(0.9, 0.9, g, 2, 2))
    }

    @Test func pointsOffTheGridAreNotCovered() {
        let h = [Float](repeating: 0, count: 9)
        #expect(!Self.covers(-0.1, 1, h, 3, 3))
        #expect(!Self.covers(1, 2.1, h, 3, 3))
        #expect(!CarvedStockBottom.covers(x: 0, y: 0, heights: [0], columns: 1, rows: 1, floorZ: Self.floorZ, epsilon: Self.eps))
    }

    /// The demo sign cuts through round its outline and its two mounting holes; its pocket and V-carve stop short.
    /// The bottom is open under those cuts only: a small part of the sheet, and none of the corners outside the sign.
    @Test func theDemoSignsBottomIsOpenOnlyUnderItsThroughCuts() throws {
        let project = Project.demoSign()
        let job = CAMEngine.generate(project)
        var sim = MaterialSimulator(stock: project.stock, cellSize: 1)
        for tp in job.toolpaths { tp.forEachMotion { s, m in sim.apply(m, from: s, tool: tp.tool) } }
        let g = sim.grid
        let eps = CarvedStockBottom.epsilon(thickness: -g.floorZ)
        let open = CarvedStockBottom.openFraction(heights: g.heights, columns: g.columns, rows: g.rows,
                                                  floorZ: g.floorZ, epsilon: eps)
        #expect(open > 0.005)
        #expect(open < 0.2)
        var throughCells = 0
        for v in g.heights where v <= g.floorZ + eps { throughCells += 1 }
        #expect(throughCells > 0)
        for (x, y) in [(0, 0), (g.columns - 1, 0), (0, g.rows - 1), (g.columns - 1, g.rows - 1)] {
            #expect(CarvedStockBottom.covers(x: Float(x), y: Float(y), heights: g.heights, columns: g.columns,
                                             rows: g.rows, floorZ: g.floorZ, epsilon: eps))
        }
    }
}
