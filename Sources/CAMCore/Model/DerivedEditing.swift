import Foundation

/// A project that refreshes its derived shapes (#180) in the same write as the edit that needs it (#364): an edit and
/// what it does to the shapes that follow a 3D model (and the depths that follow it) are one change, so one undo step.
/// The app's document holds its project this way. Setting a value refreshes a copy and stores that, once: nothing here
/// sets the value again, so it can't loop.
@propertyWrapper
public struct RefreshingDerived: Hashable, Sendable {
    private var value: Project

    public init(wrappedValue: Project) {
        value = wrappedValue.refreshingDerived()
    }

    public var wrappedValue: Project {
        get { value }
        set { value = newValue.refreshingDerived() }
    }
}

public extension Project {
    /// Why Toolpaths ▸ 2.5D from 3D Model… can't work on this job with `selected` selected (#364), for the menu item's
    /// help; nil when it can (`fromModelTarget(selected:)` finds a model).
    func fromModelUnavailable(selected: [UUID]) -> String? {
        guard fromModelTarget(selected: selected) == nil else { return nil }
        let models = shapes.filter { $0.modelSpec != nil }
        let flat = models.filter { $0.modelSpec?.rotary == nil }
        if models.isEmpty { return "The job has no 3D model: import one first." }
        if flat.isEmpty {
            return "“\(models[0].name)” is on the rotary blank: 2.5D from a 3D model works on flat jobs."
        }
        return "The job has \(flat.count) flat 3D models: select the one to work on."
    }

    /// What 2.5D from 3D Model…'s Create does, in one change (#364): places the model at its true size first when the
    /// dialog's Place at True Size was pressed, then makes the shapes and toolpaths in one group.
    @discardableResult
    mutating func createFromModel(_ modelID: UUID, _ request: DeriveRequest, placeAtTrueSize trueSize: Bool = false) -> DeriveResult {
        if trueSize { placeAtTrueSize(modelID) }
        return deriveFromModelGrouped(modelID, request)
    }

    /// Moves the shapes `ids` by `d` (a canvas drag or an arrow-key nudge), as one change (#364). Shapes derived from a
    /// 3D model aren't moved: they follow the model, so moving the model moves them. A model on a rotary blank only moves
    /// along it. Returns the derived shapes left where they were.
    @discardableResult
    mutating func translate(_ ids: Set<UUID>, by d: Vec2) -> [DesignShape] {
        var held: [DesignShape] = []
        guard d.length > 1e-9 else { return held }
        for i in shapes.indices where ids.contains(shapes[i].id) {
            if shapes[i].derived != nil {
                held.append(shapes[i])
                continue
            }
            let onBlank = stock.rotary != nil && shapes[i].modelSpec?.rotary != nil
            shapes[i].position += onBlank ? Vec2(d.x, 0) : d
        }
        return held
    }

    /// What the canvas says when a drag or nudge leaves derived shapes where they were (#364): nil when none were held.
    /// `moved` is whether anything else in the selection moved.
    static func heldMessage(_ held: [DesignShape], moved: Bool) -> String? {
        guard !held.isEmpty else { return nil }
        let what = held.count == 1 ? "“\(held[0].name)” is derived" : "\(held.count) shapes are derived"
        return moved
            ? "\(what) from the model and stayed put: move the model instead."
            : "\(what) from the model: move the model instead."
    }
}

public extension DesignShape {
    /// The shape as a copy keeps it (duplicate, copy and paste, #364): a shape derived from a 3D model becomes plain
    /// vectors of its loops as they stand, with no link to the model, so it can be moved and edited and no later change
    /// to the model acts on it. Any other shape is itself.
    var asCopy: DesignShape {
        guard derived != nil else { return self }
        var s = self
        s.kind = .paths(polylines())
        s.position = .zero
        s.rotation = 0
        s.scale = 1
        s.derived = nil
        return s
    }
}
