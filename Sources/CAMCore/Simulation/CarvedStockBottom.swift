/// The bottom face of the carved stock as the 3D view draws it (display only; nothing here reaches the G-code).
///
/// The viewport draws the carved top surface as a grid of triangles through the cell centres, discarding the
/// fragments whose interpolated height is at the material bottom: that's where a cut went through. The bottom face
/// is the same grid laid flat at `floorZ`, facing down, and it's open exactly where the top surface is: a point is
/// covered when the top surface's interpolated height above it is more than `epsilon` above the floor. So the
/// bottom closes the solid everywhere the top does, and shows the through cuts and through holes as openings.
///
/// The renderer's Metal shaders (`heightfield_fragment`, `bottom_fragment`) apply this rule on the GPU; this is the
/// same rule on the CPU, for tests.
public enum CarvedStockBottom {
    /// How far above the floor a height must be to count as material, mm: the same slack the top surface uses.
    public static func epsilon(thickness: Float) -> Float {
        0.002 + 0.001 * thickness
    }

    /// Whether the bottom face covers the point at cell coordinates (`x`, `y`): column and row units from the centre
    /// of cell (0, 0), as the viewport's grid vertices are placed. Heights are row-major and clamped up to `floorZ`.
    ///
    /// Each square between four cell centres is split as the viewport's triangle strips split it: the triangles
    /// (c, r) (c, r+1) (c+1, r) and (c, r+1) (c+1, r) (c+1, r+1), along the diagonal from (c+1, r) to (c, r+1).
    public static func covers(x: Float, y: Float, heights: [Float], columns: Int, rows: Int,
                              floorZ: Float, epsilon: Float) -> Bool {
        guard columns >= 2, rows >= 2, heights.count >= columns * rows,
              x >= 0, y >= 0, x <= Float(columns - 1), y <= Float(rows - 1) else { return false }
        let c = min(Int(x), columns - 2)
        let r = min(Int(y), rows - 2)
        let u = x - Float(c)
        let v = y - Float(r)
        func h(_ col: Int, _ row: Int) -> Float { max(heights[row * columns + col], floorZ) }
        let z: Float
        if u + v <= 1 {
            // Lower-left triangle: (c, r), (c+1, r), (c, r+1).
            z = h(c, r) * (1 - u - v) + h(c + 1, r) * u + h(c, r + 1) * v
        } else {
            // Upper-right triangle: (c+1, r+1), (c, r+1), (c+1, r).
            z = h(c + 1, r + 1) * (u + v - 1) + h(c, r + 1) * (1 - u) + h(c + 1, r) * (1 - v)
        }
        return z > floorZ + epsilon
    }

    /// The fraction of the bottom face's area that's open (cut through), sampled `samples` × `samples` per square.
    public static func openFraction(heights: [Float], columns: Int, rows: Int, floorZ: Float, epsilon: Float,
                                    samples: Int = 4) -> Double {
        guard columns >= 2, rows >= 2, samples >= 1 else { return 0 }
        var open = 0
        var total = 0
        for r in 0..<(rows - 1) {
            for c in 0..<(columns - 1) {
                for j in 0..<samples {
                    for i in 0..<samples {
                        let x = Float(c) + (Float(i) + 0.5) / Float(samples)
                        let y = Float(r) + (Float(j) + 0.5) / Float(samples)
                        total += 1
                        if !covers(x: x, y: y, heights: heights, columns: columns, rows: rows,
                                   floorZ: floorZ, epsilon: epsilon) { open += 1 }
                    }
                }
            }
        }
        return total == 0 ? 0 : Double(open) / Double(total)
    }
}
