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

        /// Its height, mm above the model's lowest point, in its own frame; nil for the outline.
        public var height: Double? {
            switch self {
            case .outline: nil
            case let .slice(h), let .section(h): h
            }
        }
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
        }
        DerivedCache.shared.set(key, made)
        return made
    }

    static func grown(_ loops: [Polyline], by d: Double) -> [Polyline] {
        guard !loops.isEmpty else { return [] }
        return d > 0 ? Clipper.offset(loops, delta: d, join: .round, arcTolerance: 0.001) : loops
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
                if s.name != name, Self.isMadeName(s.name, feature.feature, model: model) { s.name = name }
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
        }
        return name.hasPrefix("\(model.name) \(word) ") && name.hasSuffix(" down")
    }

    /// Whether `layer` is one `derivedName` makes for `feature`'s kind.
    static func isMadeLayer(_ layer: String, _ feature: DerivedFeature.Feature) -> Bool {
        switch feature {
        case .outline: false
        case .slice: layer.hasPrefix("From model · Slice ")
        case .section: layer.hasPrefix("From model · Section ")
        }
    }

    /// `refreshDerived()` on a copy.
    func refreshingDerived() -> Project {
        var p = self
        p.refreshDerived()
        return p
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

/// What to make from a model (`Project.deriveFromModel`): its outline (and a cut-out round it), and slices at depths.
public struct DeriveRequest: Sendable {
    public var outline: Bool
    /// Depths below the material top to slice at, mm (positive).
    public var sliceDepths: [Double]
    /// Also the true cross-section at each slice depth, as a reference vector.
    public var sections: Bool
    public var clearance: Double
    /// Make the toolpaths too (an outside profile round the outline), not only the vectors.
    public var toolpaths: Bool
    /// The bit for the toolpaths.
    public var tool: Tool

    public init(outline: Bool = true, sliceDepths: [Double] = [], sections: Bool = false,
                clearance: Double = FromModelSettings().clearance, toolpaths: Bool = true, tool: Tool) {
        self.outline = outline
        self.sliceDepths = sliceDepths
        self.sections = sections
        self.clearance = clearance
        self.toolpaths = toolpaths
        self.tool = tool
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
}

public extension Project {
    /// The name and layer of a derived shape.
    static func derivedName(_ feature: DerivedFeature.Feature, model: DesignShape, units u: LengthUnit) -> (name: String, layer: String) {
        guard let spec = model.modelSpec, let h = feature.height else { return ("\(model.name) outline", "From model · Outline") }
        let depth = "\(u.format(-spec.designZ(height: h) + 0)) \(u.symbol)"
        switch feature {
        case .section: return ("\(model.name) section \(depth) down", "From model · Section \(depth)")
        default: return ("\(model.name) slice \(depth) down", "From model · Slice \(depth)")
        }
    }

    /// Makes shapes that follow a flat 3D model's features (#180), and the toolpaths that go with them: the outline,
    /// with an outside profile through the material round it, and slices at depths below the material top (with the
    /// true cross-section beside each, if asked). A feature already derived from the model is kept, ID and toolpaths and
    /// all, so running it again after the model changes adds only what's new. Doesn't rebind other toolpaths.
    @discardableResult
    mutating func deriveFromModel(_ modelID: UUID, _ request: DeriveRequest) -> DeriveResult {
        var result = DeriveResult()
        guard let model = shape(id: modelID), let spec = model.modelSpec, spec.rotary == nil else { return result }
        var features: [DerivedFeature.Feature] = request.outline ? [.outline] : []
        for d in request.sliceDepths {
            let h = spec.height(designZ: -d)
            features.append(.slice(height: h))
            if request.sections { features.append(.section(height: h)) }
        }
        func same(_ f: DerivedFeature.Feature, _ g: DerivedFeature.Feature) -> Bool {
            switch (f, g) {
            case (.outline, .outline): true
            case let (.slice(a), .slice(b)), let (.section(a), .section(b)): abs(a - b) < 1e-6
            default: false
            }
        }
        func isSection(_ f: DerivedFeature.Feature) -> Bool { if case .section = f { true } else { false } }
        // A slice (or section) the model's change of depth carried away from where it was made is moved back when it's asked
        // for at that depth again, keeping its ID and toolpaths, rather than a second one added beside it. A slice still
        // where it was made never moves: asking for another depth adds a slice.
        func madeAt(_ f: DerivedFeature.Feature) -> Double? { f.height.map { -spec.designZ(height: $0) } }
        for feature in features {
            guard feature.height != nil, let depth = madeAt(feature) else { continue }
            guard !shapes.contains(where: { $0.derived?.model == modelID && $0.derived.map { same($0.feature, feature) } == true }) else { continue }
            guard let i = shapes.firstIndex(where: { s in
                guard s.derived?.model == modelID, let f = s.derived, let was = f.madeAt, let now = madeAt(f.feature),
                      isSection(f.feature) == isSection(feature), f.feature.height != nil else { return false }
                return abs(was - depth) < 1e-6 && abs(now - was) > 1e-6
            }) else { continue }
            shapes[i].derived?.feature = feature
            result.moved.append(shapes[i].id)
        }
        var outlineID: UUID?
        for feature in features {
            var clearance = request.clearance
            if isSection(feature) { clearance = 0 }
            if let i = shapes.firstIndex(where: { $0.derived?.model == modelID && $0.derived.map { same($0.feature, feature) } == true }) {
                shapes[i].derived?.clearance = clearance
                if !result.moved.contains(shapes[i].id) { result.kept.append(shapes[i].id) }
                if case .outline = feature { outlineID = shapes[i].id }
                continue
            }
            let (name, layer) = Self.derivedName(feature, model: model, units: displayUnits)
            var s = DesignShape(name: name, kind: .paths([]), position: .zero, layer: layer)
            s.derived = DerivedFeature(model: modelID, feature: feature, clearance: clearance, madeAt: madeAt(feature))
            shapes.append(s)
            result.added.append(s.id)
            if case .outline = feature { outlineID = s.id }
        }
        // One clearance for all the model's shapes: a slice kept at the old one beside an outline at the new one would
        // leave their toolpaths disagreeing about where the part is.
        for i in shapes.indices where shapes[i].derived?.model == modelID {
            guard let f = shapes[i].derived, !isSection(f.feature), abs(f.clearance - request.clearance) > 1e-12 else { continue }
            shapes[i].derived?.clearance = request.clearance
            if !result.added.contains(shapes[i].id) && !result.kept.contains(shapes[i].id) && !result.moved.contains(shapes[i].id) {
                result.reclearanced.append(shapes[i].id)
            }
        }
        refreshDerived()
        if request.toolpaths, let id = outlineID, !operations.contains(where: { $0.shapeIDs.contains(id) }) {
            let through = 0.02.inch
            let op = CAMOperation(name: "Cut out \(model.name)",
                                  kind: .profile(ProfileParams(side: .outside, direction: .climb,
                                                               depth: DepthSettings(cutDepth: stock.thickness + through, fromBottom: -through),
                                                               tabs: TabSettings(enabled: true))),
                                  shapeIDs: [id], tool: request.tool)
            operations.append(op)
            result.operations.append(op.id)
        }
        return result
    }
}
