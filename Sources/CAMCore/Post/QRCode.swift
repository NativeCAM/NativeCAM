import Foundation

/// A QR code for a part label's plain text (#179): byte mode, error correction level M (about 15 % of the code can be
/// lost), versions 1 to 6 (up to 106 bytes), as ISO/IEC 18004 sets them out. Written here, from the standard, so labels
/// need nothing past Foundation.
public struct QRCode: Sendable, Equatable {
    /// 1…6.
    public let version: Int
    /// 0…7: the data mask chosen (the one the standard's penalty scores lowest).
    public let mask: Int
    /// Modules per side: 17 + 4 × version.
    public var size: Int { 17 + 4 * version }
    /// Row by row from the top left; true is dark.
    public let modules: [Bool]

    public func isDark(_ x: Int, _ y: Int) -> Bool { modules[y * size + x] }

    /// The most bytes a code of level M can hold in byte mode, versions 1…6.
    public static let capacity = [14, 26, 42, 62, 84, 106]

    /// Codewords at level M: (data codewords per block, blocks, error correction codewords per block), versions 1…6.
    static let blocks: [(data: Int, count: Int, ec: Int)] = [(16, 1, 10), (28, 1, 16), (44, 1, 26), (32, 2, 18), (43, 2, 24), (27, 4, 16)]

    /// Encodes `text` as UTF-8 in the smallest version that holds it; nil when it's over 106 bytes.
    public init?(_ text: String) {
        let bytes = Array(text.utf8)
        guard let v = Self.capacity.firstIndex(where: { bytes.count <= $0 }).map({ $0 + 1 }) else { return nil }
        let codewords = Self.interleaved(Self.dataCodewords(bytes, version: v), version: v)
        var best: (mask: Int, modules: [Bool], penalty: Int)?
        for mask in 0..<8 {
            let m = Self.matrix(codewords, version: v, mask: mask)
            let p = Self.penalty(m, size: 17 + 4 * v)
            if best == nil || p < best!.penalty { best = (mask, m, p) }
        }
        version = v
        mask = best!.mask
        modules = best!.modules
    }

    // MARK: Codewords

    /// Mode 0100 (bytes), an 8-bit count, the bytes, up to four 0s, padded to bytes then with 0xEC 0x11.
    static func dataCodewords(_ bytes: [UInt8], version v: Int) -> [UInt8] {
        let total = blocks[v - 1].data * blocks[v - 1].count
        var bits: [Bool] = []
        func put(_ value: Int, _ n: Int) { for i in stride(from: n - 1, through: 0, by: -1) { bits.append((value >> i) & 1 == 1) } }
        put(0b0100, 4)
        put(bytes.count, 8)
        for b in bytes { put(Int(b), 8) }
        put(0, min(4, total * 8 - bits.count))
        while bits.count % 8 != 0 { bits.append(false) }
        var out: [UInt8] = stride(from: 0, to: bits.count, by: 8).map { i in
            (0..<8).reduce(UInt8(0)) { $0 << 1 | (bits[i + $1] ? 1 : 0) }
        }
        var pad: UInt8 = 0xEC
        while out.count < total { out.append(pad); pad = pad == 0xEC ? 0x11 : 0xEC }
        return out
    }

    /// Splits the data into blocks, adds each block's error correction, and interleaves them: the data codewords
    /// column by column across the blocks, then the error correction codewords the same way.
    static func interleaved(_ data: [UInt8], version v: Int) -> [UInt8] {
        let spec = blocks[v - 1]
        let split = (0..<spec.count).map { Array(data[$0 * spec.data..<($0 + 1) * spec.data]) }
        let ec = split.map { errorCorrection($0, count: spec.ec) }
        var out: [UInt8] = []
        for i in 0..<spec.data { for b in split { out.append(b[i]) } }
        for i in 0..<spec.ec { for b in ec { out.append(b[i]) } }
        return out
    }

    // MARK: Reed–Solomon over GF(256), polynomial x⁸ + x⁴ + x³ + x² + 1

    static let exp: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 512)
        var x = 1
        for i in 0..<255 {
            t[i] = UInt8(x)
            x <<= 1
            if x & 0x100 != 0 { x ^= 0x11D }
        }
        for i in 255..<512 { t[i] = t[i - 255] }
        return t
    }()
    static let log: [Int] = {
        var t = [Int](repeating: 0, count: 256)
        for i in 0..<255 { t[Int(exp[i])] = i }
        return t
    }()
    static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 { a == 0 || b == 0 ? 0 : exp[log[Int(a)] + log[Int(b)]] }

    /// The `count` error correction codewords for `data`: the remainder of data·x^count divided by the generator
    /// (x − α⁰)(x − α¹)…(x − α^(count−1)).
    static func errorCorrection(_ data: [UInt8], count: Int) -> [UInt8] {
        // The generator's coefficients, highest power first (its leading 1 left out).
        var gen: [UInt8] = [1]
        for i in 0..<count {
            var next = [UInt8](repeating: 0, count: gen.count + 1)
            for (j, c) in gen.enumerated() {
                next[j] ^= c
                next[j + 1] ^= mul(c, exp[i])
            }
            gen = next
        }
        var rem = [UInt8](repeating: 0, count: count)
        for d in data {
            let factor = d ^ rem[0]
            rem.removeFirst()
            rem.append(0)
            for j in 0..<count { rem[j] ^= mul(gen[j + 1], factor) }
        }
        return rem
    }

    // MARK: The matrix

    /// The function patterns, the codewords in the zigzag, the mask and the format bits.
    static func matrix(_ codewords: [UInt8], version v: Int, mask: Int) -> [Bool] {
        let n = 17 + 4 * v
        var dark = [Bool](repeating: false, count: n * n)
        var reserved = [Bool](repeating: false, count: n * n)
        func set(_ x: Int, _ y: Int, _ d: Bool) {
            guard x >= 0, y >= 0, x < n, y < n else { return }
            dark[y * n + x] = d
            reserved[y * n + x] = true
        }
        // Finder patterns, each with its white separator.
        for (cx, cy) in [(3, 3), (n - 4, 3), (3, n - 4)] {
            for dy in -4...4 { for dx in -4...4 {
                let r = max(abs(dx), abs(dy))
                set(cx + dx, cy + dy, r != 2 && r != 4)
            } }
        }
        // Timing patterns.
        for i in 8..<(n - 8) {
            set(i, 6, i % 2 == 0)
            set(6, i, i % 2 == 0)
        }
        // The one alignment pattern of versions 2…6, at the far corner of the alignment grid.
        if v >= 2 {
            let c = 4 * v + 10
            for dy in -2...2 { for dx in -2...2 { set(c + dx, c + dy, max(abs(dx), abs(dy)) != 1) } }
        }
        // The format bits' places (written after masking) and the dark module.
        for i in 0..<9 where i != 6 { set(i, 8, false); set(8, i, false) }
        for i in 0..<8 { set(n - 1 - i, 8, false); set(8, n - 1 - i, false) }
        set(8, n - 8, true)
        // The codewords, two columns at a time from the right, up then down, skipping the vertical timing column.
        var bit = 0
        let total = codewords.count * 8
        var right = n - 1
        var upward = true
        while right > 0 {
            if right == 6 { right -= 1 }
            for k in 0..<n {
                let y = upward ? n - 1 - k : k
                for x in [right, right - 1] where !reserved[y * n + x] {
                    let d = bit < total ? (codewords[bit / 8] >> (7 - bit % 8)) & 1 == 1 : false
                    bit += 1
                    dark[y * n + x] = d != maskBit(mask, x, y)
                }
            }
            upward.toggle()
            right -= 2
        }
        // Format: level M (00) and the mask, BCH(15,5) with 0x537, masked with 0x5412.
        let data = (0b00 << 3) | mask
        var rem = data << 10
        for i in stride(from: 14, through: 10, by: -1) where (rem >> i) & 1 == 1 { rem ^= 0x537 << (i - 10) }
        let format = ((data << 10) | rem) ^ 0x5412
        func f(_ i: Int) -> Bool { (format >> i) & 1 == 1 }
        // Bits 14…0 round the top-left finder, then split between the other two.
        for i in 0..<6 { dark[i * n + 8] = f(i) }
        dark[7 * n + 8] = f(6)
        dark[8 * n + 8] = f(7)
        dark[8 * n + 7] = f(8)
        for i in 9..<15 { dark[8 * n + (14 - i)] = f(i) }
        for i in 0..<8 { dark[8 * n + (n - 1 - i)] = f(i) }
        for i in 8..<15 { dark[(n - 15 + i) * n + 8] = f(i) }
        return dark
    }

    static func maskBit(_ mask: Int, _ x: Int, _ y: Int) -> Bool {
        switch mask {
        case 0: (x + y) % 2 == 0
        case 1: y % 2 == 0
        case 2: x % 3 == 0
        case 3: (x + y) % 3 == 0
        case 4: (y / 2 + x / 3) % 2 == 0
        case 5: (x * y) % 2 + (x * y) % 3 == 0
        case 6: ((x * y) % 2 + (x * y) % 3) % 2 == 0
        default: ((x + y) % 2 + (x * y) % 3) % 2 == 0
        }
    }

    /// The standard's four penalty rules: runs of 5 or more, 2 × 2 blocks, finder-like 1:1:3:1:1 runs with 4 light
    /// modules beside, and how far the dark share is from half.
    static func penalty(_ m: [Bool], size n: Int) -> Int {
        var score = 0
        func at(_ x: Int, _ y: Int, _ rows: Bool) -> Bool { rows ? m[y * n + x] : m[x * n + y] }
        for rows in [true, false] {
            for y in 0..<n {
                var run = 1
                for x in 1..<n {
                    if at(x, y, rows) == at(x - 1, y, rows) {
                        run += 1
                    } else {
                        if run >= 5 { score += run - 2 }
                        run = 1
                    }
                }
                if run >= 5 { score += run - 2 }
                // Finder-like runs, dark:light:dark:light:dark 1:1:3:1:1 at any scale, with light 4 wide on one side
                // and at least 1 wide on the other (past the edge counts as light).
                var runs: [Int] = [n]   // alternating, light first
                var dark = false
                for x in 0..<n {
                    if at(x, y, rows) == dark { runs[runs.count - 1] += 1 } else { runs.append(1); dark.toggle() }
                }
                if dark { runs.append(n) } else { runs[runs.count - 1] += n }
                for j in stride(from: 3, to: runs.count - 3, by: 2) {
                    let a = runs[j - 2]
                    guard a > 0, runs[j - 1] == a, runs[j] == 3 * a, runs[j + 1] == a, runs[j + 2] == a else { continue }
                    if runs[j - 3] >= 4 * a && runs[j + 3] >= a { score += 40 }
                    if runs[j + 3] >= 4 * a && runs[j - 3] >= a { score += 40 }
                }
            }
        }
        for y in 0..<(n - 1) {
            for x in 0..<(n - 1) {
                let c = m[y * n + x]
                if m[y * n + x + 1] == c && m[(y + 1) * n + x] == c && m[(y + 1) * n + x + 1] == c { score += 3 }
            }
        }
        let darkCount = m.count { $0 }
        let k = (abs(darkCount * 20 - n * n * 10) + n * n - 1) / (n * n) - 1
        score += max(0, k) * 10
        return score
    }

    /// The code as SVG: a path of dark modules at `scale` per module, with a quiet zone of 4 modules, at (x, y).
    public func svgPath(x: Double, y: Double, module: Double) -> String {
        var d = ""
        func n(_ v: Double) -> String { String(format: "%.3f", v) }
        for row in 0..<size {
            var col = 0
            while col < size {
                guard isDark(col, row) else { col += 1; continue }
                var end = col
                while end < size && isDark(end, row) { end += 1 }
                d += "M\(n(x + Double(col) * module)) \(n(y + Double(row) * module))h\(n(Double(end - col) * module))v\(n(module))h\(n(-Double(end - col) * module))Z"
                col = end
            }
        }
        return d
    }
}
