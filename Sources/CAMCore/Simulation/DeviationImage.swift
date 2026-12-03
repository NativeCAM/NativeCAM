import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The deviation map as a PNG (issue #172): the simulated stock shaded as `HeightmapImage` draws it, each compared cell
/// tinted by its band, with a legend strip underneath giving the bands in the project's units, what's compared and the
/// cell size. Blue is material left and red a gouge, with neutral grey between: no red against green.
public enum DeviationImage {
    /// Band colours, −3…3 at index band + 3 (ColorBrewer RdBu, Apache-2.0, with a neutral grey in the middle).
    public static let colors: [(r: Double, g: Double, b: Double)] = [
        (178, 24, 43), (214, 96, 77), (244, 165, 130), (205, 205, 205), (146, 197, 222), (67, 147, 195), (33, 102, 172),
    ]

    static let legendHeight = 64

    public static func cgImage(grid: HeightGrid, map: DeviationMap, units: LengthUnit, legend: [String]) -> CGImage? {
        cgImage(strips: [(nil, grid, map)], units: units, legend: legend)
    }

    /// Height of the band over each labelled strip, pixels.
    static let stripLabelHeight = 16

    /// Several grids' maps stacked, top to bottom, one strip each (#250: round the blank, then each indexed face), each
    /// under its label, with one legend strip underneath for them all. Each strip is drawn a pixel per cell of its own
    /// grid, so strips with different cell sizes are at different scales; their labels say which they are. A strip
    /// with no label gets no band (a job on one grid looks as it always has).
    public static func cgImage(strips: [(label: String?, grid: HeightGrid, map: DeviationMap)], units: LengthUnit,
                               legend: [String]) -> CGImage? {
        guard let first = strips.first else { return nil }
        let w = max(strips.map(\.grid.columns).max() ?? 0, 480)
        let heights = strips.map { $0.grid.rows + ($0.label == nil ? 0 : stripLabelHeight) }
        let mapsHeight = heights.reduce(0, +)
        // Two legend lines fit the strip; each line past them (a rotary job's, #250) makes it taller, so none is lost.
        let extra = max(0, legend.count - 2) * 11
        let total = mapsHeight + legendHeight + extra
        var pixels = [UInt8](repeating: 255, count: w * total * 4)
        var top = 0
        for (k, strip) in strips.enumerated() {
            paint(&pixels, width: w, top: top + (strip.label == nil ? 0 : stripLabelHeight), grid: strip.grid, map: strip.map)
            top += heights[k]
        }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixels, width: w, height: total, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // The legend strip (CoreGraphics' origin is bottom-left, so the strip is at y 0…legendHeight).
        let t = first.map.tolerance
        let edges = [-4 * t, -2 * t, -t, t, 2 * t, 4 * t].map { units.format($0, decimals: units == .inch ? 3 : 2) }
        let labels = ["< \(edges[0])", "< \(edges[1])", "< \(edges[2])", "±\(units.format(t, decimals: units == .inch ? 3 : 2))",
                      "> \(edges[3])", "> \(edges[4])", "> \(edges[5])"]
        let swatch = Double(w - 16) / 7
        let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        func text(_ s: String, x: Double, y: Double) {
            let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                             NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attributes))
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
        }
        for (k, c) in colors.enumerated() {
            let x = 8 + Double(k) * swatch
            ctx.setFillColor(CGColor(red: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: 1))
            ctx.fill(CGRect(x: x, y: 40 + Double(extra), width: swatch - 4, height: 14))
            text(labels[k], x: x, y: 27 + Double(extra))
        }
        for (k, s) in legend.enumerated() { text(s, x: 8, y: 14 + Double(extra) - Double(k) * 11) }
        // Each strip's label, in the band over it.
        top = 0
        for (k, strip) in strips.enumerated() {
            if let label = strip.label { text(label, x: 8, y: Double(total - top - stripLabelHeight + 4)) }
            top += heights[k]
        }
        return ctx.makeImage()
    }

    /// Draws `grid`'s map into `pixels` (`width` wide, top row first) with its top row at pixel row `top`.
    static func paint(_ pixels: inout [UInt8], width w: Int, top: Int, grid: HeightGrid, map: DeviationMap) {
        let mapW = grid.columns, h = grid.rows
        let floor = grid.floorZ
        let light = (x: -0.4, y: 0.5, z: 0.77)
        let cs = Float(grid.cellSize)
        for r in 0..<h {
            for c in 0..<mapW {
                let i = grid.index(c, r)
                let z = grid.heights[i]
                let o = ((top + h - 1 - r) * w + c) * 4
                let zl = grid.heights[grid.index(max(0, c - 1), r)], zr = grid.heights[grid.index(min(mapW - 1, c + 1), r)]
                let zd = grid.heights[grid.index(c, max(0, r - 1))], zu = grid.heights[grid.index(c, min(h - 1, r + 1))]
                var nx = Double((zl - zr) / (2 * cs)), ny = Double((zd - zu) / (2 * cs)), nz = 1.0
                let len = (nx * nx + ny * ny + nz * nz).squareRoot()
                nx /= len; ny /= len; nz /= len
                let shade = 0.45 + 0.55 * max(0, nx * light.x + ny * light.y + nz * light.z)
                var base: (r: Double, g: Double, b: Double)
                if let band = DeviationMap.band(map.values[i], tolerance: map.tolerance) {
                    base = colors[band + 3]
                    // Steep cells, whose value is an estimate: a faint diagonal stripe.
                    if map.steep[i] && (c + r) % 4 == 0 { base = (base.r * 0.8, base.g * 0.8, base.b * 0.8) }
                } else if z <= floor + 1e-4 {
                    pixels[o] = 40; pixels[o + 1] = 44; pixels[o + 2] = 52; pixels[o + 3] = 255
                    continue
                } else {
                    let depthT = Double(min(1, max(0, -z / max(-floor, 1e-3))))
                    base = (222 - 70 * depthT, 184 - 70 * depthT, 135 - 60 * depthT)
                }
                pixels[o] = UInt8(max(0, min(255, base.r * shade)))
                pixels[o + 1] = UInt8(max(0, min(255, base.g * shade)))
                pixels[o + 2] = UInt8(max(0, min(255, base.b * shade)))
                pixels[o + 3] = 255
            }
        }
    }

    public static func writePNG(grid: HeightGrid, map: DeviationMap, units: LengthUnit, legend: [String], to url: URL) throws {
        try writePNG(strips: [(nil, grid, map)], units: units, legend: legend, to: url)
    }

    /// `cgImage(strips:…)` as a PNG.
    public static func writePNG(strips: [(label: String?, grid: HeightGrid, map: DeviationMap)], units: LengthUnit, legend: [String],
                                to url: URL) throws {
        guard let image = cgImage(strips: strips, units: units, legend: legend),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
