import Foundation
import Testing
@testable import CAMCore

/// #296: every X the operator reads for a rotary job (the setup sheet and the checks) counts from X zero, as the G-code
/// does: the jaw face, with part of the blank held in the chuck.
struct RotaryXOriginTests {
    /// The X range the program header gives ("(Program extents: X… to X…").
    static func programX(_ gcode: String) throws -> ClosedRange<Double> {
        let line = try #require(gcode.split(whereSeparator: \.isNewline).first { $0.contains("(Program extents:") })
        let words = line.split(separator: " ").filter { $0.hasPrefix("X") }.compactMap { Double($0.dropFirst()) }
        #expect(words.count == 2, "\(line)")
        return (words.min() ?? 0)...(words.max() ?? 0)
    }

    /// Every "X <number>", and the far end of "X <number> in to <number>", in `text`, tags stripped.
    static func xFigures(_ text: String) -> [Double] {
        let plain = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let re = try! NSRegularExpression(pattern: "\\bX (-?[0-9]+\\.[0-9]+)(?: (?:in|mm))?(?: to (-?[0-9]+\\.[0-9]+))?")
        return re.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).flatMap { m in
            [1, 2].compactMap { k in Range(m.range(at: k), in: plain).flatMap { Double(plain[$0]) } }
        }
    }

    static func check(_ p: Project, slack: Double) throws {
        let job = CAMEngine.generate(p)
        let gcode = String(decoding: GoldenPostTests.post(p, job.toolpaths), as: UTF8.self)
        let range = try Self.programX(gcode)
        let sheet = SetupSheet.html(project: p, job: job)
        let figures = Self.xFigures(sheet) + job.issues.flatMap { Self.xFigures($0.message) }
        #expect(!figures.isEmpty)
        let off = figures.filter { $0 < range.lowerBound - slack || $0 > range.upperBound + slack }
        #expect(off.isEmpty, "\(p.name): X figures \(off) outside the program's X \(range) (± \(slack))")
    }

    /// The demo table leg with an inch held: the 3D rotary rows and the chip-load note give X as the program does.
    @Test func theTableLegsSheetAndChecksMatchTheProgram() throws {
        // An inch longer bar with the leg moved an inch along, clear of the jaw face, as with an inch in the chuck.
        var p = Project.demoTableLeg()
        var blank = try #require(p.stock.rotary)
        blank.length += 1.inch
        blank.chuckGrip = 1.inch
        p.stock.setRotary(blank)
        for i in p.shapes.indices where p.shapes[i].name == "Leg" { p.shapes[i].position.x += 1.inch }
        try Self.check(p, slack: 0.25)   // a model's ends against the cut: within a tool's width
    }

    /// A Turned Profile with an inch held: the part's X range on the sheet is the profile's, less the inch.
    @Test func aTurnedProfilesSheetCountsFromTheJawFace() throws {
        let p = TurnedProfileTests.baluster()
        let sheet = SetupSheet.html(project: p, job: CAMEngine.generate(p))
        #expect(sheet.contains("from X 1.000 in to 10.000 in along the blank"), "\(sheet.count)")
        try Self.check(p, slack: 0.25)
    }

    @Test func workAlongIsThePostedX() {
        var stock = Stock()
        stock.setRotary(RotaryStock(length: 12.inch, chuckGrip: 1.inch))
        #expect(abs(stock.workAlong(3.inch) - 2.inch) < 1e-9)
        #expect(abs(stock.workAlong(3.inch) - stock.toWork(Vec3(3.inch, stock.height / 2, 0)).x) < 1e-9)
    }
}
