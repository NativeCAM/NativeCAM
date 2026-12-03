import Foundation

/// Which feature of a 3D model a derived shape is (#180), and the model it follows. A derived shape is an ordinary
/// vector shape (its `kind` is the feature's loops, in design coordinates) that's worked out again from the model
/// whenever the model moves, turns, scales or changes depth, so a toolpath on it can never be left cutting where the
/// model used to be. Its heights are kept in the model's own frame, so they follow the model up and down too.
public struct DerivedFeature: Hashable, Codable, Sendable {
    public enum Feature: Hashable, Codable, Sendable {
        /// The model's outline from above, grown by the clearance: an outside profile round it can't touch the model.
        case outline
        /// The model's shadow at a height (mm above its lowest point, in its own unscaled frame), grown by the
        /// clearance: nothing of the model above that height lies outside it.
        case slice(height: Double)
        /// The model's true cross-section at a height (as `slice`): a reference only. Cut round the slice instead,
        /// since the model may overhang the section.
        case section(height: Double)
        /// A flat floor at a height (as `slice`): the region a pocket cut to that floor may clear
        /// (`ModelFeatures.Level.regions`), less its round holes, grown by the clearance. A deeper floor inside it is
        /// part of it (a stepped pocket).
        case floor(height: Double)
        /// The model's round holes straight along Z of one size, ending at one floor (`bottom`, as `slice`'s height; the
        /// model's lowest point for a through hole): a circle at each, the size the rule picks less the clearance, so a
        /// Drill toolpath on it can't cut a hole's wall. `diameter` is in the model's own frame (before its scale).
        case holes(bottom: Double, diameter: Double, through: Bool, size: HoleSize)

        /// Its height, mm above the model's lowest point, in its own frame; nil for the outline.
        public var height: Double? {
            switch self {
            case .outline: nil
            case let .slice(h), let .section(h), let .floor(h): h
            case let .holes(b, _, _, _): b
            }
        }

        /// A floor or holes: format 38 (`DerivedFeature.floorsFormatVersion`).
        public var isFloorOrHoles: Bool {
            switch self {
            case .floor, .holes: true
            default: false
            }
        }

        /// The same feature, its height matched within a micron.
        func matches(_ other: Feature) -> Bool {
            switch (self, other) {
            case (.outline, .outline): true
            case let (.slice(a), .slice(b)), let (.section(a), .section(b)), let (.floor(a), .floor(b)): abs(a - b) < 1e-6
            case let (.holes(a, d, t, r), .holes(b, e, u, q)): t == u && r == q && abs(a - b) < 1e-6 && abs(d - e) < 1e-6
            default: false
            }
        }
    }

    /// Which diameter a derived hole is cut to (#180, owner's Q2).
    public enum HoleSize: String, Hashable, Codable, Sendable, CaseIterable {
        /// The largest circle inside the faceted hole: never larger than the hole as the mesh has it.
        case inscribed
        /// The circle through the facets' corners: the size the CAD drew. Cuts the facets' corners away, so the gouge
        /// gate refuses it where they stand out more than its tolerance.
        case vertex
    }

    /// The model shape (`DesignShape.id`) it follows.
    public var model: UUID
    public var feature: Feature
    /// How far a toolpath on it keeps clear of the model, mm (`FromModelSettings.clearance`); sections aren't grown. The
    /// loops are grown by this plus what a toolpath may stray toward them (`toolpathAllowance`), so the cut as posted,
    /// arcs and all, still keeps this much clear.
    public var clearance: Double
    /// For a slice or section, the depth below the material top it was asked for, mm: when the model changes depth it
    /// moves away from it, and running `from-model` again at that depth moves it back. nil for the others (and in files
    /// made before it was kept).
    public var madeAt: Double?

    public init(model: UUID, feature: Feature, clearance: Double = FromModelSettings().clearance, madeAt: Double? = nil) {
        self.model = model
        self.feature = feature
        self.clearance = clearance
        self.madeAt = madeAt
    }

    /// The project format a derived shape needs: an older build would cut its stored loops without following the model,
    /// or checking its toolpaths against it.
    public static let formatVersion = 37
    /// The format that adds floors and holes derived from a model, and depths that follow it (`DepthSettings` and
    /// `DrillParams.followsModel`): a format-37 build can't read the new features, and would cut a stale depth.
    public static let floorsFormatVersion = 38
}

public extension ModelSpec {
    /// The design Z (below the material top) of a point `height` mm above the model's lowest point in its own frame.
    func designZ(height h: Double) -> Double {
        let H = naturalSize.z
        return -topOffset - (H - h) * (H > 0 ? depth / H : 0)
    }

    /// The height above the model's lowest point, in its own frame, of design Z `z`.
    func height(designZ z: Double) -> Double {
        let H = naturalSize.z
        guard depth > 0 else { return H }
        return H - (-z - topOffset) * H / depth
    }
}

extension DerivedFeature {
    /// How far a toolpath may stray from its vectors toward them on `machine`, mm: the chords of an offset's round
    /// corners (the generators' arc tolerance) and, where the post writes arcs, the arcs fitted to the moves.
    public static func toolpathAllowance(_ machine: MachineProfile) -> Double {
        min(0.005, machine.arcFitTolerance / 2) + (machine.outputArcs ? machine.arcFitTolerance : 0)
    }

    /// The feature's loops for `model` as it's placed now, in design coordinates, grown by the clearance and
    /// `allowance` (sections aren't grown). Empty when `model` isn't a flat 3D model, or the feature has nothing there (a
    /// slice above its top).
    public func loops(of model: DesignShape, allowance: Double = 0) -> [Polyline] {
        guard let spec = model.modelSpec, spec.rotary == nil else { return [] }
        let key = DerivedCache.Key(feature: self, allowance: allowance, spec: spec, position: model.position, rotation: model.rotation,
                                   scale: model.scale)
        if let hit = DerivedCache.shared.get(key) { return hit }
        var corners: [SIMD3<Double>] = []
        model.forEachModelTriangle { a, b, c in corners += [a, b, c] }
        let made: [Polyline]
        switch feature {
        case .outline:
            made = Self.grown(ModelSections.shadow(corners, above: -.infinity), by: clearance + allowance)
        case let .slice(h):
            made = Self.grown(ModelSections.shadow(corners, above: spec.designZ(height: h)), by: clearance + allowance)
        case let .section(h):
            // As a region: loops the mesh's internal walls split it into are merged.
            made = Clipper.union(ModelFeatures.crossSection(corners, at: spec.designZ(height: h)).loops, fill: .evenOdd)
        case let .floor(h):
            let f = FeaturesCache.shared.features(key, corners: corners, clearance: clearance + allowance)
            made = Self.floorLoops(f, z: spec.designZ(height: h))
        case let .holes(b, d, through, size):
            let f = FeaturesCache.shared.features(key, corners: corners, clearance: clearance)
            made = Self.holes(f, bottom: spec.designZ(height: b), diameter: d * model.scale, through: through, size: size).map {
                let r = d * model.scale / 2 - clearance - allowance
                return Polyline(Curves.circle(center: $0.centre, radius: max(r, 0), tolerance: 0.0005), closed: true)
            }.filter { $0.count >= 8 }
        }
        DerivedCache.shared.set(key, made)
        return made
    }

    /// The level of `f` at design Z `z` (not the model's top face), within its level tolerance.
    static func level(_ f: ModelFeatures, z: Double) -> ModelFeatures.Level? {
        f.levels.first { !$0.isTop && abs($0.z - z) <= f.settings.levelTolerance + 1e-6 }
    }

    /// A floor's loops: its level's regions, less those that are one of its round blind holes (drilled instead).
    static func floorLoops(_ f: ModelFeatures, z: Double) -> [Polyline] {
        guard let level = level(f, z: z) else { return [] }
        let holes = f.holes.filter { $0.isHole && !$0.through && abs($0.bottom - level.z) < 1e-6 }
        return level.regions.filter { r in !(r.holes.isEmpty && holes.contains { r.contains($0.centre) }) }.flatMap(\.loops)
    }

    /// The holes of `f` a holes feature stands for: drillable, through or ending at `bottom`, of `diameter` (design mm)
    /// by `size`, to within max(0.01 mm, 0.5%).
    static func holes(_ f: ModelFeatures, bottom: Double, diameter: Double, through: Bool, size: HoleSize) -> [ModelFeatures.Hole] {
        f.holes.filter { h in
            h.isHole && h.through == through && (through || abs(h.bottom - bottom) <= f.settings.levelTolerance + 1e-6)
                && abs(h.diameter(size) - diameter) <= max(0.01, 0.005 * diameter)
        }
    }

    /// A flat model's analysis at `clearance`, shared through `FeaturesCache` with the loops worked out from it.
    static func analysis(of model: DesignShape, clearance: Double) -> ModelFeatures? {
        guard let spec = model.modelSpec, spec.rotary == nil else { return nil }
        var corners: [SIMD3<Double>] = []
        model.forEachModelTriangle { a, b, c in corners += [a, b, c] }
        guard !corners.isEmpty else { return nil }
        let key = DerivedCache.Key(feature: DerivedFeature(model: model.id, feature: .outline), allowance: 0, spec: spec, position: model.position,
                                   rotation: model.rotation, scale: model.scale)
        return FeaturesCache.shared.features(key, corners: corners, clearance: clearance)
    }

    static func grown(_ loops: [Polyline], by d: Double) -> [Polyline] {
        guard !loops.isEmpty else { return [] }
        return d > 0 ? Clipper.offset(loops, delta: d, join: .round, arcTolerance: 0.001) : loops
    }
}

/// A model's analysis (`ModelFeatures`) already worked out, by its placement and the clearance: every floor and hole
/// group of one model shares it, so working them out (and the app's preview) analyses the model once.
final class FeaturesCache: @unchecked Sendable {
    struct Key: Hashable {
        var spec: ModelSpec
        var position: Vec2
        var rotation: Double
        var scale: Double
        var clearance: Double
    }

    static let shared = FeaturesCache()
    private let lock = NSLock()
    private var entries: [Key: ModelFeatures] = [:]

    func features(_ k: DerivedCache.Key, corners: [SIMD3<Double>], clearance: Double) -> ModelFeatures {
        let key = Key(spec: k.spec, position: k.position, rotation: k.rotation, scale: k.scale, clearance: clearance)
        lock.lock()
        if let hit = entries[key] { lock.unlock(); return hit }
        lock.unlock()
        let made = ModelFeatures(corners: corners, settings: FromModelSettings(clearance: clearance))
        lock.lock(); defer { lock.unlock() }
        if entries.count > 16 { entries.removeAll() }
        entries[key] = made
        return made
    }
}

/// Derived loops already worked out, by the model's placement and the feature.
final class DerivedCache: @unchecked Sendable {
    struct Key: Hashable {
        var feature: DerivedFeature
        var allowance: Double
        var spec: ModelSpec
        var position: Vec2
        var rotation: Double
        var scale: Double
    }

    static let shared = DerivedCache()
    private let lock = NSLock()
    private var entries: [Key: [Polyline]] = [:]

    func get(_ k: Key) -> [Polyline]? {
        lock.lock(); defer { lock.unlock() }
        return entries[k]
    }

    func set(_ k: Key, _ v: [Polyline]) {
        lock.lock(); defer { lock.unlock() }
        if entries.count > 128 { entries.removeAll() }
        entries[k] = v
    }
}

public extension Project {
    /// The model a derived shape follows, when it's still in the project as a flat 3D model.
    func sourceModel(of shape: DesignShape) -> DesignShape? {
        guard let id = shape.derived?.model, let m = self.shape(id: id), let spec = m.modelSpec, spec.rotary == nil else { return nil }
        return m
    }

    /// Works every derived shape out again from its model as the model is placed now (#180): its loops, and the sheet
    /// and side it's on. A shape whose model is gone (or no longer a flat model) is left empty, and its toolpaths say
    /// why. Returns whether anything changed. Loading, saving and generating a job all do this first, so a derived
    /// shape's stored loops are never what's cut if they've gone stale.
    @discardableResult
    mutating func refreshDerived() -> Bool {
        guard shapes.contains(where: { $0.derived != nil }) else { return false }
        var changed = false
        var renamedLayers: [String: String] = [:]
        var renamedShapes: [UUID: (old: String, new: String)] = [:]
        let allowance = DerivedFeature.toolpathAllowance(machine)
        for i in shapes.indices {
            guard let feature = shapes[i].derived else { continue }
            var s = shapes[i]
            if let model = sourceModel(of: s) {
                s.kind = .paths(feature.loops(of: model, allowance: allowance))
                s.sheet = model.sheet
                s.side = model.side
                // A name and layer made for a depth follow it when the model changes depth (not ones renamed by hand).
                let (name, layer) = Self.derivedName(feature.feature, model: model, units: displayUnits)
                if s.name != name, Self.isMadeName(s.name, feature.feature, model: model) {
                    renamedShapes[s.id] = (old: String(s.name.dropFirst(model.name.count + 1)), new: String(name.dropFirst(model.name.count + 1)))
                    s.name = name
                }
                if s.layer != layer, s.layer.hasPrefix("From model · "), Self.isMadeLayer(s.layer, feature.feature) {
                    renamedLayers[s.layer] = layer
                    s.layer = layer
                }
            } else {
                s.kind = .paths([])
            }
            s.position = .zero
            s.rotation = 0
            s.scale = 1
            if s != shapes[i] {
                shapes[i] = s
                changed = true
            }
        }
        // Depths that follow the model: the shallowest floor among the toolpath's derived floors and blind holes.
        for i in operations.indices where operations[i].followsModel {
            let depths = shapes(for: operations[i]).compactMap { s -> Double? in
                guard let f = s.derived, f.feature.isFloorOrHoles, let h = f.feature.height,
                      let spec = sourceModel(of: s)?.modelSpec else { return nil }
                if case .holes(_, _, true, _) = f.feature { return nil }
                return -spec.designZ(height: h)
            }
            guard let depth = depths.min(), depth > 0 else { continue }
            switch operations[i].kind {
            case var .pocket(p) where abs(p.depth.cutDepth - depth) > 1e-9:
                p.depth.cutDepth = depth
                operations[i].kind = .pocket(p)
                changed = true
            case var .drill(p) where abs(p.depth - depth) > 1e-9:
                p.depth = depth
                operations[i].kind = .drill(p)
                changed = true
            default: break
            }
        }
        // Toolpaths `deriveFromModel` named for a derived shape ("Pocket floor 0.4724 in down") follow its new name.
        for i in operations.indices {
            for id in operations[i].shapeIDs {
                guard let r = renamedShapes[id] else { continue }
                for verb in ["Pocket ", "Drill ", "Bore "] where operations[i].name == verb + r.old {
                    operations[i].name = verb + r.new
                    changed = true
                }
            }
        }
        // Toolpaths that find their vectors by a layer that was renamed find them on the new name.
        if !renamedLayers.isEmpty {
            for i in operations.indices {
                guard case let .layers(names, size)? = operations[i].vectorSelection else { continue }
                let renamed = names.map { renamedLayers[$0] ?? $0 }
                if renamed != names { operations[i].vectorSelection = .layers(renamed, size: size); changed = true }
            }
        }
        return changed
    }

    /// Whether `name` is one `derivedName` makes for `feature`'s kind (at any depth), rather than one given by hand.
    static func isMadeName(_ name: String, _ feature: DerivedFeature.Feature, model: DesignShape) -> Bool {
        let word: String
        switch feature {
        case .outline: return false
        case .slice: word = "slice"
        case .section: word = "section"
        case .floor: word = "floor"
        case .holes: return name.hasPrefix("\(model.name) holes Ø")
        }
        return name.hasPrefix("\(model.name) \(word) ") && name.hasSuffix(" down")
    }

    /// Whether `layer` is one `derivedName` makes for `feature`'s kind.
    static func isMadeLayer(_ layer: String, _ feature: DerivedFeature.Feature) -> Bool {
        switch feature {
        case .outline: false
        case .slice: layer.hasPrefix("From model · Slice ")
        case .section: layer.hasPrefix("From model · Section ")
        case .floor: layer.hasPrefix("From model · Floor ")
        case .holes: layer.hasPrefix("From model · Holes ")
        }
    }

    /// `refreshDerived()` on a copy.
    func refreshingDerived() -> Project {
        var p = self
        p.refreshDerived()
        return p
    }

    /// The derived shapes `op` cuts whose model is still there but has nothing of the feature any more (a floor or
    /// holes that changed, a slice above the model's top): empty, so the toolpath would cut nothing there.
    func vanishedDerived(for op: CAMOperation) -> [DesignShape] {
        shapes(for: op).filter { s in
            guard s.derived != nil, sourceModel(of: s) != nil, case let .paths(loops) = s.kind else { return false }
            return loops.isEmpty
        }
    }

    /// `shapes` (what `op` cuts) with the through holes another toolpath already drills or bores taken out of a model's
    /// derived outline (#346): a cut-out round the outline would mill each one again, and warn that its loop is too
    /// short for tabs. Only holes an enabled drill on that model's derived through holes cuts all the way through are
    /// taken out; a hole listed but not drilled stays, so the cut-out still cuts it.
    func withoutDrilledHoles(_ shapes: [DesignShape], for op: CAMOperation) -> [DesignShape] {
        drilledHolesLeftOut(shapes, for: op).shapes
    }

    /// `withoutDrilledHoles`, with how many hole loops it left out and the drill toolpaths that cut them, by name: the
    /// cut-out relies on them (#374).
    func drilledHolesLeftOut(_ shapes: [DesignShape], for op: CAMOperation) -> (shapes: [DesignShape], count: Int, drills: [String]) {
        guard case .profile = op.kind, shapes.contains(where: { $0.derived?.feature == .outline }) else { return (shapes, 0, []) }
        // The drilled holes, by model: each hole's centre, the most its outline loop may reach from it, and its drill.
        var drilled: [UUID: [(centre: Vec2, reach: Double, drill: String)]] = [:]
        for other in operations where other.enabled && other.id != op.id {
            guard case let .drill(p) = other.kind else { continue }
            let bottom = p.fromBottom.map { stock.thickness - $0 } ?? p.depth
            guard bottom >= stock.thickness - 1e-6 else { continue }
            for h in self.shapes(for: other) {
                guard let f = h.derived, case let .holes(_, d, true, _) = f.feature, let model = sourceModel(of: h) else { continue }
                // The loop is the hole as the mesh has it, its facets' corners included: up to a little over its size.
                let reach = d * model.scale / 2 * 1.1 + 0.1
                for c in h.polylines() where c.isClosed {
                    let b = c.bounds
                    drilled[f.model, default: []].append(((b.min + b.max) * 0.5, reach, other.name))
                }
            }
        }
        guard !drilled.isEmpty else { return (shapes, 0, []) }
        var count = 0
        var drills: [String] = []
        let out = shapes.map { s in
            guard let f = s.derived, f.feature == .outline, let holes = drilled[f.model], case let .paths(loops) = s.kind else { return s }
            let kept = loops.filter { loop in
                guard let h = holes.first(where: { h in loop.isClosed && loop.contains(h.centre) && loop.points.allSatisfy { $0.distance(to: h.centre) <= h.reach } }) else {
                    return true
                }
                count += 1
                if !drills.contains(h.drill) { drills.append(h.drill) }
                return false
            }
            guard kept.count < loops.count else { return s }
            var t = s
            t.kind = .paths(kept)
            return t
        }
        return (out, count, drills)
    }

    /// The flat 3D models whose derived shapes `op` cuts, and the derived shapes whose model is missing.
    func derivedSources(for op: CAMOperation) -> (models: [DesignShape], orphans: [DesignShape]) {
        var models: [DesignShape] = [], orphans: [DesignShape] = []
        var seen = Set<UUID>()
        for s in shapes(for: op) where s.derived != nil {
            if let m = sourceModel(of: s) {
                if seen.insert(m.id).inserted { models.append(m) }
            } else {
                orphans.append(s)
            }
        }
        return (models, orphans)
    }
}

/// What to make from a model (`Project.deriveFromModel`): its outline (and a cut-out round it), slices at depths, its
/// flat floors (a pocket each) and its round holes (a drill for each size and depth).
/// Whose controls advice about making shapes from a 3D model names (#180): `nativecam-cli from-model`'s flags, or the
/// 2.5D from 3D Model… dialog's pickers and buttons.
public enum FromModelAdvice: Hashable, Sendable {
    case commandLine
    case dialog
}

public struct DeriveRequest: Hashable, Sendable {
    public var outline: Bool
    /// Depths below the material top to slice at, mm (positive).
    public var sliceDepths: [Double]
    /// Also the true cross-section at each slice depth, as a reference vector.
    public var sections: Bool
    /// Every flat floor below the model's top, as a shape (and a Pocket toolpath to its depth).
    public var floors: Bool
    /// Every round hole straight along Z, as shapes by size and depth (and a Drill toolpath for each).
    public var holes: Bool
    /// The diameter holes are cut to (owner's Q2: inscribed unless the job says otherwise).
    public var holeSize: DerivedFeature.HoleSize
    public var clearance: Double
    /// Make the toolpaths too, not only the vectors.
    public var toolpaths: Bool
    /// The bit for the outline, floors and holes it can bore or plunge.
    public var tool: Tool
    /// A drill for holes it fits (0.95 to 1 × the hole), plunged.
    public var drillTool: Tool?
    /// Whose controls the warnings' advice names: the command line's flags, or the app dialog's pickers.
    public var advice: FromModelAdvice = .commandLine

    public init(outline: Bool = true, sliceDepths: [Double] = [], sections: Bool = false, floors: Bool = false, holes: Bool = false,
                holeSize: DerivedFeature.HoleSize = .inscribed, clearance: Double = FromModelSettings().clearance,
                toolpaths: Bool = true, tool: Tool, drillTool: Tool? = nil) {
        self.outline = outline
        self.sliceDepths = sliceDepths
        self.sections = sections
        self.floors = floors
        self.holes = holes
        self.holeSize = holeSize
        self.clearance = clearance
        self.toolpaths = toolpaths
        self.tool = tool
        self.drillTool = drillTool
    }
}

/// What `Project.deriveFromModel` did.
public struct DeriveResult: Sendable {
    /// Derived shapes made, and those already there for the same feature (kept, with their IDs and toolpaths).
    public var added: [UUID] = []
    public var kept: [UUID] = []
    /// Toolpaths made.
    public var operations: [UUID] = []
    /// Slices (and sections) the model's change of depth had carried away from where they were made, moved back to it
    /// with their IDs and toolpaths, rather than a second one added beside them.
    public var moved: [UUID] = []
    /// The model's other derived shapes whose clearance changed to the one asked for: a model's shapes keep one.
    public var reclearanced: [UUID] = []
    /// What it left uncut or can't vouch for (holes no bit fits or that aren't drillable, floors not quite flat, faces
    /// that face down), in the project's units.
    public var warnings: [String] = []
    /// Things to know that aren't problems (square inside corners keep the bit's radius).
    public var notes: [String] = []
}

/// How a Drill toolpath cuts holes of one size (`DeriveRequest`, owner's Q4).
public enum DerivedHoleCut: Equatable, Sendable {
    /// Plunged with this bit: 0.95 to 1 × the hole.
    case plunge(Tool)
    /// Bored on a helix with this bit, at least 1.05 × smaller than the hole.
    case helix(Tool)
    /// No bit fits: listed, not cut.
    case skip

    /// The cut for a hole `diameter` mm across (as cut, the clearance taken off), with `tool` and perhaps a `drill`: a
    /// drill that fits is plunged; else the bit bores it if it's small enough, or plunges it if it fits; else none.
    public static func choose(diameter d: Double, tool: Tool, drill: Tool?) -> DerivedHoleCut {
        func fits(_ t: Tool) -> Bool { t.diameter <= d + 1e-9 && t.diameter >= 0.95 * d }
        if let drill, fits(drill) { return .plunge(drill) }
        if tool.diameter * HelixBore.plungeRatio <= d + 1e-9 { return .helix(tool) }
        if fits(tool) { return .plunge(tool) }
        return .skip
    }
}

public extension Project {
    /// The name and layer of a derived shape.
    static func derivedName(_ feature: DerivedFeature.Feature, model: DesignShape, units u: LengthUnit) -> (name: String, layer: String) {
        guard let spec = model.modelSpec, let h = feature.height else { return ("\(model.name) outline", "From model · Outline") }
        let depth = "\(u.format(-spec.designZ(height: h))) \(u.symbol)"
        switch feature {
        case .section: return ("\(model.name) section \(depth) down", "From model · Section \(depth)")
        case .floor: return ("\(model.name) floor \(depth) down", "From model · Floor \(depth)")
        case let .holes(_, d, through, size):
            let size = "Ø\(u.format(d * model.scale)) \(u.symbol)\(size == .vertex ? " (vertex)" : "")"
            let deep = through ? "through" : "× \(depth)"
            return ("\(model.name) holes \(size) \(deep)", "From model · Holes \(size) \(deep)")
        default: return ("\(model.name) slice \(depth) down", "From model · Slice \(depth)")
        }
    }

    /// Makes shapes that follow a flat 3D model's features (#180), and the toolpaths that go with them: the outline,
    /// with an outside profile through the material round it; slices at depths below the material top (with the true
    /// cross-section beside each, if asked); each flat floor below its top, with a Pocket to that floor's depth; and its
    /// round holes by size and depth, each group with a Drill (plunged or bored, or listed when no bit fits). Pockets
    /// and blind holes follow the model's depth (`followsModel`). A feature already derived from the model is kept, ID
    /// and toolpaths and all, so running it again after the model changes adds only what's new. New toolpaths go before
    /// the cut-out, shallowest first. Doesn't rebind other toolpaths.
    @discardableResult
    mutating func deriveFromModel(_ modelID: UUID, _ request: DeriveRequest) -> DeriveResult {
        var result = DeriveResult()
        guard let model = shape(id: modelID), let spec = model.modelSpec, spec.rotary == nil,
              let found = DerivedFeature.analysis(of: model, clearance: request.clearance) else { return result }
        let u = displayUnits
        func len(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        var features: [DerivedFeature.Feature] = request.outline ? [.outline] : []
        for d in request.sliceDepths {
            let h = spec.height(designZ: -d)
            features.append(.slice(height: h))
            if request.sections { features.append(.section(height: h)) }
        }
        if request.floors {
            for level in found.levels where !level.isTop {
                features.append(.floor(height: spec.height(designZ: level.z)))
            }
        }
        if request.holes {
            var groups: [(bottom: Double, d: Double, through: Bool)] = []
            for h in found.holes where h.isHole {
                let d = h.diameter(request.holeSize)
                if !groups.contains(where: { $0.through == h.through && abs($0.bottom - h.bottom) <= found.settings.levelTolerance
                    && abs($0.d - d) <= max(0.01, 0.005 * d) }) {
                    groups.append((h.through ? found.bottom : h.bottom, d, h.through))
                }
            }
            for g in groups {
                features.append(.holes(bottom: spec.height(designZ: g.bottom), diameter: g.d / model.scale, through: g.through,
                                       size: request.holeSize))
            }
        }
        func isSection(_ f: DerivedFeature.Feature) -> Bool { if case .section = f { true } else { false } }
        func isSliceLike(_ f: DerivedFeature.Feature) -> Bool {
            switch f {
            case .slice, .section: true
            default: false
            }
        }
        // A slice (or section) the model's change of depth carried away from where it was made is moved back when it's asked
        // for at that depth again, keeping its ID and toolpaths, rather than a second one added beside it. A slice still
        // where it was made never moves: asking for another depth adds a slice. Floors and holes are found from the model,
        // not asked for by depth, so they never move.
        func madeAt(_ f: DerivedFeature.Feature) -> Double? { isSliceLike(f) ? f.height.map { -spec.designZ(height: $0) } : nil }
        for feature in features where isSliceLike(feature) {
            guard let depth = madeAt(feature) else { continue }
            guard !shapes.contains(where: { $0.derived?.model == modelID && $0.derived.map { $0.feature.matches(feature) } == true }) else { continue }
            guard let i = shapes.firstIndex(where: { s in
                guard s.derived?.model == modelID, let f = s.derived, isSliceLike(f.feature), let was = f.madeAt, let now = madeAt(f.feature),
                      isSection(f.feature) == isSection(feature) else { return false }
                return abs(was - depth) < 1e-6 && abs(now - was) > 1e-6
            }) else { continue }
            shapes[i].derived?.feature = feature
            result.moved.append(shapes[i].id)
        }
        var outlineID: UUID?
        var newShapes: [UUID] = []
        for feature in features {
            var clearance = request.clearance
            if isSection(feature) { clearance = 0 }
            if let i = shapes.firstIndex(where: { $0.derived?.model == modelID && $0.derived.map { $0.feature.matches(feature) } == true }) {
                shapes[i].derived?.clearance = clearance
                if !result.moved.contains(shapes[i].id) { result.kept.append(shapes[i].id) }
                if case .outline = feature { outlineID = shapes[i].id }
                continue
            }
            let (name, layer) = Self.derivedName(feature, model: model, units: u)
            var s = DesignShape(name: name, kind: .paths([]), position: .zero, layer: layer)
            s.derived = DerivedFeature(model: modelID, feature: feature, clearance: clearance, madeAt: madeAt(feature))
            shapes.append(s)
            newShapes.append(s.id)
            if case .outline = feature { outlineID = s.id }
        }
        // One clearance for all the model's shapes: a slice kept at the old one beside an outline at the new one would
        // leave their toolpaths disagreeing about where the part is.
        for i in shapes.indices where shapes[i].derived?.model == modelID {
            guard let f = shapes[i].derived, !isSection(f.feature), abs(f.clearance - request.clearance) > 1e-12 else { continue }
            shapes[i].derived?.clearance = request.clearance
            if !newShapes.contains(shapes[i].id) && !result.kept.contains(shapes[i].id) && !result.moved.contains(shapes[i].id) {
                result.reclearanced.append(shapes[i].id)
            }
        }
        refreshDerived()
        // A floor that's all round holes (a blind hole's own floor) has nothing to pocket: it's drilled instead.
        shapes.removeAll { s in
            guard newShapes.contains(s.id), case .floor = s.derived?.feature, case let .paths(loops) = s.kind else { return false }
            return loops.isEmpty
        }
        result.added = newShapes.filter { id in shapes.contains { $0.id == id } }

        // Notes on what the job leaves.
        let allowance = DerivedFeature.toolpathAllowance(machine)
        for id in result.added + result.kept {
            guard let s = shape(id: id), case let .floor(h) = s.derived?.feature,
                  let level = DerivedFeature.level(found, z: spec.designZ(height: h)), level.proud > 0.001 else { continue }
            result.warnings.append("“\(s.name)” isn't quite flat: up to \(len(level.proud)) is left standing on it.")
        }
        if request.holes {
            let pocketed = request.floors ? "; its floor is pocketed instead" : "; pocket its floor instead"
            for h in found.holes where !h.isHole {
                let at = "(\(u.format(h.centre.x)), \(u.format(h.centre.y)))"
                let instead = h.through ? "" : pocketed
                let why = switch h.verdict {
                case let .tooFewSides(n): "it has \(n) sides\(instead)"
                case .notRound: "it isn't round\(instead)"
                case .notVertical: "it isn't straight along Z"
                case .hole: ""
                }
                result.warnings.append("Not drilled: the opening at \(at), about Ø\(len(h.vertexDiameter)): \(why).")
            }
        }
        if request.floors {
            if found.downFacing.count > 0 {
                result.warnings.append("\(found.downFacing.count) flat area\(found.downFacing.count == 1 ? " faces" : "s face") down: not cut (the part"
                                       + " would need turning over).")
            }
            if found.nearlyFlat.count > 0 {
                result.warnings.append("\(found.nearlyFlat.count) nearly flat face\(found.nearlyFlat.count == 1 ? " isn't" : "s aren't")"
                                       + " a floor (tilted under \(String(format: "%g", found.settings.flatAngle))°): left standing.")
            }
        }

        guard request.toolpaths else { return result }
        var made: [CAMOperation] = []
        let ordered = (result.added + result.kept).compactMap { shape(id: $0) }.filter { s in
            s.derived?.feature.isFloorOrHoles == true && !operations.contains { $0.shapeIDs.contains(s.id) }
        }.sorted { a, b in
            let ka = a.derived!.feature, kb = b.derived!.feature
            if case .holes = ka, case .floor = kb { return false }
            if case .floor = ka, case .holes = kb { return true }
            return (ka.height ?? 0) > (kb.height ?? 0)
        }
        let through = 0.02.inch
        var cornerNote = false
        for s in ordered {
            guard let f = s.derived, let h = f.feature.height else { continue }
            let depth = -spec.designZ(height: h)
            switch f.feature {
            case .floor:
                let loops = s.polylines()
                let inside = Clipper.offset(loops, delta: -request.tool.radius, join: .round, arcTolerance: 0.005)
                // Too narrow for the bit anywhere: no pocket (it would cut nothing), said once.
                if inside.reduce(0, { $0 + $1.signedArea }) < 1e-6 {
                    result.warnings.append("Not pocketed: “\(s.name)” is too narrow for T\(request.tool.number) (\(len(request.tool.diameter)))."
                                           + (request.advice == .dialog ? " Choose a smaller Bit, or pocket it with one by hand."
                                                 : " Choose a smaller bit (--bit), or pocket it with one by hand."))
                    continue
                }
                made.append(CAMOperation(name: "Pocket \(s.name.replacingOccurrences(of: model.name + " ", with: ""))",
                                         kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: depth, followsModel: true))),
                                         shapeIDs: [s.id], tool: request.tool))
                cornerNote = true
                if loops.filter({ $0.signedArea > 0 }).count > inside.filter({ $0.signedArea > 0 }).count {
                    result.warnings.append("Parts of “\(s.name)” are too narrow for T\(request.tool.number) (\(len(request.tool.diameter))):"
                                           + " they're left uncut.")
                }
            case let .holes(bottom, d, isThrough, size):
                let count = s.polylines().count
                let cutD = d * model.scale - 2 * (f.clearance + allowance)
                let label = s.name.replacingOccurrences(of: model.name + " ", with: "")
                let params = isThrough
                    ? DrillParams(depth: stock.thickness + through, fromBottom: -through)
                    : DrillParams(depth: depth, followsModel: true)
                let cut = DerivedHoleCut.choose(diameter: cutD, tool: request.tool, drill: request.drillTool)
                // At the vertex size a hole is cut round the facets' corners: past the inscribed circle by half their
                // difference, less the clearance, and the gouge check allows for what a move can stray between its samples
                // on top. Past what it allows, `post` would refuse the toolpath: there's none.
                if size == .vertex {
                    let bit: Tool? = switch cut { case let .plunge(t), let .helix(t): t; case .skip: nil }
                    let holes = DerivedFeature.holes(found, bottom: spec.designZ(height: bottom), diameter: d * model.scale, through: isThrough,
                                                     size: .vertex)
                    let into = (holes.map { ($0.vertexDiameter - $0.inscribedDiameter) / 2 }.max() ?? 0) - (f.clearance + allowance)
                        + (bit.map { DerivedModelCheck.between($0) } ?? 0)
                    if bit != nil, into > DerivedModelCheck.errorTolerance {
                        let fine = { (mm: Double) in "\(u.format(mm, decimals: u == .inch ? 5 : 3)) \(u.symbol)" }
                        result.warnings.append("Not drilled: \(count == 1 ? "1 hole" : "\(count) holes") \(label.replacingOccurrences(of: "holes ", with: "")):"
                                               + " at the vertex size the facets are coarse enough that the cut goes up to \(fine(into)) into"
                                               + " them, more than the \(fine(DerivedModelCheck.errorTolerance)) the gouge check allows. Use"
                                               + " --hole-size inscribed.")
                        continue
                    }
                }
                switch cut {
                case let .plunge(t):
                    made.append(CAMOperation(name: "Drill \(label)", kind: .drill(params), shapeIDs: [s.id], tool: t))
                case let .helix(t):
                    var p = params
                    p.helix = HelixBore()
                    made.append(CAMOperation(name: "Bore \(label)", kind: .drill(p), shapeIDs: [s.id], tool: t))
                case .skip:
                    let bits = ([request.tool] + (request.drillTool.map { [$0] } ?? [])).map { "T\($0.number) \(len($0.diameter))" }
                    result.warnings.append("Not drilled: \(count == 1 ? "1 hole" : "\(count) holes") \(label.replacingOccurrences(of: "holes ", with: "")):"
                                           + " no bit fits a \(len(cutD)) hole (\(bits.joined(separator: ", "))). "
                                           + (request.advice == .dialog ? "Choose a smaller Drill, adding one to the tool library if there's none."
                                                                        : "Add a smaller bit (--drill-bit)."))
                }
            default: break
            }
        }
        if cornerNote {
            result.notes.append("Pockets keep the bit's radius (\(len(request.tool.radius))) in inside corners: square corners in the model"
                                + " are left round (corner reliefs are off).")
        }
        if let id = outlineID, request.outline, !operations.contains(where: { $0.shapeIDs.contains(id) }) {
            made.append(CAMOperation(name: "Cut out \(model.name)",
                                     kind: .profile(ProfileParams(side: .outside, direction: .climb,
                                                                  depth: DepthSettings(cutDepth: stock.thickness + through, fromBottom: -through),
                                                                  tabs: TabSettings(enabled: true))),
                                     shapeIDs: [id], tool: request.tool))
        }
        // Before the model's cut-out, if it's already there, so the part is still held while they're cut: found whether or
        // not this run asks for the outline again (#345), and then before anything else that frees their part.
        let existingOutline = outlineID ?? shapes.first { $0.derived?.model == modelID && $0.derived?.feature == .outline }?.id
        let at = existingOutline.flatMap { id in operations.firstIndex { $0.shapeIDs.contains(id) } } ?? operations.count
        // A cut-out in a group (the "From <model>" group the app makes) takes them into it, just before it: left out of
        // it, they'd be moved after the whole group, cut-out and all, to keep its members together.
        if at < operations.count, let g = operations[at].groupID {
            for i in made.indices { made[i].groupID = g }
        }
        operations.insert(contentsOf: made, at: at)
        placeBeforeFreeingCuts(made.map(\.id))
        result.operations = made.map(\.id)
        return result
    }
}

/// A toolpath whose depth follows a 3D model (`followsModel`) that was set to another depth and put back (#180).
public struct DepthPutBack: Hashable, Sendable {
    public var name: String
    /// The depth it was set to, and the model's, mm below the material top.
    public var was: Double
    public var now: Double
    /// The model changed depth (its derived shapes were renamed for the new depth), rather than the depth being set by hand.
    public var modelMoved: Bool = false
    /// With `modelMoved`, `was` was set by hand rather than where the model had it: the shape's old name doesn't carry it.
    public var handSet: Bool = false
    /// It drills holes, so it's the holes' bottom that moved, not a floor.
    public var holes: Bool = false

    /// The followsModel toolpaths whose depth differs between `old` and `new` (the same project, refreshed).
    static func changes(from old: Project, to new: Project) -> [DepthPutBack] {
        func depth(_ op: CAMOperation) -> Double? {
            switch op.kind {
            case let .pocket(p): p.depth.cutDepth
            case let .drill(p): p.depth
            default: nil
            }
        }
        return new.operations.compactMap { op in
            guard op.followsModel, let now = depth(op), let before = old.operations.first(where: { $0.id == op.id }),
                  let was = depth(before), abs(was - now) > 1e-6 else { return nil }
            let renamed = op.shapeIDs.compactMap { id in old.shape(id: id).flatMap { $0.name != new.shape(id: id)?.name ? $0.name : nil } }
            // The old name says the depth the model had then ("… floor 0.5512 in down", "… holes Ø… × 0.5512 in"): a
            // depth it doesn't carry was set by hand.
            let u = old.displayUnits, then = "\(u.format(was)) \(u.symbol)"
            let handSet = !renamed.isEmpty && !renamed.contains { $0.hasSuffix(" \(then) down") || $0.hasSuffix("× \(then)") }
            var isDrill = false
            if case .drill = op.kind { isDrill = true }
            return DepthPutBack(name: op.name, was: was, now: now, modelMoved: !renamed.isEmpty, handSet: handSet, holes: isDrill)
        }
    }
}

public extension Project {
    /// Places a flat 3D model at its true size (#180): scale 1, carved to its own height from the material top, as
    /// `import --true-size` places one. Its derived shapes follow on the next refresh.
    mutating func placeAtTrueSize(_ id: UUID) {
        guard let i = shapes.firstIndex(where: { $0.id == id }), case var .model(spec) = shapes[i].kind, spec.rotary == nil else { return }
        spec.depth = max(1e-3, spec.naturalSize.z)
        spec.topOffset = 0
        shapes[i].kind = .model(spec)
        shapes[i].scale = 1
        refreshDerived()
    }

    /// What a derived shape follows, for the inspector: "Floor 12.700 mm down of “Apron”", or nil for an ordinary shape.
    func derivedSummary(of shape: DesignShape) -> String? {
        guard let f = shape.derived else { return nil }
        guard let model = sourceModel(of: shape), let spec = model.modelSpec else {
            return "Made from a 3D model that's no longer in the job (or no longer flat): it's empty."
        }
        let u = displayUnits
        func len(_ mm: Double) -> String { "\(u.format(mm + 0)) \(u.symbol)" }
        let depth = f.feature.height.map { len(-spec.designZ(height: $0)) } ?? ""
        let what: String = switch f.feature {
        case .outline: "The outline"
        case .slice: "The slice \(depth) down"
        case .section: "The cross-section \(depth) down (for reference)"
        case .floor: "The floor \(depth) down"
        case let .holes(_, d, through, size):
            "The \(size.rawValue)-size holes Ø\(len(d * model.scale))\(through ? ", through" : " × \(depth)")"
        }
        let clear = f.clearance > 0 ? ", kept \(len(f.clearance)) clear of it" : ""
        return "\(what) of “\(model.name)”\(clear). It's worked out from the model, so it follows it: move or resize the model, not this."
    }
}

public extension Project {
    /// `deriveFromModel`, with the toolpaths it makes in one toolpath group named for the model, as the app's
    /// 2.5D from 3D Model… makes them (#180).
    @discardableResult
    mutating func deriveFromModelGrouped(_ modelID: UUID, _ request: DeriveRequest) -> DeriveResult {
        let result = deriveFromModel(modelID, request)
        // Run again, they've joined the group their cut-out is in.
        let joined = result.operations.contains { id in operations.first { $0.id == id }?.groupID != nil }
        if !joined, result.operations.count > 1, let name = shape(id: modelID)?.name {
            _ = groupOperations(Set(result.operations), name: "From \(name)")
        }
        return result
    }
}

public extension Project {
    /// The flat 3D model 2.5D from 3D Model… works on (#180): the first selected shape that's one (or that a selected
    /// derived shape follows), else the job's only flat model; nil when there's none, several and none selected, or the
    /// only model is on a rotary blank.
    func fromModelTarget(selected: [UUID]) -> UUID? {
        let flat = shapes.filter { $0.modelSpec.map { $0.rotary == nil } ?? false }
        for id in selected {
            guard let s = shape(id: id) else { continue }
            if flat.contains(where: { $0.id == s.id }) { return s.id }
            if let m = sourceModel(of: s) { return m.id }
        }
        return flat.count == 1 ? flat[0].id : nil
    }
}

public extension Project {
    /// Whether `op` cuts a blind floor or holes made from a 3D model, whose depth it can follow (`followsModel`).
    func cutsDerivedFloorsOrHoles(_ op: CAMOperation) -> Bool {
        shapes(for: op).contains { s in
            guard let f = s.derived?.feature, f.isFloorOrHoles else { return false }
            if case .holes(_, _, true, _) = f { return false }
            return sourceModel(of: s) != nil
        }
    }
}
