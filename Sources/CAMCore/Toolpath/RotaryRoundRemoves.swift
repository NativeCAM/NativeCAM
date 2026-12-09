import Foundation

/// An indexed cut that a pass round the blank removes entirely (#393): pin holes drilled 12.7 mm into a blank whose
/// Turned Profile takes the neck there down to 12.26 mm end above the turned surface, so the part never has them.
/// Nothing is gouged or crashed, but a feature the user drew isn't on the part.
///
/// This is the deviation map's design-conflict check (#378, `DeviationJob.faceConflicts`), run on the design alone:
/// the round design (the drawn turned profile, the Rounding's diameter, the model's outside) on fresh cells round the
/// blank, and each face operation's cut floors laid onto them. Where every floor sits at or above the round design,
/// the toolpath cuts nothing the finished part keeps. `post` and `sim --deviation` agree because they're the same check.
///
/// Only the whole cut: a round pass that removes part of a face's cut (a Rounding through a pocket's edge) is the
/// deviation map's to report. And it's worded for the order: a round pass that runs first leaves the indexed toolpath
/// cutting only air; one that runs after cuts away what the indexed toolpath made.
extension RotaryIndex {
    static func removedByRoundIssues(_ project: Project, toolpaths: [Toolpath]) -> [JobIssue] {
        guard let blank = project.stock.rotary, !blank.isWrapped else { return [] }
        let roundAt = toolpaths.indices.filter { toolpaths[$0].wrapDiameter != nil && !toolpaths[$0].isEmpty }
        guard !roundAt.isEmpty, DeviationTarget.radialComparable(project) else { return [] }
        let angles = DeviationTarget.faceAngles(project).filter { a in
            toolpaths.contains { $0.wrapDiameter == nil && !$0.isEmpty && normalized($0.indexAngle ?? 0) == a }
        }
        guard !angles.isEmpty else { return [] }

        let job = JobResult(toolpaths: toolpaths, issues: [], estimate: nil, tiling: nil)
        let radial = RadialGrid(stock: project.stock, cellSize: nil, maxCells: 2_500_000)
        guard let round = try? DeviationTarget.buildRotary(project: project, job: job, grid: radial) else { return [] }
        var faceStock = project.stock
        faceStock.rotary = nil
        faceStock.thickness = blank.radius + blank.outerRadius
        let faceGrid = MaterialSimulator(stock: faceStock).grid
        let conflicts = DeviationJob.faceConflicts(project: project, job: job, grid: radial, round: round,
                                                   faces: angles.map { ($0, faceGrid) }, against: .model)
        var issues: [JobIssue] = []
        for conflict in conflicts where conflict.entire {
            guard let op = project.operations.first(where: { $0.enabled && $0.name == conflict.toolpath && !$0.kind.turnsWholeBlank })
            else { continue }
            let own = toolpaths.indices.filter {
                toolpaths[$0].sourceOperationID == op.id && toolpaths[$0].wrapDiameter == nil
                    && normalized(toolpaths[$0].indexAngle ?? 0) == conflict.face && !toolpaths[$0].isEmpty
            }
            guard let first = own.first else { continue }
            let by = conflict.by, verb = conflict.byIsPlural ? "have" : "has"
            let message: String
            if roundAt.allSatisfy({ $0 < first }) {
                message = "Cuts only air: \(by) before it \(verb) already removed everything it would cut, so the part won't "
                    + "have this feature. Make it deeper or move it onto material \(by) keep\(conflict.byIsPlural ? "" : "s")."
            } else {
                message = "Everything it cuts is removed by \(by)\(roundAt.allSatisfy { $0 > first } ? " after it" : ""), so the "
                    + "finished part won't have this feature. Make it deeper or move it onto material \(by) "
                    + "keep\(conflict.byIsPlural ? "" : "s")."
            }
            issues.append(JobIssue(.warning, message, operation: toolpaths[first].name))
        }
        return issues
    }
}
