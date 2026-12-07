import Foundation
import simd

/// Everything the Metal viewport draws, in millimetres.
///
/// World space matches CAMCore: X/Y are design coordinates (stock lower-left = 0,0),
/// Z = 0 is the material top and Z = -stockThickness is the material bottom / spoilboard.
/// The app rebuilds this value whenever the project, selection or simulation changes; the renderer
/// diffs `geometryVersion` / `heightField.version` to decide what to re-upload.
struct ViewportScene {
    /// Stock size: x = width, y = height (Y), z = thickness.
    var stockSize: SIMD3<Float> = SIMD3(609.6, 457.2, 19.05)
    /// Machine work area (x, y), drawn as a faint outline on the bed plane with the stock at its origin.
    var machineTravel: SIMD2<Float>? = nil
    /// Grid spacing on the bed plane (mm). 25.4 for inch projects, 10 for mm.
    var gridSpacing: Float = 25.4
    /// The machine's frame is the world turned a quarter turn anticlockwise about Z: a rotary job on an axis along Y
    /// (`RotaryFrame`), whose blank lies along world X but machine Y. The bed, its axes and travel outline are drawn
    /// square to the machine, and the view presets look at the machine as the operator does.
    var turned: Bool = false

    /// Line-list geometry (pairs of vertices) for vectors and toolpaths.
    var lines: [LineVertex] = []
    /// Bumped whenever `lines` changes.
    var geometryVersion: Int = 0

    /// Material-removal simulation result. When non-nil the carved stock is drawn instead of the stock box.
    var heightField: HeightFieldSnapshot? = nil

    /// Set while simulating a rotary job: the height field's layers are its faces, and the blank is drawn turned
    /// round its axis instead of as a flat block.
    var rotary: RotaryBlankView? = nil

    /// Tool drawn at its current simulated position (nil hides it).
    var tool: ToolMarker? = nil

    /// Draw the translucent stock box when no height field is present.
    var showStock: Bool = true

    /// While Compare is on in the simulation (#172): the height field tinted by how far each cell is from the model.
    var deviation: DeviationOverlay? = nil

    /// How many of the job's toolpaths `lines` draws (#394: snapshot mode waits for a frame that shows them).
    var toolpathsDrawn: Int = 0
}

/// What a frame of the 3D view showed of the job (#394): snapshot mode's `window.png` counts as the job's picture only
/// once a frame showing everything the job has (its toolpaths' lines, its model's preview) has been drawn, not the
/// empty stock box a heavy job shows while it's still being generated.
struct ViewportContent: Equatable, Sendable {
    /// Toolpaths whose lines are drawn.
    var toolpaths = 0
    /// A model's preview: on the flat stock (a height field) or on the blank (a radial grid).
    var model = false

    /// What's missing from `self`, a frame drawn, for it to show `expected`; nil when nothing is.
    func missing(_ expected: ViewportContent) -> String? {
        var gaps: [String] = []
        if toolpaths < expected.toolpaths { gaps.append("\(toolpaths) of the job's \(expected.toolpaths) toolpaths") }
        if expected.model && !model { gaps.append("no model") }
        return gaps.isEmpty ? nil : "the 3D view hadn't drawn the job: " + gaps.joined(separator: " and ")
    }
}

/// The content of the last frame the 3D view's GPU finished, and when (#394). Written from Metal's completion handler,
/// read on the main thread by snapshot mode.
final class ViewportDrawLog: @unchecked Sendable {
    static let shared = ViewportDrawLog()
    private let lock = NSLock()
    private var entry: (content: ViewportContent, at: Date)?

    func record(_ content: ViewportContent) {
        lock.lock(); defer { lock.unlock() }
        entry = (content, Date())
    }

    var last: (content: ViewportContent, at: Date)? {
        lock.lock(); defer { lock.unlock() }
        return entry
    }
}

/// The deviation map's target on the height field's own cells, for the shader to colour the stock by band at the play
/// head (`DeviationTarget.packed()`).
struct DeviationOverlay {
    var columns: Int
    var rows: Int
    /// Per cell: the target Z (+infinity where nothing is compared) and the slope's cosine, negative on cells that
    /// only count gouges.
    var target: [SIMD2<Float>]
    /// Bumped whenever `target` changes.
    var version: Int
    /// Half-width of the neutral band, mm; the bands beyond it end at 2× and 4×.
    var tolerance: Float
    /// Cosine of `DeviationMap.steepAngle`: cells steeper than it are striped as estimated.
    var steepCosine: Float
}

struct LineVertex {
    var position: SIMD3<Float>
    var color: SIMD4<Float>

    init(_ position: SIMD3<Float>, _ color: SIMD4<Float>) {
        self.position = position
        self.color = color
    }
}

/// A regular grid of surface heights over the stock.
struct HeightFieldSnapshot {
    var columns: Int
    var rows: Int
    /// Cell size in mm (square cells).
    var cellSize: Float
    /// World XY of the centre of cell (0, 0).
    var origin: SIMD2<Float>
    /// Row-major heights (index = row * columns + column), mm. 0 = uncut top; <= floorZ means cut through.
    var heights: [Float]
    /// Bottom of the material (-thickness).
    var floorZ: Float
    /// Bumped whenever `heights` changes.
    var version: Int
    /// Grids stacked in `heights`, one after another: a rotary job's faces. 1 otherwise.
    var layers: Int = 1
}

/// A radial grid for the viewport: for each station along the blank (columns) and each angle round it (rows, from
/// the seam at −180° to +180°, measured from the top of the blank at A0 toward +Y), the distance from the axis to the
/// surface.
struct RadialSnapshot {
    var columns: Int
    var rows: Int
    /// Spacing of the columns along X, mm.
    var cellSize: Float
    /// X of column 0's centre.
    var originX: Float
    /// Row-major (row × columns + column), mm.
    var radii: [Float]
    /// Bumped whenever `radii` changes.
    var version: Int
}

/// A rotary blank as the simulation draws it. Its faces are the height field's layers, each in its own face's
/// frame (world coordinates as they are with the blank turned to that face's angle); the blank is drawn turned to
/// `angle`, with each face's carving turned with it.
struct RotaryBlankView {
    var square: Bool
    /// Axis to the faces of a square bar, or to the surface of a round blank, mm.
    var radius: Float
    var length: Float
    /// World Y and Z of the rotation axis (it runs along X).
    var axis: SIMD2<Float>
    /// The blank's A angle now, degrees, right-hand rule about +X.
    var angle: Float
    /// Index angle of each height-field layer, degrees.
    var faceAngles: [Float]
    /// What wrapped toolpaths left, all the way round; nil when the job has none. Drawn as a tube in place of the
    /// blank's surface.
    var radial: RadialSnapshot? = nil

    /// Axis to the farthest point of the blank (a square bar's corners).
    var outerRadius: Float { square ? radius * Float(2).squareRoot() : radius }
}

struct ToolMarker {
    /// Tool tip position in world space.
    var tip: SIMD3<Float>
    /// Right-half silhouette: (radius, height above tip) from the tip up to the top of the shank.
    /// Revolve this around the Z axis to draw the tool.
    var silhouette: [SIMD2<Float>]
    var color: SIMD4<Float> = SIMD4(0.85, 0.85, 0.9, 1)
}

/// Camera presets the app's toolbar can request.
enum ViewPreset: String, CaseIterable, Identifiable {
    case top, front, iso
    var id: String { rawValue }
    var label: String { rawValue == "iso" ? "Iso" : rawValue.capitalized }
}
