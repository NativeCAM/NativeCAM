import Foundation

/// The programs chosen in File ▸ Calibration Programs…, built and checked, and reviewed before they're saved as every
/// program export is (#234, #232's `ExportReview`): an error blocks the save (none of them is written), and warnings
/// have to be acknowledged first. Calibration programs run on the real machine too, so their warnings are shown, not
/// dropped.
public struct CalibrationExport: Sendable {
    /// The programs that could be made, in the order chosen: timing, rotary, ladder.
    public var programs: [Calibration.Program]
    /// Why a chosen program couldn't be made at all (`Calibration.Refused`): an error each.
    public var refusals: [String]

    public init(programs: [Calibration.Program], refusals: [String] = []) {
        self.programs = programs
        self.refusals = refusals
    }

    /// Builds the chosen programs for `machine`: the timing suite with `timing`, the rotary check when `rotary`, and the
    /// ladder with `ladder`. One that can't be made is a refusal; the others are still made.
    public init(machine: MachineProfile, timing: Calibration.TimingOptions?, rotary: Bool, ladder: Calibration.LadderOptions?) {
        var programs: [Calibration.Program] = [], refusals: [String] = []
        let builds: [(Calibration.Kind, (() throws -> Calibration.Program)?)] = [
            (.timing, timing.map { o in { try Calibration.timing(machine: machine, options: o) } }),
            (.rotary, rotary ? { try Calibration.rotary(machine: machine) } : nil),
            (.ladder, ladder.map { o in { try Calibration.ladder(machine: machine, options: o) } }),
        ]
        for case let (kind, build?) in builds {
            do { programs.append(try build()) } catch {
                refusals.append("\(kind.label): \(error.localizedDescription)")
            }
        }
        self.init(programs: programs, refusals: refusals)
    }

    /// The checks, for `ExportChecks`: each program's `GCodeCheck` and verification issues under its file, each refusal
    /// as an error of the job, and how each program was fitted to the machine as information (#259).
    public var review: ExportReview {
        ExportReview(jobIssues: refusals.map { JobIssue(.error, "Not made: \($0)") }
                         + programs.flatMap { p in p.fit.map { JobIssue(.info, "\(p.kind.label): \($0)") } },
                     fileIssues: programs.flatMap { p in p.issues.map { (file: "\(p.kind.label) - \(p.fileName)", issue: $0) } },
                     operations: [])
    }

    /// What the review sheet calls what's being saved: "the timing suite and the chip-load ladder", or "the calibration
    /// programs" when one couldn't be made.
    public var what: String {
        guard refusals.isEmpty else { return "the calibration programs" }
        let names = programs.map { "the " + $0.kind.label.lowercased() }
        switch names.count {
        case 0: return "the calibration programs"
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    /// Each program's files: the G-code (ASCII), its recording sheet and (timing and rotary) its times file.
    public var files: [(name: String, text: String, ascii: Bool)] {
        programs.flatMap { program -> [(name: String, text: String, ascii: Bool)] in
            let stem = program.kind.fileStem
            var out = [(name: program.fileName, text: program.gcode, ascii: true), (name: stem + ".html", text: RecordingSheet.html(program), ascii: false)]
            if program.kind != .ladder { out.append((name: stem + "-times.csv", text: Calibration.timesCSV(program), ascii: false)) }
            return out
        }
    }

    /// Writes every file to `folder` once the review allows it (`ExportReview.allowsExport`): nothing at all with an
    /// error, nor with warnings not `acknowledged`.
    public func write(to folder: URL, acknowledged: Bool) -> (written: [String], problems: [String]) {
        let review = review
        guard review.allowsExport(acknowledged: acknowledged) else {
            let reason = review.decision == .blocked
                ? "\(review.errorCount) error\(review.errorCount == 1 ? "" : "s") must be fixed first"
                : "\(review.warningCount) warning\(review.warningCount == 1 ? "" : "s") weren't acknowledged"
            return ([], ["Nothing saved: \(reason)."])
        }
        var written: [String] = [], problems: [String] = []
        for file in files {
            do {
                try file.text.write(to: folder.appendingPathComponent(file.name), atomically: true, encoding: file.ascii ? .ascii : .utf8)
                written.append(file.name)
            } catch {
                problems.append("Can't write \(file.name): \(error.localizedDescription)")
            }
        }
        return (written, problems)
    }
}
