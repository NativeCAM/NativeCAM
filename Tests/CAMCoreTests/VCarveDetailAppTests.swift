import Foundation
import Testing
@testable import CAMCore

/// What the app's Detail V-bit picker (#177, PR 3) reads from CAMCore: the bits it offers
/// (`ToolLibrary.detailCandidates(for:)`), the line under it (`VCarveDetailHelp`), the bits the toolpath list and the
/// job's bit lists show (`CAMOperation.toolsInCutOrder`), and that matching an inlay's sides never copies a detail bit.
/// The fixtures and tools are `VCarveDetailTests`'.
struct VCarveDetailAppTests {
    typealias D = VCarveDetailTests

    static let library = ToolLibrary(tools: [D.ninety, D.sixty, D.pointed, D.endMill, D.smallEndMill, D.detail, D.nearly,
                                             D.blunt, D.zeroTip,
                                             Tool(id: D.id(990), number: 20, name: "60° engraving bit", shape: .engraving,
                                                  diameter: 3.175, fluteLength: 6, includedAngle: 60, tipDiameter: 0.2,
                                                  cutting: D.fine),
                                             Tool(id: D.id(991), number: 21, name: "Tapered ball nose", shape: .taperedBallNose,
                                                  diameter: 6.35, fluteLength: 25, includedAngle: 3.58, tipDiameter: 1.6,
                                                  cutting: D.fine)])

    // MARK: The picker's bits

    /// Under a 90° main bit: every V-bit and engraving bit of 90° or less except the main bit itself, in library order.
    /// No end mill and no tapered ball nose, even one far sharper than 90°.
    @Test func candidatesUnderNinetyAreTheSharperVBits() {
        let names = Self.library.detailCandidates(for: D.ninety).map(\.number)
        #expect(names == [D.sixty.number, D.pointed.number, D.detail.number, D.nearly.number, D.blunt.number, D.zeroTip.number, 20])
    }

    /// Under a 60° main bit, the 88° and 90° bits are blunter and left out; 60° bits stay.
    @Test func candidatesLeaveOutBlunterBits() {
        let names = Self.library.detailCandidates(for: D.sixty).map(\.number)
        #expect(names == [D.detail.number, D.zeroTip.number, 20])
        #expect(!names.contains(D.blunt.number))
        #expect(!names.contains(D.nearly.number))
    }

    /// The main bit is never its own detail bit, nor is a copy of it under another ID (the same bit).
    @Test func candidatesLeaveOutTheMainBit() {
        var copy = D.ninety
        copy.id = D.id(992)
        let library = ToolLibrary(tools: Self.library.tools + [copy])
        #expect(!library.detailCandidates(for: D.ninety).contains { $0.id == D.ninety.id || $0.id == copy.id })
    }

    /// A V-carve cut with an end mill has no detail bit to offer.
    @Test func noCandidatesUnderAnEndMill() {
        #expect(Self.library.detailCandidates(for: D.endMill).isEmpty)
    }

    // MARK: The line under it

    /// The line under the picker agrees with what the engine says about each fixture: a problem (orange) exactly where
    /// the engine refuses the detail bit, finds nothing for it to cut, or warns about it; plain where it cuts cleanly.
    @Test(arguments: [
        ("sign", false), ("flat-clear", false), ("start-depth", false), ("shallow-v", false),
        ("pointed-main", true), ("same-angle", true), ("blunter", true), ("not-a-v-bit", true), ("zero-tip", true),
    ])
    func helpAgreesWithTheEngine(fixture: String, problem: Bool) throws {
        let p = try D.fixture(fixture)
        // The V-carve (start-depth's first toolpath is its pocket).
        let op = try #require(p.operations.first { if case .vcarve = $0.kind { true } else { false } })
        guard case let .vcarve(params) = op.kind else { return }
        let help = VCarveDetailHelp.line(main: op.tool, detail: params.detailTool, units: p.displayUnits)
        #expect(help.isProblem == problem, "\(fixture): \(help.text)")
        let job = CAMEngine.generate(p)
        let about = job.issues.filter { $0.message.localizedCaseInsensitiveContains("detail") }
        let flagged = about.contains { $0.severity == .error || $0.severity == .warning }
            || about.contains { $0.severity == .info && $0.message.contains("nothing to cut") }
        #expect(flagged == problem, "\(fixture): \(job.issues.map { "\($0.severity): \($0.message)" })")
    }

    @Test func helpWithNoDetailBitSaysWhatOneWouldDo() {
        let line = VCarveDetailHelp.line(main: D.ninety, detail: nil, units: .mm)
        #expect(!line.isProblem)
        #expect(line.text.contains("T6's 0.80 mm tip") || line.text.contains("T6's 0.8"), "\(line.text)")
        #expect(line.text.contains("can't cut past them"))
        let pointed = VCarveDetailHelp.line(main: D.pointed, detail: nil, units: .mm)
        #expect(pointed.text.contains("T4 is entered as pointed, so a detail bit would have nothing to cut"))
    }

    @Test func helpForAGoodPairNamesBothBitsAndTheZero() {
        let line = VCarveDetailHelp.line(main: D.ninety, detail: D.detail, units: .mm)
        #expect(!line.isProblem)
        #expect(line.text.contains("T7 sharpens them after T6, following T6's walls"))
        #expect(line.text.contains("Zero Z on the uncut top when T7 goes in"))
    }

    /// In an inch job the tip is given in inches.
    @Test func helpUsesTheJobsUnit() {
        let line = VCarveDetailHelp.line(main: D.ninety, detail: D.detail, units: .inch)
        #expect(line.text.contains(" in tip"), "\(line.text)")
        #expect(!line.text.contains(" mm"), "\(line.text)")
    }

    // MARK: Where the bits are shown

    /// The toolpath list and the job's bit lists show the clearing end mill, the main bit, then the detail bit.
    @Test func toolsInCutOrderEndWithTheDetailBit() throws {
        let op = try D.fixture("flat-clear").operations[0]
        #expect(op.toolsInCutOrder.map(\.number) == [2, 6, 7])
        let sign = try D.fixture("sign").operations[0]
        #expect(sign.toolsInCutOrder.map(\.number) == [6, 7])
    }

    /// A detail bit with nothing to cut (a pointed main bit) isn't listed: no toolpath cuts with it.
    @Test func aDetailBitWithNothingToCutIsntListed() throws {
        let op = try D.fixture("pointed-main").operations[0]
        #expect(op.toolsInCutOrder.map(\.number) == [D.pointed.number])
    }

    /// Every other kind lists what it did before: its clearance tool, then its own.
    @Test func otherOperationsListTheirToolsAsBefore() throws {
        let job = try D.fixture("start-depth")
        for op in job.operations where op.detailTool == nil {
            #expect(op.toolsInCutOrder == [op.clearanceTool, op.tool].compactMap { $0 })
        }
    }

    // MARK: Inlays

    /// Matching an inlay's sides (Update / Match It) copies P and the V-bit, never a detail bit: the partner keeps its own
    /// (none), so a match can't put a detail bit on an inlay.
    @Test func matchingAnInlayNeverCopiesADetailBit() throws {
        let p = try D.fixture("inlay")
        let pocket = p.operations[0]
        guard case let .vcarve(pp) = pocket.kind else { Issue.record("not a V-carve"); return }
        #expect(pp.detailTool != nil)
        var plug = pocket
        plug.id = D.id(993)
        var q = pp
        q.detailTool = nil
        q.inlay = VCarveInlay(role: .plug)
        plug.kind = .vcarve(q)
        let matched = pocket.inlayPartnerMatched(plug)
        guard case let .vcarve(m) = matched.kind else { Issue.record("not a V-carve"); return }
        #expect(m.detailTool == nil)
    }
}
