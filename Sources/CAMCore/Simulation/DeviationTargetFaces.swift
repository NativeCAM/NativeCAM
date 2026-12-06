import Foundation

/// The deviation map on a rotary job's indexed faces (#250 PR 2a).
///
/// The simulation carves each face (each distinct index angle) in its own frame: every indexed cut is a top-down cut
/// into the face under the spindle, on a flat grid whose top is the face's Z0 (the blank's radius) and which reaches
/// down to the far side of the blank (`SimulationSession.faces`). So each face is compared exactly as a flat job is,
/// with the flat target (`DeviationTarget.build`) built from that face's own toolpaths on the face's flat stock: a
/// profile's part, a pocket's floor, a hole's depth, a V-carve's slope, a 3D model on that face.
///
/// A 3D toolpath on a face (3D roughing or finishing, a moulding) isn't compared yet: a face it cuts is left out, and
/// the report names it. Its model on the face's flat stock hasn't been checked against a cut part, and a target in the
/// wrong frame could sit below the true design, which would hide a gouge.
///
/// What a face can't see: a face's grid holds only its own toolpaths' cuts. A cut one face's toolpaths make into
/// another face's part isn't on that face's grid, so it isn't seen there; the report says so on every job with faces,
/// a clean one included (#250 decision 3). A pass round the blank (a Turned Profile, a Rounding, a 3D rotary toolpath)
/// isn't on a face's grid either, but it's judged round the blank against its own design, over a face's cuts too, and
/// a face's cut that design removes is reported as a design conflict (#378, `DeviationFaceConflicts.swift`).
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
    ///
    /// `operations`, when given, are the IDs of the operations whose toolpaths the job put on that face (what the
    /// simulation carves there); without them the face's operations are worked out from their kinds and index angles,
    /// the same rule `CAMEngine` follows (only a kind that turns the whole blank is wrapped on a faces job).
    public static func faceProject(_ project: Project, angle: Double, operations: Set<UUID>? = nil) -> Project? {
        guard let blank = project.stock.rotary, !blank.isWrapped else { return nil }
        var p = project
        p.stock.rotary = nil
        p.stock.thickness = blank.radius + blank.outerRadius
        p.operations = project.operations.filter { op in
            if let operations { return operations.contains(op.id) }
            return op.enabled && !op.kind.turnsWholeBlank && op.rotaryAngles.contains { RotaryIndex.normalized($0) == angle }
        }
        return p
    }

    /// Whether face `angle` has a 3D toolpath (3D roughing or finishing, a moulding), which isn't compared on a face yet.
    public static func faceHas3D(_ project: Project, angle: Double) -> Bool {
        faceProject(project, angle: angle)?.operations.contains { $0.kind.is3D } ?? false
    }

    /// The toolpaths that cut face `angle`: the job's indexed toolpaths at that angle.
    public static func faceToolpaths(_ toolpaths: [Toolpath], angle: Double) -> [Toolpath] {
        toolpaths.filter { $0.wrapDiameter == nil && RotaryIndex.normalized($0.indexAngle ?? 0) == angle }
    }

    /// Whether face `angle` has anything the flat comparison judges, and no 3D toolpath.
    public static func faceComparable(_ project: Project, angle: Double) -> Bool {
        guard let face = faceProject(project, angle: angle), !face.operations.contains(where: { $0.kind.is3D }) else { return false }
        return refusal(for: face) == nil
    }

    /// Whether any of a rotary job's faces has anything the flat comparison judges.
    public static func facesComparable(_ project: Project) -> Bool {
        faceAngles(project).contains { faceComparable(project, angle: $0) }
    }

    /// Builds face `angle`'s target on `grid`, the simulation's grid for that face (`SimulationSession.grid(face:)`).
    /// `job` is the whole project's generated job; only that face's toolpaths are used from it.
    /// `operation`, when given, builds the target from that one operation's toolpaths on the face.
    public static func buildFace(project: Project, job: JobResult, angle: Double, grid: HeightGrid,
                                 against: Against = .model, operation: UUID? = nil) throws -> DeviationTarget {
        let toolpaths = faceToolpaths(job.toolpaths, angle: angle).filter { operation == nil || $0.sourceOperationID == operation }
        guard let face = faceProject(project, angle: angle, operations: Set(toolpaths.map(\.sourceOperationID))),
              !face.operations.contains(where: { $0.kind.is3D }) else { throw Refusal.nothing }
        var own = job
        own.toolpaths = toolpaths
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
    /// Faces with nothing the map judges, or a 3D toolpath (`faces3D`), and how many toolpaths cut them: their cuts
    /// aren't compared.
    public var uncomparedFaces: [Double]
    /// The uncompared faces that have a 3D toolpath.
    public var faces3D: [Double]
    public var uncomparedFaceToolpaths: Int
    /// Toolpaths that cut round the blank when nothing there is compared (only faces are): their cuts aren't compared.
    public var uncomparedRoundToolpaths: Int
    /// Face cuts the design round the blank removes, entirely or in part (#378): design conflicts, not gouges.
    public var faceConflicts: [FaceConflict] = []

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
            // Only the wrapped toolpaths cut these cells: an indexed toolpath's face XY isn't the unrolled sheet's.
            sections.append(Section(face: nil, grid: radial.unrolled, target: target, toolpaths: round))
        } else {
            uncomparedRound = round.count
        }
        var uncomparedFaces: [Double] = [], faces3D: [Double] = [], uncomparedFaceToolpaths = 0
        for (angle, grid) in faces {
            let own = DeviationTarget.faceToolpaths(job.toolpaths, angle: angle)
            let cutting = own.filter { !$0.isEmpty }.count
            guard cutting > 0 else { continue }
            guard DeviationTarget.faceComparable(project, angle: angle) else {
                uncomparedFaces.append(angle)
                if DeviationTarget.faceHas3D(project, angle: angle) { faces3D.append(angle) }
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
        var conflicts: [FaceConflict] = []
        if sections[0].face == nil {
            sections[0].target.radial?.indexed = uncomparedFaceToolpaths
            if let radial, sections.count > 1 {
                conflicts = faceConflicts(project: project, job: job, grid: radial, round: sections[0].target, faces: faces, against: against)
            }
        }
        return DeviationJob(sections: sections, uncomparedFaces: uncomparedFaces, faces3D: faces3D,
                            uncomparedFaceToolpaths: uncomparedFaceToolpaths,
                            uncomparedRoundToolpaths: uncomparedRound, faceConflicts: conflicts)
    }

    /// True when the comparison has a face: the report then gives a section per grid.
    public var hasFaces: Bool { sections.contains { $0.face != nil } }
}
