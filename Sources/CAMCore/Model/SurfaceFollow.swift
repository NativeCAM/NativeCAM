import Foundation

/// Toolpaths whose depth follows a 3D model's surface (#91, #170): flutes, cuts on the line (engraving) and V-carves.
/// Their depths are measured down from where the toolpath's own bit touches the model (the exact drop-cutter,
/// `ModelSurface`), on a flat job or wrapped round a rotary blank. Every check, sheet and inspector that treats them
/// differently reads `CAMOperation.surfaceModel`, so a new kind that follows a model is picked up everywhere.
///
/// Not to be confused with #180's `followsModel` (`DepthSettings.followsModel`), a pocket's or drill's *flat* depth taken
/// from a model's floor.
public enum SurfaceFollow {
    /// Cuts on the line and V-carves that follow a model are format 39: an older build would drop the model and cut them
    /// from the material top, in the air over a finished model or deep into it. Flutes stay format 25
    /// (`FlutingParams.followsModelFormat`).
    public static let formatVersion = 39

    /// What a cut on the line or a V-carve's depth is measured from (the inspector's Follow picker).
    public enum Follow: String, CaseIterable, Identifiable, Sendable {
        case materialTop, model
        public var id: String { rawValue }
        public var label: String { self == .model ? "3D model" : "Material top" }
    }

    /// The shape `id` in `shapes` if it's a 3D model that can be followed (not a keep-out).
    public static func model(_ id: UUID, in shapes: [DesignShape]) -> DesignShape? {
        shapes.first { $0.id == id && $0.modelSpec != nil && !$0.isKeepOut }
    }
}

/// The 3D model `kind` follows, if any: flutes, cuts on the line and V-carves with `surfaceModelID` set. An inside or
/// outside profile's stray `surfaceModelID` counts too, so it's refused rather than ignored.
func surfaceModelID(followedBy kind: OperationKind) -> UUID? {
    switch kind {
    case let .fluting(p): p.surfaceModelID
    case let .profile(p): p.surfaceModelID
    case let .vcarve(p): p.surfaceModelID
    default: nil
    }
}

public extension OperationKind {
    /// The 3D model whose surface this toolpath's depth follows (`SurfaceFollow`), nil for none.
    var surfaceModel: UUID? { surfaceModelID(followedBy: self) }

    /// The kind the deviation map judges this toolpath as: a cut on the line that follows a 3D model (#170) cuts what a
    /// flute on that model with no ramps at its cut depth cuts, its tip that far below where the bit touches the model,
    /// so it's judged with the same target. Every other kind, itself.
    var judgedAs: OperationKind {
        guard case let .profile(p) = self, p.side == .on, let id = p.surfaceModelID else { return self }
        return .fluting(FlutingParams(depth: p.depth.cutDepth, ramp: .none, passDepth: p.depth.passDepth, surfaceModelID: id))
    }
}

public extension CAMOperation {
    /// The 3D model whose surface this toolpath's depth follows (`SurfaceFollow`), nil for none.
    var surfaceModel: UUID? { kind.surfaceModel }

    /// A cut on the line or a V-carve that follows a 3D model (#170), not flutes (#91), which keep their own rules where
    /// they differ (the uncut-stock slack, the wrapped distortion warning, arc fitting).
    var projectsOntoModel: Bool {
        switch kind {
        case let .profile(p): p.surfaceModelID != nil
        case let .vcarve(p): p.surfaceModelID != nil
        default: false
        }
    }
}
