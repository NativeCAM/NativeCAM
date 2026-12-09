import Foundation
import Testing
@testable import CAMCore

/// #408: a toolpath's cutting extents (the Mach4 header's Program extents, the travel check, tiling and the setup sheet)
/// take each arc's box exactly, not from samples a millimetre apart, which fell short of a small arc's bulge.
struct ArcExtentsTests {
    /// The box of points sampled finely along the motion.
    static func fineBox(_ m: Motion, from s: Vec3) -> (lo: Vec3, hi: Vec3) {
        var lo = s, hi = s
        for p in m.samples(from: s, maxStep: 0.0005) {
            lo = Vec3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z))
            hi = Vec3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
        }
        return (lo, hi)
    }

    static func box(_ m: Motion, from s: Vec3) -> (lo: Vec3, hi: Vec3) {
        var lo = s, hi = s
        for p in m.extremes(from: s) {
            lo = Vec3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z))
            hi = Vec3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
        }
        return (lo, hi)
    }

    /// Full circles, half and quarter arcs both ways, arcs starting off the axes, and a helix: the extremes give the
    /// arc's exact box.
    @Test func anArcsBoxIsExact() {
        let c = Vec2(10, 20)
        var cases: [(Motion, Vec3)] = []
        for r in [0.825, 3.0, 40.0] {
            for start in [0.0, 0.3, 1.2, 2.9, -2.0] {
                let s = Vec3(c + Vec2.fromAngle(start, length: r), -1)
                for sweep in [0.4, 1.6, 3.1, 4.7, 2 * .pi] {
                    for ccw in [true, false] {
                        let endAngle = start + (ccw ? sweep : -sweep)
                        let end = Vec3(c + Vec2.fromAngle(endAngle, length: r), -1.5)
                        cases.append((Motion(kind: ccw ? .arcCCW : .arcCW, end: end, center: c, feed: 1000), s))
                    }
                }
            }
        }
        for (m, s) in cases {
            let exact = Self.box(m, from: s), fine = Self.fineBox(m, from: s)
            for (a, b) in [(exact.lo.x, fine.lo.x), (exact.lo.y, fine.lo.y), (exact.hi.x, fine.hi.x), (exact.hi.y, fine.hi.y),
                           (exact.lo.z, fine.lo.z), (exact.hi.z, fine.hi.z)] {
                #expect(abs(a - b) < 1e-6, "\(m.kind) from \(s) to \(m.end): \(exact) vs \(fine)")
            }
        }
        // A straight move's box is its ends.
        #expect(Motion.feed(Vec3(1, 2, 3), 500).extremes(from: .zero) == [Vec3(1, 2, 3)])
    }

    /// The fixture #408 was found on: a Ø8 mm hole profiled inside with the 1/4" end mill, its tool centre on a
    /// 0.825 mm circle written as arcs. The extents reach the circle's full width.
    @Test func theSmallHolesExtentsReachItsBulge() throws {
        let url = DrawnPartTests.folder.appendingPathComponent("hole-inside-drawn-part.nativecam")
        let p = try Project.decode(Data(contentsOf: url))
        let job = CAMEngine.generate(p)
        let hole = try #require(job.toolpaths.first { $0.name == "Hole" })
        let ext = try #require(hole.cuttingExtents)
        var lo = Vec3(.infinity, .infinity, .infinity), hi = Vec3(-.infinity, -.infinity, -.infinity)
        hole.forEachMotion { s, m in
            guard m.kind != .rapid, m.kind != .dwell else { return }
            for q in [s] + m.samples(from: s, maxStep: 0.001) {
                lo = Vec3(min(lo.x, q.x), min(lo.y, q.y), min(lo.z, q.z))
                hi = Vec3(max(hi.x, q.x), max(hi.y, q.y), max(hi.z, q.z))
            }
        }
        #expect(abs(ext.min.x - lo.x) < 1e-5 && abs(ext.max.x - hi.x) < 1e-5, "\(ext) vs \(lo) \(hi)")
        #expect(abs(ext.min.y - lo.y) < 1e-5 && abs(ext.max.y - hi.y) < 1e-5, "\(ext) vs \(lo) \(hi)")
    }
}
