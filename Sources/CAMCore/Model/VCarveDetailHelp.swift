import Foundation

/// The line under the inspector's Detail V-bit picker (#177): what the detail bit sharpens, or why it has nothing to
/// cut or would be refused. It says what the engine's checks say (`VCarveGenerator.detailPass`), shorter, so the
/// inspector and the generated job agree. Inlays and rotary stock are the inspector's own lines.
public struct VCarveDetailHelp: Equatable, Sendable {
    public var text: String
    /// Shown as a problem (orange): the detail bit is refused, has nothing to cut, or needs measuring.
    public var isProblem: Bool

    public init(text: String, isProblem: Bool) {
        self.text = text
        self.isProblem = isProblem
    }

    /// The line for a V-carve cut with `main`, and `detail` as its detail bit (nil: none chosen yet).
    public static func line(main: Tool, detail: Tool?, units: LengthUnit) -> VCarveDetailHelp {
        func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
        func angle(_ t: Tool) -> String {
            let a = t.includedAngle
            return (abs(a - a.rounded()) < 0.05 ? "\(Int(a.rounded()))" : String(format: "%.1f", a)) + "°"
        }
        let m = "T\(main.number)"
        let pointed = main.tipDiameter <= 1e-9
        guard let detail else {
            if pointed {
                return .init(text: "\(m) is entered as pointed, so a detail bit would have nothing to cut. If its tip is flat, "
                    + "measure it and enter it in the Tool Library.", isProblem: false)
            }
            return .init(text: "A finer V-bit, cut after \(m), that sharpens what \(m)'s \(len(main.tipDiameter)) tip leaves: "
                + "the ribbon along each groove's bottom and the rounded corners. It follows \(m)'s walls, so it can't cut past them.",
                isProblem: false)
        }
        let d = "T\(detail.number)"
        if !detail.shape.isTapered {
            return .init(text: "\(d) is \(detail.shape.withArticle); a detail bit must be a V-bit or engraving bit.", isProblem: true)
        }
        if detail.includedAngle > main.includedAngle + 0.01 {
            return .init(text: "\(d) (\(angle(detail))) is blunter than \(m) (\(angle(main))): its cone would cut past \(m)'s walls. "
                + "Choose one of \(angle(main)) or less.", isProblem: true)
        }
        if main.tipDiameter <= detail.tipDiameter + 1e-9 {
            let why = pointed ? "\(m) is entered as pointed" : "\(m)'s \(len(main.tipDiameter)) tip is no wider than \(d)'s"
            return .init(text: "\(why), so \(d) has nothing to cut and no detail pass is written. If \(m)'s tip is flat, measure it "
                + "and enter it.", isProblem: true)
        }
        if detail.tipDiameter <= 1e-9 {
            return .init(text: "\(d) is entered as pointed, but a real V-bit's tip never is. Measure it and enter it: where the real "
                + "tip is wider, the detail pass cuts below \(m)'s walls.", isProblem: true)
        }
        var text = "\(m)'s \(len(main.tipDiameter)) tip leaves a \(len(main.tipDiameter)) ribbon along each groove and rounds the "
            + "corners; \(d) sharpens them after \(m), following \(m)'s walls. Zero Z on the uncut top when \(d) goes in, not in the carving."
        if detail.includedAngle > main.includedAngle - 5 {
            text += " \(d) is within 5° of \(m): a real bit's angle can be a degree or two off, so a sharper one follows the walls with room to spare."
            return .init(text: text, isProblem: true)
        }
        return .init(text: text, isProblem: false)
    }
}
