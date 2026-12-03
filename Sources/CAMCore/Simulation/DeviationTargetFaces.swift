import Foundation

/// The deviation map on a rotary job's indexed faces (#250 PR 2a).
///
/// The simulation carves each face (each distinct index angle) in its own frame: every indexed cut is a top-down cut
/// into the face under the spindle, on a flat grid whose top is the face's Z0 (the blank's radius) and which reaches
/// down to the far side of the blank (`SimulationSession.faces`). So each face is compared exactly as a flat job is,
/// with the flat target (`DeviationTarget.build`) built from that face's own toolpaths on the face's flat stock: a
/// profile's part, a pocket's floor, a hole's depth, a V-carve's slope, a 3D model on that face.
///
/// What a face can't see: a face's grid holds only its own toolpaths' cuts. A cut one face's toolpaths make into
/// another face's part, or a pass round the blank (a Turned Profile, a Rounding, a 3D rotary toolpath) makes into a
/// face, isn't on that face's grid, so it isn't seen there. The report says so on every job with faces, a clean one
/// included (#250 decision 3).
extension DeviationTarget {
    /// The faces a rotary job's indexed toolpaths cut, as normalized index angles (degrees), in the order the
    /// operations first name them. Empty on a wrapped job, which has no faces.
    public static func faceAngles(_ project: Project) -> [Double] {
        guard let blank = project.stock.rotary, !blank.isWrapped else { return [] }
        var angles: [Double] = []
        for op in project.operations where op.enabled && !op.kind.turnsWholeBlank {
            for a in op.rotaryAngles.map(RotaryIndex.normalized) where !angles.contains(a) { angles.append(a) }
        }
        return angles
    }

    /// `project` as the flat job face `angle` (a normalized index angle) is: the enabled operations that cut that
    /// face, on the face's own flat stock (the face's Z0 at the top, down to the far side of the blank, as the
    /// simulation's face grid is). nil on a flat or wrapped job.
    public static func faceProject(_ project: Project, angle: Double) -> Project? {
        guard let blank = project.stock.rotary, !blank.isWrapped else { return nil }
        var p = project
        p.stock.rotary = nil
        p.stock.thickness = blank.radius + blank.outerRadius
        p.operations = project.operations.filter { op in
            op.enabled && !op.kind.turnsWholeBlank && op.rotaryAngles.contains { RotaryIndex.normalized($0) == angle }
        }
        return p
    }

    /// The toolpaths that cut face `angle`: the job's indexed toolpaths at that angle.
    public static func faceToolpaths(_ toolpaths: [Toolpath], angle: Double) -> [Toolpath] {
        toolpaths.filter { $0.wrapDiameter == nil && RotaryIndex.normalized($0.indexAngle ?? 0) == angle }
    }

    /// Whether face `angle` has anything the flat comparison judges.
    public static func faceComparable(_ project: Project, angle: Double) -> Bool {
        faceProject(project, angle: angle).map { refusal(for: $0) == nil } ?? false
    }

    /// Whether any of a rotary job's faces has anything the flat comparison judges.
    public static func facesComparable(_ project: Project) -> Bool {
        faceAngles(project).contains { faceComparable(project, angle: $0) }
    }

    /// Builds face `angle`'s target on `grid`, the simulation's grid for that face (`SimulationSession.grid(face:)`).
    /// `job` is the whole project's generated job; only that face's toolpaths are used from it.
    public static func buildFace(project: Project, job: JobResult, angle: Double, grid: HeightGrid,
                                 against: Against = .model) throws -> DeviationTarget {
        guard let face = faceProject(project, angle: angle) else { throw Refusal.nothing }
        var own = job
        own.toolpaths = faceToolpaths(job.toolpaths, angle: angle)
        return try build(project: face, job: own, grid: grid, against: against)
    }
}

/// Everything a rotary job's deviation map compares (#250): the cells round the blank (`RadialGrid`, laid flat as its
/// unrolled sheet) and each indexed face's own grid, as separate sections. Each section is compared on its own cells
/// and gets its own map; `DeviationReport.init(sections:…)` puts them in one report.
public struct DeviationJob: Sendable {
    public struct Section: Sendable {
        /// The face's normalized index angle, degrees; nil for the cells round the blank.
        public var face: Double?
        /// The cells compared: the face's grid, or the radial grid laid flat.
        public var grid: HeightGrid
        public var target: DeviationTarget
        /// The toolpaths that cut these cells, for naming what cut a spot deepest.
        public var toolpaths: [Toolpath]
    }

    /// Round the blank first (when the job has anything compared there), then the faces in the job's order.
    public var sections: [Section]
    /// Faces with nothing the map judges, and how many toolpaths cut them: their cuts aren't compared.
    public var uncomparedFaces: [Double]
    public var uncomparedFaceToolpaths: Int
    /// Toolpaths that cut round the blank when nothing there is compared (only faces are): their cuts aren't compared.
    public var uncomparedRoundToolpaths: Int

    /// Builds every section of `project`'s comparison. `radial` is the simulation round the blank (nil when nothing
    /// was simulated there); `faces` each face's angle (`SimulationSession.faceAngles`) and grid at the end of the
    /// simulation. Throws `Refusal.rotary` when nothing at all is compared.
    public static func rotary(project: Project, job: JobResult, radial: RadialGrid?, faces: [(angle: Double, grid: HeightGrid)],
                              against: DeviationTarget.Against = .model) throws -> DeviationJob {
        var sections: [Section] = []
        let round = job.toolpaths.filter { $0.wrapDiameter != nil && !$0.isEmpty }
        var uncomparedRound = 0
        if let radial, !round.isEmpty, DeviationTarget.radialComparable(project) {
            let target = try DeviationTarget.buildRotary(project: project, job: job, grid: radial, against: against)
            sections.append(Section(face: nil, grid: radial.unrolled, target: target, toolpaths: job.toolpaths))
        } else {
            uncomparedRound = round.count
        }
        var uncomparedFaces: [Double] = [], uncomparedFaceToolpaths = 0
        for (angle, grid) in faces {
            let own = DeviationTarget.faceToolpaths(job.toolpaths, angle: angle)
            let cutting = own.filter { !$0.isEmpty }.count
            guard cutting > 0 else { continue }
            guard DeviationTarget.faceComparable(project, angle: angle) else {
                uncomparedFaces.append(angle)
                uncomparedFaceToolpaths += cutting
                continue
            }
            do {
                let target = try DeviationTarget.buildFace(project: project, job: job, angle: angle, grid: grid, against: against)
                sections.append(Section(face: angle, grid: grid, target: target, toolpaths: own))
            } catch let refusal as DeviationTarget.Refusal where refusal == .nothing {
                // A model the boundary rules can't place: nothing judged on this face.
                uncomparedFaces.append(angle)
                uncomparedFaceToolpaths += cutting
            }
        }
        guard !sections.isEmpty else { throw DeviationTarget.Refusal.rotary }
        // Round the blank, the indexed toolpaths left uncompared are those on faces with nothing judged.
        if sections[0].face == nil {
            sections[0].target.radial?.indexed = uncomparedFaceToolpaths
        }
        return DeviationJob(sections: sections, uncomparedFaces: uncomparedFaces, uncomparedFaceToolpaths: uncomparedFaceToolpaths,
                            uncomparedRoundToolpaths: uncomparedRound)
    }

    /// True when the comparison has a face: the report then gives a section per grid.
    public var hasFaces: Bool { sections.contains { $0.face != nil } }
}
