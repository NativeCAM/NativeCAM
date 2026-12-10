import CAMCore
import SwiftUI

struct OperationInspector: View {
    @Binding var op: CAMOperation
    let project: Project
    let workspace: Workspace
    /// Replaces another toolpath in the project (an inlay's other side, when its shared settings are brought in line).
    var updateOperation: (CAMOperation) -> Void = { _ in }
    @Environment(ToolLibraryStore.self) private var library

    var units: LengthUnit { project.displayUnits }

    var body: some View {
        Form {
            Section(op.kind.label) {
                TextField("Name", text: $op.name)
                Toggle("Include in output", isOn: $op.enabled)
                // A Turned Profile picks its one profile in its own section, which keeps the profile and the shapes together.
                if op.kind.needsShapes, !{ if case .turning = op.kind { true } else { false } }() {
                    VectorRows(op: $op, project: project, selected: workspace.selectedShapeIDs)
                }
            }
            if let blank = project.stock.rotary, blank.isWrapped, op.indexAngles == nil, op.kind.needsShapes, !op.kind.turnsWholeBlank {
                WrapNoteSection(blank: blank, units: units)
            } else if (project.stock.rotary != nil && op.kind.takesIndexAngles) || op.indexAngles != nil {
                IndexAnglesSection(angles: $op.indexAngles, blank: project.stock.rotary)
            }
            ToolSection(tool: $op.tool, units: units, library: library, material: project.stock.material, machine: project.machine,
                        kind: op.kind, loadFeeds: op.kind.takesLoadFeeds ? $op.adjustFeedsForLoad : nil,
                        wrapped: project.stock.rotary?.isWrapped == true, radialLoad: adaptiveLoad, loopFeedLimit: adaptiveLoopLimit,
                        thickness: project.stock.thickness, spindleSpeed: $op.spindleSpeed,
                        automatic: workspace.job?.toolpaths.first { $0.sourceOperationID == op.id && $0.tool == op.tool }?.automaticSpindle)
            parameters
            if op.kind.passDirectionChoices != nil {
                CutDirectionSection(kind: $op.kind, rotary: project.stock.rotary != nil,
                                    time: workspace.job?.toolpaths.first { $0.id == op.id }?.directionTime)
            }
            if project.stock.rotary != nil, let job = workspace.job,
               case let tps = job.toolpaths.filter({ $0.sourceOperationID == op.id }), tps.count > 1 {
                IndexedResultSection(toolpaths: tps, job: job, rapidRate: project.machine.rapidRateForEstimates, units: units)
            } else if let job = workspace.job, case let tps = job.toolpaths.filter({ $0.sourceOperationID == op.id }), tps.count > 1 {
                // A rest-machined pocket: the larger bit's clearing, then this toolpath's own.
                Section("Result") {
                    let rate = project.machine.rapidRateForEstimates
                    let seconds = tps.map { job.estimatedSeconds(toolpath: $0.id) ?? $0.estimatedSeconds(rapidRate: rate) }
                    LabeledContent("Cutting length", value: "\(units.format(tps.reduce(0) { $0 + $1.cuttingLength }, decimals: 1)) \(units.symbol)")
                    LabeledContent("Estimated time", value: formatDuration(seconds.reduce(0, +)))
                    ForEach(Array(tps.enumerated()), id: \.element.id) { i, tp in
                        LabeledContent("   \(tp.tile.map { "Tile \($0 + 1) · " } ?? "")T\(tp.tool.number) \(tp.tool.name)", value: formatDuration(seconds[i]))
                        if let lf = tp.loadFeeds, lf.varies { LoadFeedsRow(feeds: lf, units: units, indent: true) }
                    }
                    if let deepest = tps.compactMap({ $0.cuttingExtents.map { -$0.min.z } }).max() {
                        LabeledContent("Deepest cut", value: "\(units.format(deepest)) \(units.symbol)")
                    }
                }
            } else if let tp = workspace.job?.toolpaths.first(where: { $0.sourceOperationID == op.id }) {
                Section("Result") {
                    LabeledContent("Cutting length", value: "\(units.format(tp.cuttingLength, decimals: 1)) \(units.symbol)")
                    LabeledContent("Estimated time", value: formatDuration(workspace.job?.estimatedSeconds(toolpath: tp.id)
                                                                          ?? tp.estimatedSeconds(rapidRate: project.machine.rapidRateForEstimates)))
                    if let lf = tp.loadFeeds, lf.varies { LoadFeedsRow(feeds: lf, units: units) }
                    if let e = tp.cuttingExtents {
                        LabeledContent("Deepest cut", value: "\(units.format(-e.min.z)) \(units.symbol)")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// An adaptive pocket's or adaptive 3D roughing's settings, when the operation's own bit clears adaptively. (With a
    /// clearance tool, a pocket's own bit cuts offset rings, so its chip isn't thinned.)
    private var adaptiveSettings: AdaptiveSettings? {
        if case let .pocket(p) = op.kind, p.clearanceTool != nil { return nil }
        return op.kind.adaptiveClearing
    }

    /// The adaptive optimal load, which thins the chip.
    private var adaptiveLoad: Double? { adaptiveSettings?.load }

    /// The fastest adaptive clearing's loops can run on this machine, which the recommended feed keeps to.
    private var adaptiveLoopLimit: Double? { adaptiveSettings?.loopFeedLimit(tool: op.tool, machine: project.machine) }

    @ViewBuilder
    private var parameters: some View {
        switch op.kind {
        case let .profile(p):
            let set: (ProfileParams) -> Void = { op.kind = .profile($0) }
            Section("Profile") {
                Picker("Side", selection: Binding(get: { p.side }, set: { var q = p; q.side = $0; set(q) })) {
                    ForEach(CutSide.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Direction", selection: Binding(get: { p.direction }, set: { var q = p; q.direction = $0; set(q) })) {
                    ForEach(CutDirection.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LengthField(title: "Allowance", mm: Binding(get: { p.allowance }, set: { var q = p; q.allowance = $0; set(q) }), units: units,
                            help: "Material left on the wall after this toolpath, finishing pass and all")
                if p.side == .on || p.surfaceModelID != nil {
                    SurfaceFollowRows(model: Binding(get: { p.surfaceModelID }, set: { var q = p; q.surfaceModelID = $0; set(q) }),
                                      models: project.shapes.filter { $0.modelSpec != nil && !$0.isKeepOut }, rotary: project.stock.rotary,
                                      onTheLine: p.side == .on)
                }
            }
            DepthSection(depth: Binding(get: { p.depth }, set: { var q = p; q.depth = $0; set(q) }), tool: op.tool, stock: project.stock, units: units)
            EntrySection(entry: Binding(get: { p.entry }, set: { var q = p; q.entry = $0; set(q) }), units: units)
            LeadsSection(leads: Binding(get: { p.leads }, set: { var q = p; q.leads = $0; set(q) }), side: p.side, tool: op.tool, units: units)
            CornersSection(relief: Binding(get: { p.cornerRelief }, set: { var q = p; q.cornerRelief = $0; set(q) }),
                           available: p.side != .on)
            if p.side != .on {
                FinishPassSection(finish: Binding(get: { p.finishPass }, set: { var q = p; q.finishPass = $0; set(q) }), tool: op.tool,
                                  cutDepth: p.depth.cutDepth, units: units)
            }
            TabsSection(params: Binding(get: { p }, set: { set($0) }), tool: op.tool, stock: project.stock, units: units,
                        shapes: project.shapes(for: op), leftBy: p.tabs.enabled ? HoldingTabs.leftBy(op, in: project) : [])
        case let .pocket(p):
            let set: (PocketParams) -> Void = { op.kind = .pocket($0) }
            Section("Pocket") {
                Picker("Strategy", selection: Binding(get: { p.strategy }, set: { var q = p; q.strategy = $0; set(q) })) {
                    ForEach(PocketStrategy.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if p.strategy == .raster {
                    NumberField(title: "Raster angle", value: Binding(get: { p.rasterAngle }, set: { var q = p; q.rasterAngle = $0; set(q) }), suffix: "°", decimals: 1)
                }
                Picker("Direction", selection: Binding(get: { p.direction }, set: { var q = p; q.direction = $0; set(q) })) {
                    ForEach(CutDirection.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if p.strategy == .adaptive {
                    AdaptiveRows(settings: p.adaptiveSettings, tool: op.tool, machine: project.machine, units: units) { a in
                        var q = p
                        q.adaptive = a
                        set(q)
                    }
                } else {
                    PercentField(title: "Stepover", fraction: Binding(get: { p.stepoverFraction ?? op.tool.cutting.stepoverFraction },
                                                                     set: { var q = p; q.stepoverFraction = $0; set(q) }))
                }
                LengthField(title: "Allowance", mm: Binding(get: { p.allowance }, set: { var q = p; q.allowance = $0; set(q) }), units: units)
            }
            RestMachiningSection(params: Binding(get: { p }, set: { set($0) }), tool: op.tool, units: units,
                                 earlier: p.restsFromEarlier ? RestMachining.pocketReferences(for: op, in: project) : nil,
                                 left: workspace.job?.toolpaths.last { $0.sourceOperationID == op.id }?.restAreas)
            DepthSection(depth: Binding(get: { p.depth }, set: { var q = p; q.depth = $0; set(q) }), tool: op.tool, stock: project.stock, units: units,
                         defaultPassDepth: p.defaultPassDepth(op.tool),
                         passHelp: p.strategy == .adaptive ? "Defaults to the tool's flute length: adaptive cuts the full depth of its flutes at once" : nil,
                         canFollowModel: project.cutsDerivedFloorsOrHoles(op))
            if p.strategy == .adaptive {
                Section("Entry") {
                    Text("Enters each area on a 2° helix, or ramps along it where a helix doesn't fit.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                EntrySection(entry: Binding(get: { p.entry }, set: { var q = p; q.entry = $0; set(q) }), units: units)
            }
            CornersSection(relief: Binding(get: { p.cornerRelief }, set: { var q = p; q.cornerRelief = $0; set(q) }), available: true)
        case let .drill(p):
            let set: (DrillParams) -> Void = { op.kind = .drill($0) }
            Section("Drilling") {
                if project.cutsDerivedFloorsOrHoles(op) || p.followsModel == true {
                    // Holes made from a 3D model (#180): their depth is the model's, set from it.
                    Toggle("Follows the 3D model's depth", isOn: Binding(get: { p.followsModel == true },
                                                                         set: { var q = p; q.followsModel = $0 ? true : nil; set(q) }))
                        .help("The hole depth is the holes' own, worked out from the model each time; turn this off to set another depth")
                }
                MaterialDepthRows(title: "Hole depth",
                                  value: Binding(get: { MaterialDepthValue(depth: p.depth, fromBottom: p.fromBottom) },
                                                 set: { var q = p; q.depth = max(0.01, $0.depth); q.fromBottom = $0.fromBottom; set(q) }),
                                  stock: project.stock, units: units)
                    .disabled(p.followsModel == true)
                Picker("Method", selection: Binding(get: { p.method }, set: { m in
                    var q = p
                    q.helix = m == .plunge ? nil : (p.helix ?? HelixBore())
                    set(q)
                })) {
                    ForEach(DrillMethod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LengthField(title: "Peck depth", mm: Binding(get: { p.peckDepth }, set: { var q = p; q.peckDepth = max(0, $0); set(q) }), units: units,
                            help: p.helix == nil ? "0 = single plunge" : "For the holes that are plunged. 0 = single plunge")
                Toggle("Full retract between pecks", isOn: Binding(get: { p.fullRetract }, set: { var q = p; q.fullRetract = $0; set(q) }))
                NumberField(title: "Dwell at bottom", value: Binding(get: { p.dwell }, set: { var q = p; q.dwell = max(0, $0); set(q) }), suffix: "s", decimals: 1)
            }
            if let helix = p.helix {
                let setHelix: (HelixBore) -> Void = { h in var q = p; q.helix = h; set(q) }
                Section("Helical Bore") {
                    Text("Holes larger than \(String(format: "%.2f", HelixBore.plungeRatio)) × the bit are bored on a helix to their drawn "
                        + "size, with a full lap at the bottom; smaller ones are plunged. Holes wider than twice the bit are bored in "
                        + "rings out from the middle.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    NumberField(title: "Ramp angle", value: Binding(get: { helix.rampAngle }, set: { v in
                        var h = helix
                        h.rampAngle = min(HelixBore.rampRange.upperBound, max(HelixBore.rampRange.lowerBound, v))
                        setHelix(h)
                    }), suffix: "°", decimals: 1)
                    Picker("Direction", selection: Binding(get: { helix.direction }, set: { var h = helix; h.direction = $0; setHelix(h) })) {
                        ForEach(CutDirection.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    LengthField(title: "Finishing allowance", mm: Binding(get: { helix.finishAllowance },
                                                                          set: { var h = helix; h.finishAllowance = max(0, $0); setHelix(h) }),
                                units: units, help: "0 = no finishing lap. Otherwise the helix stops this far off the wall and a lap at full depth cuts it to size")
                    if helix.allowanceInUse > 0 {
                        PercentField(title: "Finishing feed", fraction: Binding(get: { helix.finishFeedPercent }, set: { v in
                            var h = helix
                            h.finishFeedPercent = min(HelixBore.finishFeedRange.upperBound, max(HelixBore.finishFeedRange.lowerBound, v))
                            setHelix(h)
                        }))
                    }
                    Text(helix.direction == .climb ? "Climb: counter-clockwise (G3), the uncut wall on the bit's right."
                         : "Conventional: clockwise (G2).")
                        .font(.caption).foregroundStyle(.secondary)
                    if project.stock.rotary != nil {
                        Label("Helical boring isn't available on rotary jobs, so this toolpath isn't cut. Choose Plunge.",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        case let .rough3D(p):
            let set: (Rough3DParams) -> Void = { op.kind = .rough3D($0) }
            Section("3D Roughing") {
                Picker("Machine", selection: Binding(get: { p.boundary }, set: { var q = p; q.boundary = $0; set(q) })) {
                    ForEach(ModelBoundary.allCases) { Text($0.label).tag($0) }
                }
                if p.boundary == .vectors {
                    LengthField(title: "Boundary margin", mm: Binding(get: { p.boundaryMargin ?? Rough3DParams.autoMargin(tool: op.tool) },
                                                                    set: { var q = p; q.boundaryMargin = max(0, $0); set(q) }), units: units,
                                help: "How far past the selected vectors roughing clears. Automatic: tool diameter + 1 mm")
                    BoundaryNote(automatic: p.boundaryMargin == nil) { var q = p; q.boundaryMargin = nil; set(q) }
                }
                HoldingTabsLine(op: op, project: project)
                LengthField(title: "Allowance", mm: Binding(get: { p.allowance }, set: { var q = p; q.allowance = max(0, $0); set(q) }), units: units,
                            help: "Material left on the model for the finishing pass")
                LengthField(title: "Layer depth", mm: Binding(get: { p.passDepth ?? op.tool.cutting.stepdown }, set: { var q = p; q.passDepth = max(0.05, $0); set(q) }),
                            units: units, help: "The height of the steps left on the model for the finish")
                Picker("Clearing", selection: Binding(get: { p.clearingInUse }, set: { c in
                    var q = p
                    q.clearing = c == .offset ? nil : c
                    set(q)
                })) {
                    ForEach(Rough3DClearing.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                switch p.clearingInUse {
                case .offset, .raster:
                    if p.clearingInUse == .raster {
                        NumberField(title: "Raster angle", value: Binding(get: { p.rasterAngle ?? 0 }, set: { var q = p; q.rasterAngle = $0; set(q) }),
                                    suffix: "°", decimals: 1)
                    }
                    PercentField(title: "Stepover", fraction: Binding(get: { p.stepoverFraction ?? op.tool.cutting.stepoverFraction },
                                                                     set: { var q = p; q.stepoverFraction = $0; set(q) }))
                    Text("Clears the model in layers with a flat end mill, leaving the allowance for finishing.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                case .adaptive:
                    LengthField(title: "Clearing depth", mm: Binding(get: { p.clearingDepthInUse(op.tool) },
                                                                    set: { var q = p; q.clearingDepth = max(0.05, $0); set(q) }),
                                units: units,
                                help: "How deep each adaptive pass cuts, in whole layers. Automatic: twice the bit's diameter, within its flutes")
                    if p.clearingDepth != nil {
                        Button("Automatic clearing depth") { var q = p; q.clearingDepth = nil; set(q) }
                            .controlSize(.small)
                    }
                    AdaptiveRows(settings: p.adaptiveSettings, tool: op.tool, machine: project.machine, units: units) { a in
                        var q = p
                        q.adaptive = a
                        set(q)
                    }
                    if project.stock.rotary != nil {
                        Label("Adaptive 3D roughing isn't available on rotary jobs yet, so this toolpath isn't cut. Choose Offset or Raster.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Clears each clearing depth at a steady load from a 2° helix, then steps up through the layers above it, "
                            + "clearing only the terraces it left, so the finish meets steps no taller than a layer.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case let .finish3D(p):
            Finish3DSection(params: p, op: op, project: project, workspace: workspace, units: units) { op.kind = .finish3D($0) }
        case let .moulding(p):
            let set: (MouldingParams) -> Void = { op.kind = .moulding($0) }
            MouldingSection(params: p, op: $op, project: project, units: units, set: set)
            MouldingRoughingSection(params: p, units: units, set: set)
            Finish3DSection(params: p.finish, op: op, project: project, workspace: workspace, units: units, title: "Finish",
                            strategies: MouldingSection.finishStrategies, showsBoundary: false) { f in
                var q = p
                q.finish = f
                set(q)
            }
        case let .vcarve(p):
            let set: (VCarveParams) -> Void = { op.kind = .vcarve($0) }
            InlaySection(params: p, op: $op, project: project, units: units, set: set, updateOperation: updateOperation,
                         select: { workspace.selection = [.operation($0)] })
            Section("V-carve") {
                if !p.isPlug {
                    LengthField(title: "Start depth", mm: Binding(get: { p.startDepth }, set: { var q = p; q.startDepth = $0; set(q) }),
                                units: units,
                                help: "Depth the carve is calculated from: 0 on the material top, or an existing pocket's depth to carve inside it",
                                minimum: 0)
                    if p.inlay?.role != .pocket || p.flatDepth == nil {
                        Toggle("Flat bottom", isOn: Binding(get: { p.flatDepth != nil }, set: { var q = p; q.flatDepth = $0 ? 0.125.inch : nil; set(q) }))
                    }
                }
                if let flat = p.carveFlatDepth {
                    if let f = p.flatDepth, !p.isPlug {
                        LengthField(title: "Flat depth", mm: Binding(get: { f }, set: { var q = p; q.flatDepth = max(0.01, $0); set(q) }), units: units,
                                    help: "Measured down from the start depth, as in Vectric VCarve")
                        if p.startDepth > 1e-9 {
                            LabeledContent("Deepest cut", value: "\(units.format(p.startDepth + flat)) \(units.symbol)")
                        }
                    }
                    Picker("Clear flat area with", selection: Binding(get: { p.clearanceTool?.id }, set: { id in
                        var q = p
                        q.clearanceTool = id.flatMap { id in library.tool(id: id) ?? (p.clearanceTool?.id == id ? p.clearanceTool : nil) }
                        set(q)
                    })) {
                        Text("None (V-bit only)").tag(UUID?.none)
                        // A project's end mill that isn't in this library still shows (it showed blank before).
                        if let c = p.clearanceTool, library.tool(id: c.id) == nil {
                            Text("T\(c.number) \(c.name) (project copy)").tag(Optional(c.id))
                        }
                        ForEach(library.tools.filter { !$0.shape.isTapered }) { t in
                            Text("T\(t.number) \(t.name)").tag(Optional(t.id))
                        }
                    }
                    if p.vBitClearsFlats, op.tool.shape.isTapered {
                        FlatClearingRows(params: p, tool: op.tool, units: units, set: set)
                    }
                }
                if (op.tool.shape.isTapered && p.inlay == nil) || p.detailTool != nil {
                    DetailBitRows(params: p, tool: op.tool, rotary: project.stock.rotary != nil, units: units, set: set)
                }
                Toggle("Multiple passes", isOn: Binding(get: { p.passDepth != nil }, set: { var q = p; q.passDepth = $0 ? op.tool.cutting.stepdown : nil; set(q) }))
                if let pd = p.passDepth {
                    LengthField(title: "Max pass depth", mm: Binding(get: { pd }, set: { var q = p; q.passDepth = max(0.05, $0); set(q) }), units: units)
                }
                LengthField(title: "Sample spacing", mm: Binding(get: { p.sampleSpacing }, set: { var q = p; q.sampleSpacing = max(0.05, $0); set(q) }), units: units,
                            help: "Smaller is smoother but makes longer G-code")
                if op.tool.shape.isTapered {
                    LabeledContent("Max V depth", value: "\(units.format(op.tool.taperHeight)) \(units.symbol)")
                }
            }
        case let .rotaryFinish(p):
            RotaryFinishSection(params: p, op: op, project: project, units: units) { op.kind = .rotaryFinish($0) }
        case let .rotaryRough(p):
            RotaryRoughSection(params: p, op: op, project: project, units: units) { op.kind = .rotaryRough($0) }
        case let .turning(p):
            TurningSection(params: p, op: $op, project: project, units: units)
        case let .chamfer(p):
            ChamferSection(params: p, tool: op.tool, units: units, thickness: project.stock.thickness) { op.kind = .chamfer($0) }
        case let .fluting(p):
            FlutingSection(params: p, tool: op.tool, units: units, models: project.shapes.filter { $0.modelSpec != nil && !$0.isKeepOut },
                           rotary: project.stock.rotary) { op.kind = .fluting($0) }
        case let .prism(p):
            PrismSection(params: p, op: op, project: project, units: units) { op.kind = .prism($0) }
        case let .edgeProfile(p):
            let set: (EdgeProfileParams) -> Void = { op.kind = .edgeProfile($0) }
            EdgeProfileSection(params: p, tool: op.tool, project: project, units: units, set: set)
            EntrySection(entry: Binding(get: { p.entry }, set: { var q = p; q.entry = $0; set(q) }), units: units)
            LeadsSection(leads: Binding(get: { p.leads }, set: { var q = p; q.leads = $0; set(q) }), side: .outside, tool: op.tool, units: units)
        case let .rounding(p):
            let set: (RoundingParams) -> Void = { op.kind = .rounding($0) }
            let blank = project.stock.rotary
            let auto = blank.map { RoundingParams().finishedDiameter(on: $0) }
            Section("Rounding") {
                OptionalLengthField(title: "Finished diameter", mm: Binding(get: { p.finishedDiameter }, set: { var q = p; q.finishedDiameter = $0; set(q) }),
                                    units: units,
                                    prompt: auto.map { units.fromMM($0).formatted(.number.precision(.fractionLength(0...units.displayDecimals))) } ?? "",
                                    help: "Empty: the wrap diameter on a wrapped job, the blank's own (across the faces) otherwise")
                Picker("Passes", selection: Binding(get: { p.method }, set: { var q = p; q.method = $0; set(q) })) {
                    ForEach(RoundingParams.Method.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LengthField(title: "Layer depth", mm: Binding(get: { p.passDepth ?? op.tool.cutting.stepdown }, set: { var q = p; q.passDepth = max(0.05, $0); set(q) }),
                            units: units)
                PercentField(title: "Stepover", fraction: Binding(get: { p.stepoverFraction ?? op.tool.cutting.stepoverFraction },
                                                                 set: { var q = p; q.stepoverFraction = $0; set(q) }))
                OptionalLengthField(title: "Start (X)", mm: Binding(get: { p.startX }, set: { var q = p; q.startX = $0; set(q) }), units: units,
                                    prompt: units.fromMM(blank?.firstCutterCentre(toolRadius: op.tool.radius) ?? op.tool.radius)
                                        .formatted(.number.precision(.fractionLength(0...units.displayDecimals))),
                                    help: "Where along the blank the rounding starts; empty keeps the cutter just clear of the chuck's jaw face")
                OptionalLengthField(title: "End (X)", mm: Binding(get: { p.endX }, set: { var q = p; q.endX = $0; set(q) }), units: units,
                                    prompt: blank.map { units.fromMM($0.length - op.tool.radius).formatted(.number.precision(.fractionLength(0...units.displayDecimals))) } ?? "",
                                    help: "Where along the blank the rounding ends; empty keeps the cutter just inside the end")
                Text(p.method == .radial
                     ? "Turns the blank round in layers, each a spiral along it: smooth, and best when the rotary is quick."
                     : "Turns the blank round in layers of passes along it, stepping round between them; on a square bar it skips the faces until the layers reach them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A 3D finish's settings: its strategy (one of `strategies`), where it machines (unless `showsBoundary` is off, as on a
/// moulding, whose boundary is its swept surface), its spacing and each strategy's own settings.
struct Finish3DSection: View {
    let params: Finish3DParams
    let op: CAMOperation
    let project: Project
    let workspace: Workspace
    let units: LengthUnit
    var title = "3D Finishing"
    var strategies: [Finish3DStrategy] = Finish3DStrategy.allCases
    var showsBoundary = true
    let set: (Finish3DParams) -> Void

    var body: some View {
        let p = params
        let stepover = p.stepoverInUse(tool: op.tool)
        Section(title) {
            Picker("Strategy", selection: Binding(get: { p.strategy }, set: {
                var q = p
                q.strategy = $0
                // A rest pass starts from the defaults in the job's units.
                if $0 == .rest, q.rest == nil { q.rest = .defaults(for: units) }
                set(q)
            })) {
                ForEach(strategies) { Text($0.label).tag($0) }
            }
            if showsBoundary {
                Picker("Machine", selection: Binding(get: { p.boundary }, set: { var q = p; q.boundary = $0; set(q) })) {
                    ForEach(ModelBoundary.allCases) { Text($0.label).tag($0) }
                }
            }
            if showsBoundary, p.boundary == .vectors {
                LengthField(title: "Boundary margin", mm: Binding(get: { p.boundaryMargin ?? Finish3DParams.autoMargin(tool: op.tool) },
                                                                set: { var q = p; q.boundaryMargin = max(0, $0); set(q) }), units: units,
                            help: "How far past the selected vectors the tool centre may go. Automatic: tool radius + 0.5 mm")
                BoundaryNote(automatic: p.boundaryMargin == nil) { var q = p; q.boundaryMargin = nil; set(q) }
            }
            if showsBoundary { HoldingTabsLine(op: op, project: project) }
            if p.strategy.usesScallopTarget {
                Picker("Spacing", selection: Binding(get: { p.scallopHeight != nil }, set: { byScallop in
                    var q = p
                    // Start from the scallop the stepover leaves now, so switching changes nothing until it's edited.
                    q.scallopHeight = byScallop ? max(0.001, op.tool.scallopHeight(stepover: stepover)) : nil
                    set(q)
                })) {
                    Text("Stepover").tag(false)
                    Text("Scallop height").tag(true)
                }
                .help("Set the passes' spacing by the stepover, or by the scallop height to leave between them (from the bit's rounded tip)")
            }
            if p.strategy.usesScallopTarget, let h = p.scallopHeight {
                LengthField(title: "Scallop height", mm: Binding(get: { h }, set: { var q = p; q.scallopHeight = max(0.001, $0); set(q) }),
                            units: units, help: "Height of the ridges left between passes")
                LabeledContent("Stepover", value: "\(units.format(stepover)) \(units.symbol)")
                if op.tool.scallopRadius == nil {
                    Text("This bit has no rounded tip to hold a scallop with, so the stepover sets the spacing.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                PercentField(title: "Stepover", fraction: Binding(get: { p.stepoverFraction }, set: { var q = p; q.stepoverFraction = $0; set(q) }))
                if p.strategy != .pencil {
                    LabeledContent("Scallop height", value: "\(units.format(scallop(tool: op.tool, stepover: stepover), decimals: 4)) \(units.symbol)")
                }
            }
            if p.strategy.usesCentre {
                Toggle("Centre on the boundary", isOn: Binding(get: { p.centre == nil }, set: { auto in
                    var q = p
                    q.centre = auto ? nil : project.shapes(for: op).map(\.bounds).reduce(Rect2.empty) { $0.union($1) }.center
                    set(q)
                }))
                .help("Work out from the centroid of the boundary, or turn off to pick the centre")
                if let c = p.centre {
                    LengthField(title: "Centre X", mm: Binding(get: { c.x }, set: { var q = p; q.centre = Vec2($0, c.y); set(q) }), units: units)
                    LengthField(title: "Centre Y", mm: Binding(get: { c.y }, set: { var q = p; q.centre = Vec2(c.x, $0); set(q) }), units: units,
                                help: "From the material's lower-left corner. A centre outside the boundary moves to the nearest point on it")
                }
            }
            if p.strategy == .spiral {
                Toggle("Hold scallop on slopes", isOn: Binding(get: { p.spiralHoldsScallop }, set: { var q = p; q.spiralHoldsScallop = $0; set(q) }))
                    .help("Close the turns up where the surface slopes across them, so they're a stepover apart along the surface rather than in plan")
            }
            if p.strategy == .radial {
                NumberField(title: "Angular step", value: Binding(get: { p.radialStep ?? 0 }, set: { var q = p; q.radialStep = $0 > 0 ? min(45, max(0.1, $0)) : nil; set(q) }),
                            suffix: "°", decimals: 2)
                    .help("Angle between spokes. 0 = automatic: a stepover apart where each spoke meets the boundary")
                LengthField(title: "Minimum spacing", mm: Binding(get: { p.radialMinSpacing ?? stepover / 2 }, set: { var q = p; q.radialMinSpacing = max(0.01, $0); set(q) }),
                            units: units, help: "Near the centre, spokes stop short rather than come closer than this. Automatic: half the stepover")
                if p.radialMinSpacing != nil {
                    Button("Automatic spacing") { var q = p; q.radialMinSpacing = nil; set(q) }.controlSize(.small)
                }
            }
            if p.strategy.usesRaster {
                NumberField(title: "Raster angle", value: Binding(get: { p.rasterAngle }, set: { var q = p; q.rasterAngle = $0; set(q) }), suffix: "°", decimals: 1)
                Toggle("Cross-hatch", isOn: Binding(get: { p.crossHatch }, set: { var q = p; q.crossHatch = $0; set(q) }))
                    .help("A second raster at the raster angle + 90° in the same toolpath: smoother where slopes run along the rows, about twice the time")
            }
            if p.strategy.usesWaterline {
                NumberField(title: "Steep angle", value: Binding(get: { p.steepAngleInUse }, set: { var q = p; q.steepAngle = $0; set(q) }),
                            suffix: "°", decimals: 0, range: 5...85)
                    .help(p.strategy == .steepShallow
                          ? "Slope from horizontal above which waterline loops take over from the raster. It also sets the Z step"
                          : "Sets the Z step: on a slope this steep the loops are a stepover apart, closer on steeper walls")
                LabeledContent("Z step", value: "\(units.format(p.waterlineStep(tool: op.tool), decimals: 4)) \(units.symbol)")
            }
            if p.strategy == .steepShallow {
                LabeledContent("Scallop at the seam",
                               value: "\(units.format(scallop(tool: op.tool, stepover: stepover / cos(p.steepAngleInUse * .pi / 180)), decimals: 4)) \(units.symbol)")
                LengthField(title: "Overlap", mm: Binding(get: { p.overlapInUse(tool: op.tool) }, set: { var q = p; q.overlap = max(0, $0); set(q) }),
                            units: units, help: "How far each strategy runs past the seam into the other's area. Automatic: a quarter of the tool diameter")
                if p.overlap != nil {
                    Button("Automatic overlap") { var q = p; q.overlap = nil; set(q) }.controlSize(.small)
                }
            }
            LengthField(title: "Allowance", mm: Binding(get: { p.allowance }, set: { var q = p; q.allowance = max(0, $0); set(q) }), units: units)
            Toggle("Smooth links", isOn: Binding(get: { p.smoothLinks }, set: { var q = p; q.smoothLinks = $0; set(q) }))
                .help("Turn between raster rows on an arc, and start passes off the model (ramping in, or coming onto a waterline loop from the open side) instead of plunging onto it")
            Text(finishingNote(p.strategy))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if p.strategy == .rest {
            RestFinishSection(params: p, op: op, project: project, units: units,
                              areas: workspace.job?.toolpaths.first { $0.sourceOperationID == op.id }?.restAreas, set: set)
        }
    }
}

/// A moulding's profile and rails: which vector is the profile, which side of the rail it lies on, flipped or mirrored,
/// and the swept surface's size, or why it can't be swept.
struct MouldingSection: View {
    let params: MouldingParams
    @Binding var op: CAMOperation
    let project: Project
    let units: LengthUnit
    let set: (MouldingParams) -> Void

    /// The 3D finishing strategies a moulding offers (rest finishing follows other 3D finishes, which a moulding has none
    /// of).
    static let finishStrategies: [Finish3DStrategy] = [.raster, .waterline, .steepShallow, .constantScallop, .spiral, .radial, .pencil]

    /// Open vectors in the project, any of which can be the profile.
    private var openVectors: [DesignShape] {
        project.shapes.filter { s in
            guard s.modelSpec == nil, !s.isKeepOut else { return false }
            let lines = s.polylines(tolerance: 0.05)
            return lines.count == 1 && !lines[0].isClosed
        }
    }

    var body: some View {
        let p = params
        let shapes = project.shapes(for: op)
        let rails = shapes.filter { $0.id != p.profileID && $0.modelSpec == nil }
        let closed = !rails.isEmpty && rails.allSatisfy { $0.polylines(tolerance: 0.05).allSatisfy(\.isClosed) }
        Section("Moulding") {
            Picker("Profile", selection: Binding(get: { p.profileID }, set: { id in
                var q = p
                q.profileID = id
                // The profile is one of the toolpath's shapes; the one it replaces stays on as a rail only if it was one.
                var ids = op.shapeIDs.filter { $0 != p.profileID }
                if !ids.contains(id) { ids.insert(id, at: 0) }
                op.shapeIDs = ids
                op.kind = .moulding(q)
            })) {
                if !openVectors.contains(where: { $0.id == p.profileID }) { Text("Choose…").tag(p.profileID) }
                ForEach(openVectors) { s in Text(s.name).tag(s.id) }
            }
            .help("The open vector drawn as the cross-section: across along X, up along Y, its start on the rail")
            Picker(closed ? "Profile lies" : "Side of rail", selection: Binding(get: { p.side }, set: { var q = p; q.side = $0; set(q) })) {
                ForEach(MouldingParams.Side.allCases) { Text($0.label(closed: closed)).tag($0) }
            }
            .pickerStyle(.segmented)
            .help(closed ? "Inside or outside the closed rail" : "Left or right of the rail, looking along it from its start")
            Toggle("Flip upside down", isOn: Binding(get: { p.flipped }, set: { var q = p; q.flipped = $0; set(q) }))
            Toggle("Mirror (its end on the rail)", isOn: Binding(get: { p.mirrored }, set: { var q = p; q.mirrored = $0; set(q) }))
            switch MouldingGenerator.surface(op: op, params: p, shapes: shapes, units: units) {
            case let .success(s):
                LabeledContent("Rails", value: "\(rails.count)")
                LabeledContent("Profile width", value: "\(units.format(s.sweep.profileWidth)) \(units.symbol)")
                LabeledContent("Depth", value: "\(units.format(s.sweep.depth)) \(units.symbol)")
                if s.sweep.depth > project.stock.thickness + 1e-6 {
                    Label("Deeper than the material.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption)
                }
                ForEach(s.warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                Text("The profile's start sits on the rail and its highest point at the material top; sharp rail corners are mitred.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case let .failure(why):
                Label(why.message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A moulding's optional roughing pass: an end mill clearing the swept surface in layers, leaving an allowance for the
/// finish.
struct MouldingRoughingSection: View {
    let params: MouldingParams
    let units: LengthUnit
    let set: (MouldingParams) -> Void
    @Environment(ToolLibraryStore.self) private var library

    /// Bits that can rough: anything 3D roughing takes.
    private var tools: [Tool] { library.tools.filter { OperationKind.rough3D(Rough3DParams()).refusal(for: $0) == nil && $0.shape != .drill } }

    var body: some View {
        let p = params
        Section("Roughing") {
            Toggle("Rough first", isOn: Binding(get: { p.roughing != nil }, set: { on in
                var q = p
                q.roughing = on ? MouldingRoughing(tool: tools.first { $0.shape == .flatEndMill } ?? tools.first ?? ToolLibrary.starter.tool(number: 1)!) : nil
                set(q)
            }))
            if let r = p.roughing {
                let inLibrary = tools.contains { $0.id == r.tool.id }
                Picker("Roughing bit", selection: Binding(get: { r.tool.id }, set: { id in
                    guard let t = library.tool(id: id) else { return }
                    var q = p
                    q.roughing?.tool = t
                    set(q)
                })) {
                    if !inLibrary { Text("T\(r.tool.number) \(r.tool.name) (project copy)").tag(r.tool.id) }
                    ForEach(tools) { t in Text("T\(t.number) \(t.name)").tag(t.id) }
                }
                LengthField(title: "Allowance", mm: Binding(get: { r.allowance }, set: { var q = p; q.roughing?.allowance = max(0, $0); set(q) }),
                            units: units, help: "Material left on the surface for the finish")
                LengthField(title: "Layer depth", mm: Binding(get: { r.passDepth ?? r.tool.cutting.stepdown },
                                                              set: { var q = p; q.roughing?.passDepth = max(0.05, $0); set(q) }), units: units)
                PercentField(title: "Stepover", fraction: Binding(get: { r.stepoverFraction ?? r.tool.cutting.stepoverFraction },
                                                                 set: { var q = p; q.roughing?.stepoverFraction = $0; set(q) }))
                Picker("Cut direction", selection: Binding(get: { r.rough3D.directionInUse },
                                                           set: { var q = p; q.roughing?.cutDirection = $0 == .climb ? nil : $0; set(q) })) {
                    ForEach(r.rough3D.directionChoices) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Clears the moulding in layers with \(r.tool.name), with its own feeds, before the finish.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Without roughing, the finishing bit cuts the whole depth in its first passes.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Cut direction for the toolpaths whose passes run in rows, rings or a pattern (`OperationKind.passDirection`): the
/// directions the pattern can hold, why some passes can't, and with one way, the planner's time against both ways.
struct CutDirectionSection: View {
    @Binding var kind: OperationKind
    let rotary: Bool
    let time: DirectionTime?

    var body: some View {
        if let choices = kind.passDirectionChoices, let current = kind.passDirection {
            Section("Direction") {
                Picker("Cut direction", selection: Binding(get: { current }, set: { kind.passDirection = $0 })) {
                    ForEach(choices) { Text($0.label).tag($0) }
                }
                .help("Climb keeps the uncut material on the bit's right (clockwise spindle, M3); conventional keeps it on the "
                      + "left; both ways zig-zags, every other pass coming back")
                if let note = kind.passDirectionNote {
                    SectionNote(text: note, warning: true)
                } else if let time, current != .both {
                    // From the times as shown, so equal times read "0:00" with no sign (#150).
                    LabeledContent("Against Both ways", value: DurationFormat.signedDelta(time.seconds.rounded() - time.bothWaysSeconds.rounded()))
                    SectionNote(text: "The planner's estimate: \(formatDuration(time.seconds)) one way, \(formatDuration(time.bothWaysSeconds)) "
                        + "both ways. Each pass links back from its end to the next one's start over the material.")
                }
                // Alongside the time too: one way is where how the direction is judged matters most.
                if rotary {
                    SectionNote(text: "Judged on the unrolled blank, from outside: turning forward, climbing keeps the material still "
                        + "to come on the bit's right.")
                }
            }
        }
    }
}

/// A note under a section in the inspector's caption style.
struct SectionNote: View {
    let text: String
    var warning = false

    var body: some View {
        if warning {
            Label(text, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Pass depth (the tool's stepdown when unset) and the passes it gives for a cut `depth` deep.
private struct PassDepthRows: View {
    let passDepth: Double?
    let depth: Double
    let tool: Tool
    let units: LengthUnit
    let set: (Double) -> Void

    var body: some View {
        LengthField(title: "Pass depth", mm: Binding(get: { passDepth ?? tool.cutting.stepdown }, set: { set(max(0.05, $0)) }),
                    units: units, help: "Deepest cut per pass; defaults to the tool's stepdown")
        let step = max(0.05, passDepth ?? tool.cutting.stepdown)
        LabeledContent("Passes", value: "\(max(1, Int((depth / step - 1e-9).rounded(.up))))")
    }
}

/// An edge profile: which edges, how much of the profile (its depth, with the step left above a deeper cut, and an
/// offset off the edge), and the passes, each with its band, cross-section and the feed the router-bit chart gives it.
struct EdgeProfileSection: View {
    let params: EdgeProfileParams
    let tool: Tool
    let project: Project
    let units: LengthUnit
    let set: (EdgeProfileParams) -> Void

    private func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
    private func prompt(_ mm: Double) -> String { units.fromMM(mm).formatted(.number.precision(.fractionLength(0...units.displayDecimals))) }
    /// An area in the job's units: in² or mm².
    private func area(_ mm2: Double) -> String {
        units == .inch ? String(format: "%.4f in²", mm2 / (LengthUnit.mmPerInch * LengthUnit.mmPerInch)) : String(format: "%.1f mm²", mm2)
    }

    var body: some View {
        let p = params
        let plan = p.plan(tool: tool, thickness: project.stock.thickness)
        let profile = tool.form?.profileHeight
        Section("Edge Profile") {
            Picker("Edges", selection: Binding(get: { p.edges }, set: { var q = p; q.edges = $0; set(q) })) {
                ForEach(EdgeProfileParams.Edges.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("The parts' outside edges, the edges of their holes (shapes inside shapes), or both")
            OptionalLengthField(title: "Profile depth", mm: Binding(get: { p.depth }, set: { var q = p; q.depth = $0.map { max(0.01, $0) }; set(q) }),
                                units: units, prompt: profile.map(prompt) ?? "",
                                help: "How far below the top the bit's tip runs; empty cuts the bit's whole profile")
            if plan.reveal > 1e-6 {
                SectionNote(text: "\(len(plan.reveal)) deeper than the profile: that leaves a step of \(len(plan.reveal)) above it (a reveal), as raising the bit on a router table does.")
            }
            LengthField(title: "Offset", mm: Binding(get: { p.offset }, set: { var q = p; q.offset = max(0, $0); set(q) }), units: units,
                        help: "Stands the bit off the edge, so it cuts only the inner part of its profile", minimum: 0)
            if plan.passes.isEmpty {
                SectionNote(text: "Stood off this far, the bit doesn't reach the edge at this depth.", warning: true)
            } else {
                LabeledContent("Profile width", value: len(plan.reach))
                    .help("How far into the part the profile reaches at the top")
            }
            Picker("Direction", selection: Binding(get: { p.direction }, set: { var q = p; q.direction = $0; set(q) })) {
                ForEach(CutDirection.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            SectionNote(text: "The bit's pilot rides the edge with its tip at the profile depth, so the profile is cut into the part's top edge. Outside corners come out rounded, as a bearing rolls round them.")
        }
        Section("Passes") {
            Picker("Passes", selection: Binding(get: { p.passes }, set: { var q = p; q.passes = $0; set(q) })) {
                ForEach(EdgeProfileParams.Passes.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if p.passes == .horizontal {
                IntField(title: "Passes", value: Binding(get: { p.passCount }, set: { var q = p; q.passCount = max(1, $0); set(q) }), range: 1...20)
                    .disabled(p.bandWidth != nil)
                    .help("Passes before the finishing pass, each taking an equal share of the profile's cross-section")
                OptionalLengthField(title: "Widest band", mm: Binding(get: { p.bandWidth }, set: { var q = p; q.bandWidth = $0.map { max(0.05, $0) }; set(q) }),
                                    units: units,
                                    help: "Set: the passes step in evenly, as few as keep each step within it. Empty: the pass count, in equal cross-sections")
                SectionNote(text: "The bit starts stood off the edge and steps in toward it, each pass at full depth taking a band of the profile.")
            } else {
                LengthField(title: "Pass depth", mm: Binding(get: { p.passDepth ?? tool.cutting.stepdown }, set: { var q = p; q.passDepth = max(0.05, $0); set(q) }),
                            units: units, help: "Deepest cut per pass; defaults to the tool's stepdown")
                SectionNote(text: "Steps down at the final position, as a Profile toolpath does: for profiles that only widen going up.")
            }
            LengthField(title: "Finishing pass", mm: Binding(get: { p.finish }, set: { var q = p; q.finish = max(0, $0); set(q) }), units: units,
                        help: "The widest band the last, light pass takes, narrowed where needed so it takes at most a quarter of the heaviest pass before it; 0 for none", minimum: 0)
            let material = project.stock.material
            ForEach(Array(plan.passes.enumerated()), id: \.offset) { k, pass in
                let rec = ChipLoad.recommendation(for: tool, material: material, machine: project.machine, depth: plan.depth,
                                                  crossSection: pass.largestLap)
                let name = pass.isFinish ? "Finish" : "Pass \(k + 1)"
                let laps = pass.depths.count > 1 ? " in \(pass.depths.count) laps" : ""
                LabeledContent(name, value: "\(len(pass.band)) band, \(area(pass.crossSection))\(laps)")
                    .help("Recommended for this pass's cross-section: \(units.format(rec.feed, decimals: 0)) \(units.feedSymbol) at \(Int(rec.rpm.rounded())) RPM")
                Text("Recommended for its cross-section: \(units.format(rec.feed, decimals: 0)) \(units.feedSymbol) at \(Int(rec.rpm.rounded())) RPM")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !plan.passes.isEmpty {
                SectionNote(text: "Every pass cuts at the tool's feed. The Chip load row's recommendation is for the heaviest pass (\(area(plan.largestLap)) of the profile's \(area(plan.crossSection))).")
            }
        }
    }
}

/// A chamfer: which side of the vector the bevel lies, which edge the vector marks (Vectric's Down / Up), its width
/// and depth linked through the bit's angle, passes, sharp corners and the overcut with the flat it leaves; with a form
/// bit (a round-nose chamfer), the width where its profile meets the surface, the depth that gives and its passes.
struct ChamferSection: View {
    let params: ChamferParams
    let tool: Tool
    let units: LengthUnit
    let thickness: Double
    let set: (ChamferParams) -> Void

    private func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }

    private var summary: String {
        switch (params.edge, params.side) {
        case (.top, .outside):
            "Slopes down outside the shapes from their outline, as round the top of a raised part. The bit also cuts past the bevel, so cut the part out at least the bevel's width outside its outline."
        case (.top, .inside):
            "Slopes down into the shapes from their outline, as a countersink round the top of a hole."
        case (.top, .both):
            "Slopes down on both sides of the vector, leaving a sharp ridge along it."
        case (.bottom, .inside):
            "Rises into the shapes from their outline: bevels a part's top edge before a profile on the same vectors cuts it out."
        case (.bottom, .outside):
            "Rises outward from the shapes' outline: bevels the rim of a hole or pocket cut on the same vectors."
        case (.bottom, .both):
            "A V-groove along the vector, rising on both sides of it."
        }
    }

    var body: some View {
        let p = params
        let depth = p.depth(with: tool)
        Section("Chamfer") {
            Picker("Side", selection: Binding(get: { p.side }, set: { var q = p; q.side = $0; set(q) })) {
                ForEach(ChamferParams.Side.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Vector is the", selection: Binding(get: { p.edge }, set: { var q = p; q.edge = $0; set(q) })) {
                ForEach(ChamferParams.Edge.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Top edge: the bevel slopes down away from the vector (Vectric's Down). Bottom edge: it rises away from the vector to the surface (Vectric's Up).")
            SectionNote(text: summary)
            LengthField(title: "Width", mm: Binding(get: { p.width }, set: { var q = p; q.width = max(0.01, $0); set(q) }), units: units,
                        help: tool.shape == .form ? "How far from the bevel's foot the bit's profile meets the surface; the depth follows from its profile"
                                                  : "The bevel's width across the top; its depth follows from the bit's angle")
            if tool.shape == .form {
                FormChamferRows(params: p, tool: tool, units: units, thickness: thickness)
            }
            if tool.shape.isTapered {
                LengthField(title: "Depth", mm: Binding(get: { depth }, set: { var q = p; q.width = max(0.01, ChamferParams.width(depth: $0, tool: tool)); set(q) }),
                            units: units, help: "The bevel's height; changing it changes the width through the bit's angle")
                LabeledContent("Angle", value: String(format: "%.1f° from vertical", tool.includedAngle / 2))
            }
            LengthField(title: "Start depth", mm: Binding(get: { p.startDepth }, set: { var q = p; q.startDepth = $0; set(q) }), units: units,
                        help: "Where the top of the bevel is: 0 on the material top, or the floor of a pocket or step", minimum: 0)
            if tool.shape != .form {
                PassDepthRows(passDepth: p.passDepth, depth: depth, tool: tool, units: units) { var q = p; q.passDepth = $0; set(q) }
                Toggle("Sharp corners", isOn: Binding(get: { p.sharpCorners }, set: { var q = p; q.sharpCorners = $0; set(q) }))
                    .help("Raise the bit along each corner's bisector so the bevel's faces meet in a crisp line, instead of a rounded corner")
            }
            if tool.shape.isTapered, !(p.edge == .bottom && p.side == .both) {
                LengthField(title: "Overcut", mm: Binding(get: { p.overcut ?? 0 }, set: { var q = p; q.overcut = $0 > 1e-9 ? $0 : nil; set(q) }),
                            units: units, help: "How far past the bevel's foot the tip also runs, in further laps at the bevel's depth: the foot is left as a flat rather than the bottom of a V-groove, and the bevel keeps its width and angle",
                            minimum: 0)
                let flat = p.flatWidth(with: tool)
                if flat > 1e-9 {
                    LabeledContent("Flat at the foot", value: len(flat))
                }
            }
            Picker("Direction", selection: Binding(get: { p.direction }, set: { var q = p; q.direction = $0; set(q) })) {
                ForEach(CutDirection.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if tool.shape == .form {
                EmptyView()
            } else if !tool.shape.isTapered {
                SectionNote(text: "Chamfers need a V-bit, an engraving bit or a form bit (a roundover, cove or ogee).", warning: true)
            } else if p.startDepth + depth > min(tool.taperHeight, tool.fluteLength) + 1e-6 {
                SectionNote(text: "Deeper than the bit's V (\(len(min(tool.taperHeight, tool.fluteLength)))): the bevel's top comes out as a step.",
                            warning: true)
            }
        }
    }
}

/// A round-nose chamfer's placement: how deep the form bit's tip runs for the width, the most of its profile it has, and
/// the passes the router-bit chart's cross-section rule asks for (`EdgeProfilePlan.fewestPasses`).
private struct FormChamferRows: View {
    let params: ChamferParams
    let tool: Tool
    let units: LengthUnit
    let thickness: Double

    private func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }

    var body: some View {
        let reach = EdgeProfileParams.profileReach(tool)
        if let depth = EdgeProfileParams.formDepth(reaching: params.width, tool: tool) {
            LabeledContent("Depth", value: len(depth))
            let plan = EdgeProfilePlan.fewestPasses(tool: tool, depth: depth, thickness: max(0.01, thickness - params.startDepth))
            LabeledContent("Passes", value: plan.passes.count == 1 ? "1" : "\(plan.passes.count), for the profile's cross-section")
            if params.edge == .bottom && params.side == .both {
                SectionNote(text: "A form bit can't rise on both sides of one vector: set Side to Inside or Outside, or Vector to Top edge.",
                            warning: true)
            }
        } else {
            SectionNote(text: "Wider than the bit's profile reaches (\(len(reach))): the chamfer needs more of the profile than the bit has.",
                        warning: true)
        }
    }
}

/// Fluting: what the flute follows (the material top, a start depth or a 3D model's surface), its depth and how it
/// ramps in and out (Vectric's flute type, ramp length or %, linear or smooth).
/// The Follow picker of a cut on the line (#170): its depths measured from the material top, or down from a 3D model's
/// surface where the bit touches it.
struct SurfaceFollowRows: View {
    @Binding var model: UUID?
    let models: [DesignShape]
    let rotary: RotaryStock?
    /// Only a cut on the line can follow a model; an inside or outside cut set to one is refused.
    let onTheLine: Bool

    var body: some View {
        let follow: SurfaceFollow.Follow = model == nil ? .materialTop : .model
        Picker("Follow", selection: Binding(get: { follow }, set: { f in
            switch f {
            case .materialTop: model = nil
            case .model:
                if !models.contains(where: { $0.id == model }) { model = models.first?.id }
            }
        })) {
            ForEach(SurfaceFollow.Follow.allCases) { f in
                Text(f.label).tag(f).disabled(f == .model && models.isEmpty)
            }
        }
        .help("What the cut depth is measured from: the material top, or a 3D model's surface")
        if follow == .model {
            Picker("Model", selection: Binding(get: { model ?? FlutingSection.noModel }, set: { model = $0 })) {
                if !models.contains(where: { $0.id == model }) { Text("Choose…").tag(model ?? FlutingSection.noModel) }
                ForEach(models) { m in Text(m.name).tag(m.id) }
            }
            .help("The 3D model whose surface the cut follows")
            if !onTheLine {
                SectionNote(text: "Only a cut On the line can follow a 3D model: set Side to On, or Follow to the material top.", warning: true)
            } else if !models.contains(where: { $0.id == model }) {
                SectionNote(text: "The model this cut followed isn't in the job: choose another, or follow the material top.", warning: true)
            } else if let rotary, !rotary.isWrapped {
                SectionNote(text: "A cut follows a model on a flat job or a wrapped rotary job, not on a rotary job cut on faces.", warning: true)
            } else {
                let name = models.first { $0.id == model }?.name ?? "the model"
                SectionNote(text: "Cut this after the 3D finish of “\(name)”. Depths are measured \(rotary == nil ? "straight down" : "towards the rotation axis") from where this bit "
                    + "touches the model; the start depth isn't used. Where a line runs off the model it's cut only where the bit is over it.")
            }
        }
    }
}

struct FlutingSection: View {
    let params: FlutingParams
    let tool: Tool
    let units: LengthUnit
    /// The model picker's value when no model is set.
    static let noModel = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    /// The job's 3D models, which flutes can follow.
    var models: [DesignShape] = []
    var rotary: RotaryStock?
    let set: (FlutingParams) -> Void

    enum LengthKind: String, CaseIterable, Identifiable {
        case distance, percent
        var id: String { rawValue }
        var label: String { self == .distance ? "Distance" : "Percent" }
    }

    /// Sets what the flutes follow. Choosing the start depth when it's 0 starts it at 1/8 in (3 mm), so the choice
    /// shows; choosing a model picks the first one when none is set.
    private func follow(_ f: FlutingParams.Follow) {
        var q = params
        switch f {
        case .materialTop:
            q.surfaceModelID = nil
            q.startDepth = 0
        case .startDepth:
            q.surfaceModelID = nil
            if q.startDepth <= 1e-9 { q.startDepth = units == .inch ? 0.125.inch : 3 }
        case .model:
            guard let first = models.first else { return }
            if !models.contains(where: { $0.id == q.surfaceModelID }) { q.surfaceModelID = first.id }
        }
        set(q)
    }

    var body: some View {
        let p = params
        Section("Fluting") {
            Picker("Follow", selection: Binding(get: { p.follow }, set: follow)) {
                ForEach(FlutingParams.Follow.allCases) { f in
                    Text(f.label).tag(f).disabled(f == .model && models.isEmpty)
                }
            }
            .help("What the flute depth is measured from: the material top, a start depth below it, or a 3D model's surface")
            LengthField(title: "Flute depth", mm: Binding(get: { p.depth }, set: { var q = p; q.depth = max(0.01, $0); set(q) }), units: units,
                        help: p.follow == .model ? "Measured down from the model's surface under the bit" : "Measured down from the start depth")
            switch p.follow {
            case .materialTop:
                EmptyView()
            case .startDepth:
                LengthField(title: "Start depth", mm: Binding(get: { p.startDepth }, set: { var q = p; q.startDepth = $0; set(q) }), units: units,
                            help: "Where the flute is measured from: the floor of a pocket or step", minimum: 0)
            case .model:
                Picker("Model", selection: Binding(get: { p.surfaceModelID ?? Self.noModel }, set: { var q = p; q.surfaceModelID = $0; set(q) })) {
                    if !models.contains(where: { $0.id == p.surfaceModelID }) { Text("Choose…").tag(p.surfaceModelID ?? Self.noModel) }
                    ForEach(models) { m in Text(m.name).tag(m.id) }
                }
                .help("The 3D model whose surface the flutes follow")
                if !models.contains(where: { $0.id == p.surfaceModelID }) {
                    SectionNote(text: "The model these flutes followed isn't in the job: choose another, or follow the material top.", warning: true)
                } else if let rotary, !rotary.isWrapped {
                    SectionNote(text: "Flutes follow a model on a flat job or a wrapped rotary job, not on a rotary job cut on faces.", warning: true)
                } else {
                    SectionNote(text: "Each flute keeps its depth below the model's surface, its ramps following it: cut it after the 3D finish. "
                        + (rotary == nil ? "" : "On the rotary, flutes along the blank follow the turning's profile. ")
                        + "Where a flute runs off the model it's cut only where the bit is over it.")
                }
            }
            Picker("Ramp", selection: Binding(get: { p.ramp }, set: { var q = p; q.ramp = $0; set(q) })) {
                ForEach(FlutingParams.Ramp.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if p.ramp != .none {
                Picker("Ramp length", selection: Binding(get: { p.rampPercent == nil ? LengthKind.distance : .percent }, set: {
                    var q = p
                    q.rampPercent = $0 == .percent ? (p.rampPercent ?? 0.5) : nil
                    set(q)
                })) {
                    ForEach(LengthKind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if let percent = p.rampPercent {
                    PercentField(title: "Length of each ramp", fraction: Binding(get: { percent }, set: { var q = p; q.rampPercent = $0; set(q) }))
                    SectionNote(text: p.ramp == .both ? "Of half the flute's length: 100% ramps all the way to the middle."
                                                      : "Of the flute's length: 100% ramps over the whole flute.")
                } else {
                    LengthField(title: "Length of each ramp", mm: Binding(get: { p.rampLength }, set: { var q = p; q.rampLength = max(0, $0); set(q) }), units: units,
                                help: "Length of each ramp; a flute too short for it ramps as far as it can")
                }
                Picker("Ramp shape", selection: Binding(get: { p.rampShape }, set: { var q = p; q.rampShape = $0; set(q) })) {
                    ForEach(FlutingParams.RampShape.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            PassDepthRows(passDepth: p.passDepth, depth: p.depth, tool: tool, units: units) { var q = p; q.passDepth = $0; set(q) }
            SectionNote(text: "A flute ramped at one end only starts at its vector's start point; one that's the same both ways is cut from the nearer end. Open and closed vectors both work; on a wrapped rotary job a line along the blank becomes a flute round a column.")
            if !FlutingParams.suits(tool.shape) {
                SectionNote(text: "Fluting is meant for a ball nose, core box or V-bit: this bit leaves square-bottomed flutes.", warning: true)
            } else if (p.follow == .model ? 0 : p.startDepth) + p.depth > tool.fluteLength + 1e-6 {
                SectionNote(text: "Deeper than the tool's cutting length.", warning: true)
            }
        }
    }
}

/// Prism carving: the prism's depth (a full prism by default, Vectric's "Set Depth for Full Prism") and passes.
struct PrismSection: View {
    let params: PrismParams
    let op: CAMOperation
    let project: Project
    let units: LengthUnit
    let set: (PrismParams) -> Void

    private func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }

    var body: some View {
        let p = params
        let tool = op.tool
        let full = project.fullPrismDepth(for: op)
        let depth = p.depth ?? full
        Section("Prism") {
            Toggle("Full prism", isOn: Binding(get: { p.depth == nil }, set: { var q = p; q.depth = $0 ? nil : max(0.01, full); set(q) }))
                .help("Deep enough everywhere for the slopes to meet in a ridge, from the widest part of the shapes and the bit's angle")
            if let d = p.depth {
                LengthField(title: "Prism depth", mm: Binding(get: { d }, set: { var q = p; q.depth = max(0.01, $0); set(q) }), units: units,
                            help: "Measured down from the start depth; shallower than a full prism leaves a flat top where the shapes are wide")
            }
            LabeledContent(p.depth == nil ? "Prism depth" : "Full prism depth", value: len(full))
            LengthField(title: "Start depth", mm: Binding(get: { p.startDepth }, set: { var q = p; q.startDepth = $0; set(q) }), units: units,
                        help: "Where the prism is calculated from: 0 on the material top, or the floor of a pocket or step", minimum: 0)
            PassDepthRows(passDepth: p.passDepth, depth: depth, tool: tool, units: units) { var q = p; q.passDepth = $0; set(q) }
            Picker("Direction", selection: Binding(get: { p.direction }, set: { var q = p; q.direction = $0; set(q) })) {
                ForEach(CutDirection.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            SectionNote(text: "The tip runs round the outline at the prism's depth and the shape rises to a ridge along its middle. The bit cuts past the outline too: clear round it with a pocket, or cut it out with a profile.")
            if !tool.shape.isTapered {
                SectionNote(text: "Prism carving needs a V-bit.", warning: true)
            } else if p.startDepth + depth > min(tool.taperHeight, tool.fluteLength) + 1e-6 {
                SectionNote(text: "Deeper than the bit's V (\(len(min(tool.taperHeight, tool.fluteLength)))): its slopes stop at a step. Use a larger V-bit or a smaller depth.",
                            warning: true)
            }
        }
    }
}

/// 3D rotary finishing: the pattern and its stepover (with the scallop it leaves), the allowance, how much of the
/// blank, how closely the tool is dropped, and the layers that cut down to the model first.
struct RotaryFinishSection: View {
    let params: RotaryFinishParams
    let op: CAMOperation
    let project: Project
    let units: LengthUnit
    /// A Turned Profile's finish: its range is the turning's own, so there's no Start or End.
    var turning = false
    /// The turned part's widest radius, for the angle step's default.
    var turnedRadius: Double? = nil
    let set: (RotaryFinishParams) -> Void

    private func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
    private func prompt(_ mm: Double) -> String { units.fromMM(mm).formatted(.number.precision(.fractionLength(0...units.displayDecimals))) }

    /// Where the models selected for it start and end along the blank, and the farthest they reach from the axis.
    private var extent: (minX: Double, maxX: Double, radius: Double)? {
        if turning { return turnedRadius.map { (0, 0, $0) } }
        let e = project.shapes(for: op).compactMap(\.rotaryExtent)
        guard !e.isEmpty else { return nil }
        return (e.map(\.minX).min()!, e.map(\.maxX).max()!, e.map(\.radius).max()!)
    }

    var body: some View {
        let p = params
        let tool = op.tool
        let blank = project.stock.rotary
        Section(turning ? "Finish" : "3D Rotary Finishing") {
            Picker("Pattern", selection: Binding(get: { p.pattern }, set: { var q = p; q.pattern = $0; set(q) })) {
                ForEach(RotaryFinishParams.Pattern.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            PercentField(title: "Stepover", fraction: Binding(get: { p.stepoverFraction }, set: { var q = p; q.stepoverFraction = $0; set(q) }))
            LabeledContent(p.pattern == .lines ? "Round the blank" : "Along the blank per \(p.pattern == .spiral ? "turn" : "ring")",
                           value: len(p.stepover(tool)))
            LabeledContent("Scallop height", value: "\(units.format(scallop(tool: tool, stepover: p.stepover(tool)), decimals: 4)) \(units.symbol)")
            LengthField(title: "Allowance", mm: Binding(get: { p.allowance }, set: { var q = p; q.allowance = max(0, $0); set(q) }), units: units,
                        help: turning ? "Material left on the turned surface" : "Material left on the model's surface")
            if !turning {
                OptionalLengthField(title: "Start (X)", mm: Binding(get: { p.startX }, set: { var q = p; q.startX = $0; set(q) }), units: units,
                                    prompt: extent.map { e in prompt(max(e.minX, blank?.firstCutterCentre(toolRadius: tool.radius) ?? tool.radius)) } ?? "",
                                    help: "Where along the blank the finish starts; empty starts at the model's end, with the cutter clear of the chuck's jaw face")
                OptionalLengthField(title: "End (X)", mm: Binding(get: { p.endX }, set: { var q = p; q.endX = $0; set(q) }), units: units,
                                    prompt: extent.flatMap { e in blank.map { prompt(min(e.maxX, $0.length - tool.radius)) } } ?? "",
                                    help: "Where along the blank the finish ends; empty ends at the model's end, with the cutter inside the blank")
            }
        }
        Section("Sampling") {
            LengthField(title: "Sample spacing", mm: Binding(get: { p.sampleSpacing }, set: { var q = p; q.sampleSpacing = max(0.02, $0); set(q) }),
                        units: units, help: "How far apart along the blank the tool is dropped onto the model; smaller is truer but makes longer G-code")
            OptionalRateField(title: "Angle step", value: Binding(get: { p.angleStep }, set: { var q = p; q.angleStep = $0; set(q) }), unit: "°",
                              prompt: extent.map { String(format: "%.2f", p.sampleSpacing / max($0.radius + p.allowance, 1) * 180 / .pi) } ?? "",
                              help: "How far apart round the blank the tool is dropped; empty: the sample spacing at the model's largest radius")
        }
        Section {
            LengthField(title: "Pass depth", mm: Binding(get: { p.passDepth(tool) }, set: { var q = p; q.passDepth = max(0.05, $0); set(q) }),
                        units: units, help: "Deepest cut in one pass; where the model is deeper below the stock, layers cut down to it first")
            PercentField(title: "Layer stepover", fraction: Binding(get: { p.layerStepoverFraction ?? RotaryFinishParams.defaultLayerStepover },
                                                                   set: { var q = p; q.layerStepoverFraction = $0; set(q) }))
        } header: {
            Text("Layers")
        } footer: {
            Text(turning
                 ? "The bit follows the turned surface all the way round as the blank turns, never closer than the profile allows. Where the part is deeper than the pass depth below what's left, layers cut down to it first."
                 : "A ball nose follows the model all the way round as the blank turns, never closer than the model allows. Where it's deeper than the pass depth below the stock, layers no closer to the axis than each layer's radius cut down to it first. Run a Rounding first on a square bar.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A V-carve's detail V-bit (#177): a finer V-bit cut after the main one, following its walls. The picker offers the
/// library's V-bits and engraving bits no blunter than the main bit (`ToolLibrary.detailCandidates(for:)`), and the line
/// under it says what it sharpens or why it can't (`VCarveDetailHelp`). An inlay or rotary stock can't have one: the
/// rows then show only a chosen bit, with the reason and a way to remove it.
struct DetailBitRows: View {
    let params: VCarveParams
    let tool: Tool
    let rotary: Bool
    let units: LengthUnit
    let set: (VCarveParams) -> Void
    @Environment(ToolLibraryStore.self) private var library

    private var candidates: [Tool] { ToolLibrary(tools: library.tools).detailCandidates(for: tool) }

    private func choose(_ id: UUID?) {
        var q = params
        q.detailTool = id.flatMap { id in library.tool(id: id) ?? (params.detailTool?.id == id ? params.detailTool : nil) }
        set(q)
    }

    var body: some View {
        let detail = params.detailTool
        let refusal: String? = params.inlay != nil
            ? "An inlay can't have a detail bit: its plug and pocket are cut with the same bit so their walls meet."
            : rotary ? "A detail V-bit can't be used on rotary stock yet (#281)." : nil
        if let refusal {
            if let detail {
                LabeledContent("Detail V-bit") {
                    HStack {
                        Text("T\(detail.number) \(detail.name)")
                        Button("Remove") { choose(nil) }.controlSize(.small)
                    }
                }
                Label(refusal + " Remove it.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
            } else if params.inlay == nil {
                Picker("Detail V-bit", selection: .constant(UUID?.none)) { Text("None").tag(UUID?.none) }
                    .disabled(true)
                Text(refusal)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Picker("Detail V-bit", selection: Binding(get: { detail?.id }, set: { choose($0) })) {
                Text("None").tag(UUID?.none)
                if let detail, !candidates.contains(where: { $0.id == detail.id }) {
                    let copy = library.tool(id: detail.id) == nil ? " (project copy)" : ""
                    Text("T\(detail.number) \(detail.name)\(copy)").tag(Optional(detail.id))
                }
                ForEach(candidates) { t in Text("T\(t.number) \(t.name)").tag(Optional(t.id)) }
            }
            .help("A finer V-bit cut after this one, that sharpens the corners and groove bottoms its tip leaves")
            if tool.shape.isTapered {
                let help = VCarveDetailHelp.line(main: tool, detail: detail, units: units)
                if help.isProblem {
                    Label(help.text, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(help.text)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if detail == nil, candidates.isEmpty {
                    Text("The library has no V-bit or engraving bit as sharp as \(tool.name); add one in the Tool Library.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else if detail != nil {
                Label("The detail bit is only used with a V-bit or engraving bit as the main bit; \(tool.name) is \(tool.shape.withArticle).",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// How a V-bit clears flats itself: rings, or raster lines with a stepover and an angle, and the ridges that leaves.
struct FlatClearingRows: View {
    let params: VCarveParams
    let tool: Tool
    let units: LengthUnit
    let set: (VCarveParams) -> Void

    private func len(_ mm: Double) -> String { "\(units.format(mm, decimals: 3)) \(units.symbol)" }

    var body: some View {
        Picker("V-bit clears flats in", selection: Binding(get: { params.flatRaster != nil }, set: { raster in
            var q = params
            q.flatRaster = raster ? VCarveRaster() : nil
            set(q)
        })) {
            Text("Rings").tag(false)
            Text("Raster").tag(true)
        }
        .pickerStyle(.segmented)
        .help("Offset rings follow the flat's outline; raster lines run straight across it, which suits large flats")
        if let raster = params.flatRaster {
            let auto = params.vBitRasterSpacing(tool)
            OptionalLengthField(title: "Stepover", mm: Binding(get: { raster.stepover }, set: { v in
                var q = params
                q.flatRaster?.stepover = v
                set(q)
            }), units: units, prompt: units.fromMM(auto).formatted(.number.precision(.fractionLength(0...max(3, units.displayDecimals)))),
                                help: "Distance between the lines. Empty: the automatic stepover, which keeps the ridges between them as low as the rings'")
            NumberField(title: "Raster angle", value: Binding(get: { raster.angle }, set: { v in
                var q = params
                q.flatRaster?.angle = v
                set(q)
            }), suffix: "°", decimals: 1)
            let ridge = VCarveParams.vBitRidge(tool, spacing: params.vBitRasterStepover(tool))
            LabeledContent("Ridge height", value: len(ridge))
            if ridge > params.vBitRasterRidge + 1e-6 {
                Label("Taller than the \(len(params.vBitRasterRidge)) the automatic stepover keeps to", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            LabeledContent("Ring spacing", value: len(params.vBitClearingSpacing(tool)))
        }
    }
}

/// A V-carve's inlay role: none, the pocket (female) or the plug (male), with the plug's settings (Vectric's pocket
/// depth, glue gap and surface clearance) and the depths they give. Each side shows the other's, and offers to bring
/// the settings they share (P, the V-bit, the clearance tool) in line when they differ.
struct InlaySection: View {
    let params: VCarveParams
    @Binding var op: CAMOperation
    let project: Project
    let units: LengthUnit
    let set: (VCarveParams) -> Void
    var updateOperation: (CAMOperation) -> Void = { _ in }
    var select: (UUID) -> Void = { _ in }

    enum Choice: String, CaseIterable, Identifiable {
        case none, pocket, plug
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    private func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }

    /// The pocket this plug goes into, and its flat depth.
    private var pocket: (op: CAMOperation, flat: Double?)? {
        guard let p = project.inlayPocket(for: op), case let .vcarve(q) = p.kind else { return nil }
        return (p, q.flatDepth)
    }

    private func choose(_ choice: Choice) {
        var q = params
        switch choice {
        case .none:
            q.inlay = nil
        case .pocket:
            // An inlay is cut with one V-bit on each side, so their walls meet: no detail bit (the engine refuses one).
            q.detailTool = nil
            q.inlay = VCarveInlay(role: .pocket)
            q.flatDepth = q.flatDepth ?? VCarveInlay.defaultPocketDepth
        case .plug:
            // A plug and its pocket are cut with the same bit only: no detail bit (the engine refuses one).
            q.detailTool = nil
            var inlay = params.inlay ?? VCarveInlay(role: .plug)
            inlay.role = .plug
            // Start from settings that seat in this project's pocket, cut with its bit.
            if let pocket {
                if let flat = pocket.flat { inlay.pocketDepth = flat }
                if !pocket.op.tool.isSameBit(as: op.tool) { op.tool = pocket.op.tool }
                if case let .vcarve(pq) = pocket.op.kind, q.clearanceTool == nil { q.clearanceTool = pq.clearanceTool }
            }
            q.inlay = inlay
        }
        set(q)
    }

    private func value(_ key: WritableKeyPath<VCarveInlay, Double>, minimum: Double) -> Binding<Double> {
        Binding(get: { params.inlay?[keyPath: key] ?? 0 }, set: { v in
            var q = params
            q.inlay?[keyPath: key] = max(minimum, v)
            set(q)
        })
    }

    var body: some View {
        Section("Inlay") {
            Picker("Inlay", selection: Binding(get: {
                switch params.inlay?.role {
                case .pocket: Choice.pocket
                case .plug: Choice.plug
                case nil: Choice.none
                }
            }, set: choose)) {
                ForEach(Choice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if let inlay = params.inlay {
                ForEach(project.inlayPartners(of: op)) { partner in
                    PartnerRow(op: $op, partner: partner, units: units, update: updateOperation, select: select)
                }
                switch inlay.role {
                case .pocket:
                    pocketSettings
                case .plug:
                    plugSettings(inlay)
                }
            }
        }
    }

    @ViewBuilder
    private var pocketSettings: some View {
        let plugs = project.inlayPartners(of: op)
        if plugs.isEmpty {
            Text("The pocket for a V-carve inlay: an ordinary V-carve to its flat depth. Make the plug with a second V-carve set to Plug, using the same V-bit and this flat depth as its pocket depth, or make both together with Add Toolpath ▸ Inlay….")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            ForEach(plugs) { plug in
                if case let .vcarve(q) = plug.kind, let inlay = q.inlay {
                    LabeledContent("“\(plug.name)”", value: "glue gap \(len(inlay.glueGap)), surface clearance \(len(inlay.surfaceClearance))")
                }
            }
            Text("The pocket for a V-carve inlay: an ordinary V-carve to its flat depth. Its plug's glue gap and surface clearance are set on the plug.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func plugSettings(_ inlay: VCarveInlay) -> some View {
        LengthField(title: "Pocket depth", mm: value(\.pocketDepth, minimum: 0.01), units: units,
                    help: "The flat depth of the V-carve pocket this plug goes into")
        LengthField(title: "Glue gap", mm: value(\.glueGap, minimum: 0), units: units,
                    help: "The gap left between the plug's face and the pocket's floor, for glue")
        LengthField(title: "Surface clearance", mm: value(\.surfaceClearance, minimum: 0.01), units: units,
                    help: "How far the plug board stays above the pocket board when the walls meet: room to clamp it in, and the waste you saw or plane off")
        Picker("Boundary", selection: Binding(get: { inlay.boundary }, set: { b in var q = params; q.inlay?.boundary = b; set(q) })) {
            ForEach(VCarveInlay.Boundary.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .help("Where the carving round the design stops: a margin round it, a closed vector selected round it with the design, or the edges of the plug board")
        switch inlay.boundary {
        case .vector:
            if let boundary = project.plugBoundary(for: op) {
                LabeledContent("Boundary vector", value: boundary.name)
            } else {
                Label("Select a closed vector round the design with it; until then the margin is used.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
                LengthField(title: "Boundary margin", mm: value(\.boundaryMargin, minimum: 0.1), units: units,
                            help: "How far past the design the plug is carved")
            }
        case .margin:
            LengthField(title: "Boundary margin", mm: value(\.boundaryMargin, minimum: 0.1), units: units,
                        help: "How far past the design the plug is carved")
        case .board:
            BoardSizeRows(size: Binding(get: { inlay.boardSize }, set: { v in var q = params; q.inlay?.boardSize = v; set(q) }),
                          stock: project.stock, units: units, placed: inlay.boardSize == nil ? nil : project.plugBoard(for: op))
        }
        LabeledContent("Start depth", value: len(inlay.plugStartDepth))
        LabeledContent("Cut depth", value: len(inlay.plugCutDepth))
        Text(inlay.boundary == .board
             ? "Carves the whole plug board, right out to its edges, around the design mirrored left to right, so the design stands proud. Turned over, it goes into the pocket until the walls meet, with the glue gap under its face: start depth = pocket depth − glue gap. Cut it from its own board with the same V-bit as the pocket, glue it in and plane it flush."
             : "Carves around the design, mirrored left to right, so the design stands proud. Turned over, it goes into the pocket until the walls meet, with the glue gap under its face: start depth = pocket depth − glue gap. Cut it from its own board with the same V-bit as the pocket, saw it free inside the carved band, glue it in and plane it flush.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The other side of an inlay, and when the settings the two share differ, what differs and buttons to bring either
/// side in line with the other.
struct PartnerRow: View {
    @Binding var op: CAMOperation
    let partner: CAMOperation
    let units: LengthUnit
    let update: (CAMOperation) -> Void
    let select: (UUID) -> Void

    private func len(_ mm: Double?) -> String { mm.map { "\(units.format($0)) \(units.symbol)" } ?? "no flat depth" }
    private func bit(_ t: Tool) -> String { "T\(t.number) \(t.name)" }

    private var isPlug: Bool { if case let .vcarve(p) = op.kind { p.isPlug } else { false } }

    var body: some View {
        let differences = op.inlayDifferences(from: partner)
        LabeledContent(isPlug ? "Its pocket" : "Its plug") {
            Button("“\(partner.name)”") { select(partner.id) }
                .buttonStyle(.link)
                .help("Select it")
        }
        if !differences.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("Doesn't match “\(partner.name)”: " + differences.map(describe).joined(separator: "; ") + ".",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Update “\(partner.name)”") { update(op.inlayPartnerMatched(partner)) }
                        .help("Give “\(partner.name)” this toolpath's pocket depth and V-bit")
                    Button("Match It") { op = partner.inlayPartnerMatched(op) }
                        .help("Take “\(partner.name)”'s pocket depth and V-bit for this toolpath")
                }
                .controlSize(.small)
            }
        }
        if let tools = op.inlayClearanceTools(differingFrom: partner) {
            Text("Flats cleared with \(clearing(tools.mine)) here and \(clearing(tools.theirs)) in “\(partner.name)”: "
                 + "each side can use whichever is quickest for it, since the end mill doesn't affect the fit.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func clearing(_ t: Tool?) -> String { t.map(bit) ?? "the V-bit" }

    private func describe(_ d: InlayDifference) -> String {
        switch d {
        case let .pocketDepth(mine, theirs):
            let this = isPlug ? "pocket depth" : "flat depth", that = isPlug ? "its flat depth" : "its pocket depth"
            return "\(this) \(len(mine)), \(that) \(len(theirs))"
        case .bit:
            return "this uses \(bit(op.tool)), it uses \(bit(partner.tool))"
        }
    }
}

/// A flat 3D roughing or finishing's read-only Tabs line: the cut-out whose tabs it leaves strips under, or why it holds
/// its whole floor instead (`HoldingTabs.summary`). Nothing when it has nothing to hold.
struct HoldingTabsLine: View {
    let op: CAMOperation
    let project: Project

    var body: some View {
        if let line = HoldingTabs.summary(for: op, in: project) {
            LabeledContent("Tabs") {
                Text(line).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Explains the "Selected vectors" boundary and offers a way back to the automatic margin.
struct BoundaryNote: View {
    let automatic: Bool
    let reset: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Stays inside the closed vectors in this toolpath's shapes (select the model with the cut-out outline).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !automatic {
                Spacer(minLength: 4)
                Button("Automatic", action: reset).controlSize(.small)
            }
        }
    }
}

/// What each 3D finishing strategy does, for the inspector.
func finishingNote(_ strategy: Finish3DStrategy) -> String {
    switch strategy {
    case .raster:
        "Raster passes that follow the model surface; a ball-nose bit gives the smoothest result."
    case .waterline:
        "Constant-Z loops round the model from the top down, best on steep walls. The loops lie flat, so they fit as arcs."
    case .steepShallow:
        "Waterline loops on slopes steeper than the steep angle and raster rows on the rest, overlapping a little, so the scallop stays about the same on both."
    case .pencil:
        "One pass along each concave crease, where the bit touches two faces at once. Run it with a smaller ball nose after the main finish."
    case .rest:
        "Finishes only where the larger bits of the toolpaths it follows couldn't reach: crevices, serifs and tight valleys. Use a smaller ball or tapered ball nose after the main finish."
    case .constantScallop:
        "Passes the same distance apart along the surface, from the boundary inward, so the scallop stays even on steep and shallow ground alike. Best on reliefs with mixed slopes."
    case .spiral:
        "A spiral from the centre out to the boundary, one continuous cut inside a round one. Suits round, shallow work: coins, domes, rosettes and clock faces."
    case .radial:
        "Spokes from the centre out to the boundary, every other one stopping short near the centre so they don't crowd. Suits round work with features that radiate from the middle."
    }
}

/// Theoretical scallop (cusp) height left between parallel passes of a ball-ended tool on a flat surface.
func scallop(tool: Tool, stepover: Double) -> Double { tool.scallopHeight(stepover: stepover) }

func formatDuration(_ seconds: Double) -> String { DurationFormat.duration(seconds) }

struct DepthSection: View {
    @Binding var depth: DepthSettings
    let tool: Tool
    let stock: Stock
    let units: LengthUnit
    /// The pass depth when none is set; nil = the tool's stepdown.
    var defaultPassDepth: Double? = nil
    var passHelp: String? = nil
    /// The toolpath cuts a floor made from a 3D model (#180), so its depth can follow the model's.
    var canFollowModel = false

    var body: some View {
        let step = defaultPassDepth ?? tool.cutting.stepdown
        Section("Depth") {
            LengthField(title: "Start depth", mm: $depth.startDepth, units: units, minimum: 0)
            if canFollowModel || depth.followsModel == true {
                // A pocket of a floor made from a 3D model (#180): its depth is the floor's, set from the model.
                Toggle("Follows the 3D model's depth", isOn: Binding(get: { depth.followsModel == true },
                                                                     set: { depth.followsModel = $0 ? true : nil }))
                    .help("The cut depth is the floor's, worked out from the model each time; turn this off to set another depth")
            }
            MaterialDepthRows(title: "Cut depth",
                              value: Binding(get: { MaterialDepthValue(depth: depth.cutDepth, fromBottom: depth.fromBottom) },
                                             set: { var d = depth; d.cutDepth = max(0.01, $0.depth); d.fromBottom = $0.fromBottom; depth = d }),
                              stock: stock, units: units)
                .disabled(depth.followsModel == true)
            LengthField(title: "Pass depth", mm: Binding(get: { depth.passDepth ?? step }, set: { depth.passDepth = max(0.05, $0) }),
                        units: units, help: passHelp ?? "Defaults to the tool's stepdown")
            let passes = depth.passLevels(toolStepdown: step, firstPassMinimum: tool.firstPassMinimum).count
            if tool.hasUndercut {
                // A dovetail (or a form bit that narrows going up) can't step down: see `ProfileGenerator`.
                LabeledContent("Passes", value: "1, at full depth")
                    .help("The bit is wider at its tip than above it, so stepping down would cut into the wall above each pass")
            } else {
                LabeledContent("Passes", value: "\(passes)")
            }
            if depth.cutDepth > stock.thickness + 0.04.inch {
                Label("Deeper than the material (\(units.format(stock.thickness)) \(units.symbol))", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
            }
            if depth.cutDepth > tool.fluteLength {
                Label("Deeper than the tool's cutting length", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
            }
        }
    }
}

struct EntrySection: View {
    @Binding var entry: EntrySettings
    let units: LengthUnit

    var body: some View {
        Section("Entry") {
            Picker("Entry", selection: $entry.kind) {
                ForEach(EntryKind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if entry.kind == .ramp {
                LengthField(title: "Ramp length", mm: $entry.rampLength, units: units, minimum: 1)
            }
        }
    }
}

/// Lead-in and lead-out moves for a profile's closed loops.
struct LeadsSection: View {
    @Binding var leads: LeadSettings?
    let side: CutSide
    let tool: Tool
    let units: LengthUnit

    enum Choice: String, CaseIterable, Identifiable {
        case none, arc, line
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    private func value<T>(_ key: WritableKeyPath<LeadSettings, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { leads?[keyPath: key] ?? fallback }, set: { leads?[keyPath: key] = $0 })
    }

    var body: some View {
        Section("Leads") {
            if side == .on {
                Text("Leads need an inside or outside cut.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Lead", selection: Binding(get: { leads.map { $0.kind == .arc ? Choice.arc : .line } ?? .none }, set: { choice in
                    switch choice {
                    case .none: leads = nil
                    case .arc, .line:
                        // New leads start at the bit's diameter.
                        var l = leads ?? LeadSettings(radius: tool.diameter, length: tool.diameter)
                        l.kind = choice == .arc ? .arc : .line
                        leads = l
                    }
                })) {
                    ForEach(Choice.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if let l = leads {
                    if l.kind == .arc {
                        LengthField(title: "Radius", mm: value(\.radius, tool.diameter), units: units, help: "Radius of the arc onto the cut",
                                    minimum: 0.1)
                        NumberField(title: "Sweep", value: value(\.sweep, 90), suffix: "°", decimals: 0, range: 15...180)
                            .help("How far round the arc turns onto the cut")
                    } else {
                        LengthField(title: "Length", mm: value(\.length, tool.diameter), units: units, minimum: 0.1)
                        NumberField(title: "Angle", value: value(\.angle, 45), suffix: "°", decimals: 0, range: 10...90)
                            .help("Angle between the lead and the cut; 90° comes in square to it")
                    }
                    Toggle("Lead out", isOn: value(\.leadOut, true))
                    LengthField(title: "Overlap", mm: value(\.overlap, 0), units: units,
                                help: "How far the last lap runs past its start before leading out, to hide the seam", minimum: 0)
                    Text("Each loop starts and ends with a short move in the waste, so the bit never plunges or stops against the finished edge. Ramps run along the lead.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Dogbone and T-bone relief for inside corners.
struct CornersSection: View {
    @Binding var relief: CornerReliefSettings?
    /// False for "On" profiles, which have no waste side.
    let available: Bool

    enum Choice: String, CaseIterable, Identifiable {
        case rounded, dogbone, tBone
        var id: String { rawValue }
        var label: String {
            switch self {
            case .rounded: "Rounded"
            case .dogbone: "Dogbone"
            case .tBone: "T-bone"
            }
        }
    }

    var body: some View {
        Section("Corners") {
            if !available {
                Text("Corner reliefs need an inside or outside cut.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Inside corners", selection: Binding(get: {
                    relief.map { $0.style == .dogbone ? Choice.dogbone : .tBone } ?? .rounded
                }, set: { choice in
                    switch choice {
                    case .rounded: relief = nil
                    case .dogbone, .tBone:
                        var r = relief ?? CornerReliefSettings()
                        r.style = choice == .dogbone ? .dogbone : .tBone
                        relief = r
                    }
                })) {
                    ForEach(Choice.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if let r = relief {
                    if r.style == .tBone {
                        Picker("T-bone side", selection: Binding(get: { r.tBoneSide }, set: { relief?.tBoneSide = $0 })) {
                            ForEach(TBoneSide.allCases) { Text($0.label).tag($0) }
                        }
                    }
                    NumberField(title: "Corners up to", value: Binding(get: { r.maxCornerAngle }, set: { relief?.maxCornerAngle = $0 }),
                                suffix: "°", decimals: 0, range: 10...170)
                        .help("A square corner is 90°. Flatter corners are left rounded.")
                    Toggle("Leave off reliefs that cut into other parts",
                           isOn: Binding(get: { r.avoidsOtherParts }, set: { relief?.avoidsOtherParts = $0 }))
                        .help("A relief that would cut into a part another toolpath cuts (through a thin wall between them) is left off. "
                            + "Either way it's marked in orange on the canvas and listed under Checks.")
                    if let n = r.overrides?.count, n > 0 {
                        HStack {
                            Text("\(n) corner\(n == 1 ? "" : "s") set on the canvas")
                            Spacer()
                            Button("Reset") { relief?.overrides = nil }
                                .controlSize(.small)
                                .help("Put every corner back to this toolpath's setting")
                        }
                    }
                    Text("Click a corner's circle on the canvas to change that corner: dogbone, T-bone into either side, or none. Right-click it for the choices, and to see why a corner is marked in orange.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Cuts just past each inside corner the bit can't reach, so square parts fit. A dogbone cuts into the corner; a T-bone cuts into one side only, which is easier to hide and better for slots about as wide as the bit.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Rest machining for a pocket: a larger end mill clears it first, and this toolpath's tool only cuts what that
/// one can't reach.
/// The Pocket section's rows for adaptive clearing: the optimal load and the minimum loop radius, with what the
/// machine's acceleration lets loops that tight run at.
struct AdaptiveRows: View {
    let settings: AdaptiveSettings
    let tool: Tool
    let machine: MachineProfile
    let units: LengthUnit
    let set: (AdaptiveSettings) -> Void

    var body: some View {
        let s = settings
        let radius = s.loopRadius(tool: tool, feed: tool.cutting.feedRate, machine: machine)
        let cap = AdaptiveSettings.loopFeedCap(radius: radius, machine: machine)
        let feed = { (mm: Double) in
            "\(units.fromMM(mm).formatted(.number.precision(.fractionLength(0)))) \(units.feedSymbol)"
        }
        NumberField(title: "Optimal load", value: Binding(get: { s.load * 100 }, set: { v in
            var a = s
            a.optimalLoad = min(max(v / 100, AdaptiveSettings.loadRange.lowerBound), AdaptiveSettings.loadRange.upperBound)
            set(a)
        }), suffix: "%", decimals: 0)
        .help("The share of the bit's width it cuts, held all the way. 10–15% suits a full-depth cut in hardwood or MDF")
        LabeledContent("Cut width", value: "\(units.format(s.load * tool.diameter, decimals: units == .inch ? 4 : 2)) \(units.symbol)")
        LengthField(title: "Min loop radius", mm: Binding(get: { radius }, set: { v in
            var a = s
            a.minimumLoopRadius = max(0.05, v)
            set(a)
        }), units: units, help: "The tightest the loops and links between cuts turn. Automatic: what lets the feed run at full speed "
            + "with this machine's acceleration, between a quarter of the bit's diameter and twice it")
        if s.minimumLoopRadius != nil {
            Button("Automatic loop radius") {
                var a = s
                a.minimumLoopRadius = nil
                set(a)
            }
            .controlSize(.small)
        }
        if cap < 0.95 * tool.cutting.feedRate {
            Label("Loops this tight run at up to \(feed(cap)) with this machine's acceleration, below the \(feed(tool.cutting.feedRate)) feed",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Loops this tight can run at up to \(feed(cap)) with this machine's acceleration.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct RestMachiningSection: View {
    @Binding var params: PocketParams
    let tool: Tool
    let units: LengthUnit
    /// With rest from earlier toolpaths on: what it follows.
    var earlier: RestMachining.References? = nil
    /// What's left for this toolpath's bit, from the last generation (nil when unknown).
    var left: [Polyline]? = nil
    @Environment(ToolLibraryStore.self) private var library

    /// Flat-bottomed bits that can clear a pocket floor.
    private var flatTools: [Tool] { library.tools.filter { $0.shape == .flatEndMill || $0.shape == .surfacing } }

    /// The end mill the toggle picks (`ToolLibrary.clearanceTool(for:)`); nil when none is larger than this toolpath's.
    private var suggested: Tool? { ToolLibrary(tools: library.tools).clearanceTool(for: tool) }

    var body: some View {
        Section("Rest machining") {
            Toggle("Clear with a larger tool first", isOn: Binding(get: { params.clearanceTool != nil }, set: { on in
                params.clearanceTool = on ? suggested : nil
            }))
            .disabled(params.clearanceTool == nil && suggested == nil)
            if let large = params.clearanceTool {
                let inLibrary = flatTools.contains { $0.id == large.id }
                Picker("Larger tool", selection: Binding(get: { large.id }, set: { id in
                    if let t = library.tool(id: id) { params.clearanceTool = t }
                })) {
                    if !inLibrary { Text("T\(large.number) \(large.name) (project copy)").tag(large.id) }
                    ForEach(flatTools) { t in Text("T\(t.number) \(t.name)").tag(t.id) }
                }
                let leave = params.allowance + PocketParams.restMargin(for: tool)
                if large.diameter > tool.diameter + 1e-6 {
                    Text("\(large.name) clears the pocket first with its own stepover, pass depth and feeds, leaving "
                        + "\(units.format(leave)) \(units.symbol) on the walls. \(tool.name) then cuts only the corners and narrow parts "
                        + "the larger bit can't reach, and the final pass round the walls. Toolpaths next to each other that clear "
                        + "with the same bit share its tool change.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Choose a tool larger than this toolpath's \(tool.name).")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            } else if suggested == nil {
                Text("No end mill larger than this toolpath's \(tool.name) in the library; add one in the Tool Library to clear with it first.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Clears the bulk with a big bit and sends this toolpath's bit only where the big one can't reach.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Rest from earlier toolpaths", isOn: Binding(get: { params.restsFromEarlier }, set: { params.restFromEarlier = $0 ? true : nil }))
                .help("Cut only what the pocket toolpaths before this one, with larger bits on the same shapes, couldn't reach")
            if let earlier {
                if earlier.operations.isEmpty {
                    Text(earlier.warnings.last ?? "")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else {
                    LabeledContent("Follows", value: earlier.operations.map { "\($0.name) (T\($0.tool.number))" }.joined(separator: ", "))
                    if let left {
                        let area = Region.nest(left).reduce(0) { $0 + $1.area }
                        let a = units == .inch ? area / (25.4 * 25.4) : area
                        LabeledContent("Left to cut", value: left.isEmpty ? "Nothing"
                            : "\(a.formatted(.number.precision(.fractionLength(units == .inch ? 3 : 1)))) \(units.symbol)²")
                    }
                    Text("\(tool.name) cuts only the corners and narrow parts those bits couldn't reach, and the walls there. "
                        + "The areas are shaded on the canvas.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// 3D rest finishing's settings: which toolpaths it follows, the tolerance and margin, and the pencil pass.
struct RestFinishSection: View {
    let params: Finish3DParams
    let op: CAMOperation
    let project: Project
    let units: LengthUnit
    /// The rest areas from the last generation (nil when unknown).
    let areas: [Polyline]?
    let set: (Finish3DParams) -> Void

    private var rest: RestSettings { params.rest ?? .defaults(for: units) }

    private func update(_ change: (inout RestSettings) -> Void) {
        var q = params
        var r = rest
        change(&r)
        q.rest = r
        set(q)
    }

    var body: some View {
        let refs = RestMachining.references(for: op, in: project)
        Section("Rest") {
            Toggle("Follow earlier finishes automatically", isOn: Binding(get: { rest.references == nil }, set: { automatic in
                update { $0.references = automatic ? nil : refs.operations.map(\.id) }
            }))
            .help("Every enabled 3D finishing toolpath before this one on the same model, with a larger bit")
            if rest.references == nil {
                LabeledContent("Follows", value: refs.operations.isEmpty ? "None"
                    : refs.operations.map { "\($0.name) (T\($0.tool.number))" }.joined(separator: ", "))
            } else {
                let candidates = RestMachining.candidates(for: op, in: project)
                if candidates.isEmpty {
                    Text("No other 3D finishing toolpath finishes this model.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(candidates) { c in
                    Toggle("\(c.name) (T\(c.tool.number) \(c.tool.name))", isOn: Binding(get: { rest.references?.contains(c.id) == true }, set: { on in
                        update { r in
                            var ids = r.references ?? []
                            ids.removeAll { $0 == c.id }
                            if on { ids.append(c.id) }
                            r.references = ids
                        }
                    }))
                }
            }
            LengthField(title: "Rest tolerance", mm: Binding(get: { rest.tolerance }, set: { v in update { $0.tolerance = max(0.001, v) } }),
                        units: units, help: "Material thicker than this, square to the surface, counts as left over")
            LengthField(title: "Margin", mm: Binding(get: { rest.margin }, set: { v in update { $0.margin = max(0, v) } }), units: units,
                        help: "How far each rest area is grown, so the passes run a little onto the finished surface round it")
            Toggle("Pencil pass along creases", isOn: Binding(get: { rest.pencil }, set: { v in update { $0.pencil = v } }))
                .help("After the raster, one pass along each concave crease inside the rest areas")
            if let areas {
                let area = Region.nest(areas).reduce(0) { $0 + $1.area }
                let a = units == .inch ? area / (25.4 * 25.4) : area
                let count = Region.nest(areas).count
                LabeledContent("Rest areas", value: areas.isEmpty ? "Nothing left"
                    : "\(count) area\(count == 1 ? "" : "s"), \(a.formatted(.number.precision(.fractionLength(units == .inch ? 3 : 1)))) \(units.symbol)²")
            }
            ForEach(Array((refs.warnings + (refs.refusal.map { [$0] } ?? [])).enumerated()), id: \.offset) { _, w in
                Text(w).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Works out where each reference's bit couldn't reach (its own scallops don't count) and rasters only there, at the raster "
                + "angle, with links above the model. The areas are shaded on the canvas.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Tool choice plus the operation's own copy of feeds and speeds.
struct ToolSection: View {
    @Binding var tool: Tool
    let units: LengthUnit
    let library: ToolLibraryStore
    var material: MaterialKind = .plywood
    var machine: MachineProfile = .avidPRO6060
    /// The toolpath's kind: the picker lists only the bits it can cut with (`OperationKind.refusal(for:)`), and the
    /// chip-load chart is read at the diameter that cuts at its depth.
    var kind: OperationKind? = nil
    /// Profiles and pockets: the operation's "Adjust feeds for load" (nil hides it).
    var loadFeeds: Binding<Bool?>? = nil
    /// On a wrapped rotary job, where feeds are inverse time and don't follow the load.
    var wrapped = false
    /// An adaptive pocket's optimal load (a share of the diameter), which thins the chip.
    var radialLoad: Double? = nil
    /// An adaptive pocket's loop feed limit, mm/min.
    var loopFeedLimit: Double? = nil
    /// The material's thickness: an edge profile's passes are worked out against an edge that tall.
    var thickness: Double = 0
    /// The operation's Spindle setting: the tool's RPM or Automatic (nil hides it).
    var spindleSpeed: Binding<SpindleSpeedMode?>? = nil
    /// The speed Automatic picked for the toolpath, from the last generated job.
    var automatic: AutomaticSpindle? = nil

    private var isAutomatic: Bool { spindleSpeed?.wrappedValue == .automatic }

    /// An edge profile's heaviest pass, mm²: its cross-section sets the recommended feed rather than a full pass's.
    private var passCrossSection: Double? {
        guard case let .edgeProfile(p)? = kind else { return nil }
        let lap = p.plan(tool: tool, thickness: thickness).largestLap
        return lap > 1e-9 ? lap : nil
    }

    var body: some View {
        Section("Tool") {
            let match = library.tools.first { $0.id == tool.id } ?? library.tools.first { $0.number == tool.number && $0.name == tool.name }
            Picker("Tool", selection: Binding(get: { match?.id }, set: { id in
                if let id, let t = library.tool(id: id) { tool = t }
            })) {
                if match == nil {
                    Text("T\(tool.number) \(tool.name) (project copy)").tag(UUID?.none)
                }
                ForEach(library.tools.filter { $0.id == match?.id || kind?.refusal(for: $0) == nil }) { t in
                    Text("T\(t.number) \(t.name)").tag(Optional(t.id))
                }
            }
            if let why = kind?.refusal(for: tool) {
                Label(why, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .center, spacing: 12) {
                ToolShapeView(tool: tool, units: units).frame(width: 140, height: 150)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.shape.label).font(.headline)
                    Text("\(tool.fluteCount) flute \(tool.fluteDirection.label.lowercased())")
                    if tool.shape.isTapered { Text("\(Int(tool.includedAngle))° included") }
                    let detail = tool.shapeDetail { "\(units.format($0)) \(units.symbol)" }
                    if !detail.isEmpty {
                        Text(detail.trimmingCharacters(in: CharacterSet(charactersIn: " ()"))).fixedSize(horizontal: false, vertical: true)
                    }
                    // At the speed that will be posted, as the Chip load row is.
                    let autoRPM = isAutomatic ? automatic?.rpm : nil
                    let chip = ChipLoad.feedPerTooth(tool, machine: machine, automaticRPM: autoRPM)
                    Text("Chip load \(units.format(chip, decimals: 4)) \(units.symbol)"
                        + (autoRPM.map { " at \(Int($0.rounded()).formatted()) RPM" } ?? ""))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                Spacer(minLength: 0)
            }
            if let spindleSpeed, ChipLoad.applies(to: tool) || isAutomatic {
                Picker("Spindle", selection: Binding(get: { spindleSpeed.wrappedValue ?? .tool },
                                                     set: { spindleSpeed.wrappedValue = $0 == .tool ? nil : $0 })) {
                    ForEach(SpindleSpeedMode.allCases) { Text($0.label).tag($0) }
                }
                .help("Automatic picks this toolpath's spindle speed to put the chip in the chart's range at the feed the "
                    + "machine reaches, within the spindle's range and the bit's speed limit")
                NumberField(title: isAutomatic ? "Tool's RPM" : "RPM", value: $tool.cutting.spindleRPM, suffix: "RPM", decimals: 0,
                            range: 1000...60000)
                if isAutomatic { AutomaticSpindleRows(result: automatic, tool: tool, units: units) }
            } else {
                NumberField(title: "Spindle", value: $tool.cutting.spindleRPM, suffix: "RPM", decimals: 0, range: 1000...60000)
            }
            FeedField(title: "Feed", mmPerMin: $tool.cutting.feedRate, units: units)
            FeedField(title: "Plunge", mmPerMin: $tool.cutting.plungeRate, units: units)
            if let loadFeeds { LoadFeedsToggle(on: loadFeeds, tool: tool, wrapped: wrapped) }
            LengthField(title: "Stepdown", mm: $tool.cutting.stepdown, units: units, minimum: 0.05)
            PercentField(title: tool.shape == .taperedBallNose ? "Stepover (of tip)" : "Stepover", fraction: $tool.cutting.stepoverFraction)
            if ChipLoad.applies(to: tool) {
                ChipLoadRow(tool: $tool, material: material, machine: machine, units: units, radialLoad: radialLoad,
                            loopFeedLimit: loopFeedLimit, depth: kind?.requestedDepth, crossSection: passCrossSection,
                            passDepth: kind?.deepestPass(tool),
                            automaticRPM: isAutomatic ? automatic?.rpm : nil)
            }
        }
    }
}

/// Spindle ▸ Automatic: the speed picked for the toolpath and why, or that it's picked when the job is next generated,
/// or, for a bit no chart covers, that it keeps the tool's RPM.
struct AutomaticSpindleRows: View {
    let result: AutomaticSpindle?
    let tool: Tool
    let units: LengthUnit

    var body: some View {
        if let keeps = AutomaticSpindle.keepsToolRPMNote(for: tool) {
            Text(keeps).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let result {
            LabeledContent("Automatic", value: "\(Int(result.rpm.rounded()).formatted()) RPM")
            Text(result.reason(units)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let warning = result.warning(units) {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("The speed is picked when the toolpaths are generated.").font(.caption).foregroundStyle(.secondary)
        }
        if AutomaticSpindle.keepsToolRPMNote(for: tool) == nil {
            Text("From the chip-load chart, not yet calibrated on your machine: one speed for the whole toolpath, written at its start.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Chip load against the chart for the job's material, with a one-click recommendation.
struct ChipLoadRow: View {
    @Binding var tool: Tool
    let material: MaterialKind
    let machine: MachineProfile
    let units: LengthUnit
    /// An adaptive pocket's optimal load: the chip is thinner than the feed per tooth.
    var radialLoad: Double? = nil
    /// An adaptive pocket's loop feed limit (mm/min): the recommended feed keeps to it, slowing the spindle instead.
    var loopFeedLimit: Double? = nil
    /// The toolpath's depth, which sets the chart's diameter for a bit whose width changes with depth and a form bit's
    /// cross-section (`ChipLoad.reading`); nil reads the bit at its full diameter.
    var depth: Double? = nil
    /// An edge profile's heaviest pass, mm²: the cross-section rule reads it instead of a full pass at the depth.
    var crossSection: Double? = nil
    /// The deepest single pass (mm), for the chart's depth derate (`ChipLoad.depthShare`).
    var passDepth: Double? = nil
    /// Spindle ▸ Automatic's speed: the chip is the one at it, and the feed the machine reaches.
    var automaticRPM: Double? = nil

    var body: some View {
        let thin = radialLoad.map { ChipLoad.radialThinning(load: $0) } ?? 1
        let rec = ChipLoad.recommendation(for: tool, material: material, machine: machine, thinning: thin, feedLimit: loopFeedLimit,
                                          depth: depth, crossSection: crossSection, passDepth: passDepth)
        let reading = rec.reading
        let r = reading.range
        let source = reading.source(units)
        let chip = ChipLoad.feedPerTooth(tool, machine: machine, automaticRPM: automaticRPM) * thin
        let floor = ChipLoad.chipFloor(r, shape: tool.shape)
        let status: (String, Color) = chip < floor ? ("exclamationmark.triangle.fill", .orange)
            : chip > r.upperBound * 1.25 ? ("exclamationmark.circle", .secondary) : ("checkmark.circle.fill", .green)
        LabeledContent {
            Label(ChipLoad.chipText(chip, units), systemImage: status.0).foregroundStyle(status.1).labelStyle(.titleAndIcon)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text("Chip load")
                Text("\(material.label): \(units.format(r.lowerBound))–\(ChipLoad.chipText(r.upperBound, units))").font(.caption).foregroundStyle(.secondary)
                Text(source.prefix(1).uppercased() + source.dropFirst()).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let radialLoad, thin < 1 {
                    Text("Thinned to \(Int((100 * thin).rounded()))% at the \(Int((100 * radialLoad).rounded()))% adaptive load")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        ForEach(reading.notes(units), id: \.self) { note in
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let top = reading.maxRPM, tool.cutting.spindleRPM > top + 0.5 {
            Label("The spindle is set faster than \(Int(top.rounded()).formatted()) RPM, the most for this bit: a bit turned past its rated speed can break.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if rec.belowSpindleMinimum {
            Label("This spindle can't turn as slowly as this bit needs (\(Int(machine.minRPM.rounded()).formatted()) RPM at its slowest).",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        let held = loopFeedLimit.map { rec.feed >= $0 - 1e-6 && $0 < machine.maxFeedRate } ?? false
        if held {
            Text("Held to the fastest its loops can run with this machine's acceleration, with the spindle slowed to keep the chip in range.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button("Use Recommended: \(units.format(rec.feed, decimals: 0)) \(units == .inch ? "ipm" : "mm/min") @ \(Int(rec.rpm.rounded())) RPM") {
                tool.cutting.feedRate = rec.feed
                tool.cutting.spindleRPM = rec.rpm
            }
            .controlSize(.small)
            .help(reading.chart == .routerBit || reading.outsideChart
                  ? "Chip load at the thin end of the chart range, the spindle no faster than the bit's speed limit, feed held within the machine's cutting cap by lowering RPM. From makers' charts, not yet calibrated on your machine"
                  : "Chip load a quarter into the chart range (less for a pass deeper than the bit's diameter), feed held within the machine's cutting cap by lowering RPM. From makers' charts, not yet calibrated on your machine")
        }
    }
}

// MARK: 3D rotary roughing

/// 3D rotary roughing: the pattern each layer clears with, the stepdown between layers and the stepover on each, the
/// allowance left for the finish (with the ridges a flat bottom leaves on the round at the model's narrowest), how
/// much of the blank, and how closely the model is sampled.
struct RotaryRoughSection: View {
    let params: RotaryRoughParams
    let op: CAMOperation
    let project: Project
    let units: LengthUnit
    /// A Turned Profile's roughing: its own end mill, the profile's narrowest radius, and the turning's own range (no Start
    /// or End).
    var turning: (bit: Tool, narrowest: Double?)? = nil
    let set: (RotaryRoughParams) -> Void

    private func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
    private func prompt(_ mm: Double) -> String { units.fromMM(mm).formatted(.number.precision(.fractionLength(0...units.displayDecimals))) }

    /// Where the models selected for it start and end along the blank, and the least they come to the axis.
    private var extent: (minX: Double, maxX: Double, narrowest: Double)? {
        if let turning { return turning.narrowest.map { (0, 0, $0) } }
        let models = project.shapes(for: op).filter { $0.modelSpec != nil }
        let e = models.compactMap(\.rotaryExtent)
        guard !e.isEmpty else { return nil }
        let narrowest = models.compactMap { m in m.modelSpec?.alongAxis.profile.filter { $0 > 0 }.min().map { Double($0) * m.scale } }.min()
        return (e.map(\.minX).min()!, e.map(\.maxX).max()!, narrowest ?? 0)
    }

    var body: some View {
        let p = params
        let tool = turning?.bit ?? op.tool
        let blank = project.stock.rotary
        Section(turning == nil ? "3D Rotary Roughing" : "Roughing Layers") {
            Picker("Pattern", selection: Binding(get: { p.pattern }, set: { var q = p; q.pattern = $0; set(q) })) {
                ForEach(RotaryRoughParams.Pattern.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Auto clears each area in lines its longer way: along the blank at a square bar's corners, round it on a short band. Around and Offset clear each layer's floor in their own way, and in lines along the blank where it rides over the model or beside a shoulder")
            LengthField(title: "Stepdown", mm: Binding(get: { p.stepdown(tool) }, set: { var q = p; q.stepdown = max(0.05, $0); set(q) }),
                        units: units, help: "How far in toward the axis each layer is from the last")
            PercentField(title: "Stepover", fraction: Binding(get: { p.stepoverFraction ?? tool.cutting.stepoverFraction },
                                                             set: { var q = p; q.stepoverFraction = $0; set(q) }))
            LabeledContent("On each layer", value: len(p.stepover(tool)))
            LengthField(title: "Allowance", mm: Binding(get: { p.allowance }, set: { var q = p; q.allowance = max(0, $0); set(q) }), units: units,
                        help: "Material left on the model for the finish")
            if let e = extent, e.narrowest > 0 {
                let r = e.narrowest + p.allowance
                LabeledContent("Ridges at its narrowest", value: len(RotaryRoughParams.cusp(tool, radius: max(r, tool.radius))))
                    .help("The most a flat bottom leaves standing across the round \(len(r)) from the axis, on top of the allowance; keep the allowance at least this")
            }
            if turning == nil {
                OptionalLengthField(title: "Start (X)", mm: Binding(get: { p.startX }, set: { var q = p; q.startX = $0; set(q) }), units: units,
                                    prompt: extent.map { e in prompt(max(e.minX, blank?.firstCutterCentre(toolRadius: tool.radius) ?? tool.radius)) } ?? "",
                                    help: "Where along the blank the roughing starts; empty starts at the model's end, with the cutter clear of the chuck's jaw face")
                OptionalLengthField(title: "End (X)", mm: Binding(get: { p.endX }, set: { var q = p; q.endX = $0; set(q) }), units: units,
                                    prompt: extent.flatMap { e in blank.map { prompt(min(e.maxX, $0.length - tool.radius)) } } ?? "",
                                    help: "Where along the blank the roughing ends; empty ends at the model's end, with the cutter inside the blank")
            }
        }
        Section {
            LengthField(title: "Sample spacing", mm: Binding(get: { p.sampleSpacing }, set: { var q = p; q.sampleSpacing = max(0.05, $0); set(q) }),
                        units: units, help: "How far apart along the blank, and round it, the tool is dropped onto the model to find each layer's area")
        } header: {
            Text("Sampling")
        } footer: {
            Text(turning != nil
                 ? "The end mill clears the stock round the turned surface in layers, each a stepdown nearer the axis, leaving the allowance for the finish. Its range is the turning's own, between the clearances."
                 : "A flat or bull-nose end mill clears the stock round the model in layers, each a stepdown nearer the axis, from a square bar or a round blank. Each layer clears only where there's material left: over a square bar's faces it skips the air, and after a Rounding it starts from the rounded size. Near the model it rides on it, no closer than the allowance. Finish with 3D Rotary Finishing.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Feeds that follow the load

/// "Adjust feeds for load" under a profile's or pocket's feeds (see `FeedScheduler`).
struct LoadFeedsToggle: View {
    @Binding var on: Bool?
    let tool: Tool
    let wrapped: Bool

    var body: some View {
        let applies = FeedScheduler.suits(tool) && !wrapped
        Toggle("Adjust feeds for load", isOn: Binding(get: { on == true }, set: { on = $0 ? true : nil }))
            .disabled(!applies && on != true)
            .help("Slows the feed only where the bit cuts more than in this toolpath's usual cut: a pocket's first pass, "
                + "inside corners, tight inside arcs. Never faster than the feed above, and never so slow the chip burns.")
        if on == true || !applies {
            if wrapped {
                SectionNote(text: "Wrapped rotary moves are fed in inverse time, so they keep this feed.", warning: on == true)
            } else if !FeedScheduler.suits(tool) {
                SectionNote(text: "Only with end mills, bull noses and surfacing bits: a \(tool.shape.label.lowercased())'s engagement depends on its depth.",
                            warning: on == true)
            } else {
                SectionNote(text: "Down to 55% where the bit cuts more of its width than usual, and on a profile's inside arcs so "
                    + "the edge keeps this feed. The estimate, simulation and G-code use the slower feeds.")
            }
        }
    }
}

/// The range of feeds a toolpath runs at with "Adjust feeds for load".
struct LoadFeedsRow: View {
    let feeds: LoadFeeds
    let units: LengthUnit
    var indent = false

    var body: some View {
        let low = Int((feeds.lowest / feeds.programmed * 100).rounded())
        LabeledContent(indent ? "      Feed" : "Feed",
                       value: "\(units.format(feeds.lowest, decimals: 0))–\(units.format(feeds.programmed, decimals: 0)) \(units.feedSymbol) (\(low)–100%)")
    }
}

/// A profile's separate finishing pass (`ProfileFinishPass`): the roughing stops the finish allowance off the wall,
/// then a light lap cuts it to size.
struct FinishPassSection: View {
    @Binding var finish: ProfileFinishPass?
    let tool: Tool
    let cutDepth: Double
    let units: LengthUnit

    var body: some View {
        Section("Finishing pass") {
            Toggle("Add finishing pass", isOn: Binding(get: { finish != nil }, set: { on in
                finish = on ? ProfileFinishPass(allowance: ProfileFinishPass.defaultAllowance(for: units)) : nil
            }))
            .help("Cut the wall to size with a separate light lap after the roughing passes, for a cleaner, truer edge")
            if let f = finish {
                LengthField(title: "Finish allowance", mm: Binding(get: { f.allowance }, set: { var g = f; g.allowance = max(0, $0); finish = g }),
                            units: units, help: "Roughing passes stop this far off the wall; the finish cuts it", minimum: 0)
                Picker("Finish depth", selection: Binding(get: { f.depth }, set: { var g = f; g.depth = $0; finish = g })) {
                    ForEach(ProfileFinishPass.Depth.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Full depth: one lap at the cut depth. Each pass: a lap at each roughing depth, for cuts deeper than the flutes")
                Picker("Finish direction", selection: Binding(get: { f.direction }, set: { var g = f; g.direction = $0; finish = g })) {
                    ForEach(CutDirection.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Conventional usually leaves the cleanest edge on plywood and hardwood")
                NumberField(title: "Finish feed", value: Binding(get: { f.feedPercent * 100 }, set: {
                    var g = f
                    g.feedPercent = min(ProfileFinishPass.feedRange.upperBound, max(ProfileFinishPass.feedRange.lowerBound, $0 / 100))
                    finish = g
                }), suffix: "%", decimals: 0)
                Text("\(units.format(tool.cutting.feedRate * f.feedPercent, decimals: 0)) \(units.feedSymbol) of the bit's \(units.format(tool.cutting.feedRate, decimals: 0))")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Spring pass", isOn: Binding(get: { f.springPass }, set: { var g = f; g.springPass = $0; finish = g }))
                    .help("A second finishing lap at the same size, for what the bit sprang back from on the first")
                if f.allowance > tool.diameter / 2 {
                    SectionNote(text: "More than half the bit's width: the toolpath is refused.", warning: true)
                } else if f.allowance > tool.diameter / 3 {
                    SectionNote(text: "More than a third of the bit's width: a heavy cut for a finish.", warning: true)
                }
                if f.depth == .fullDepth, tool.fluteLength > 0, cutDepth > tool.fluteLength + 1e-6 {
                    SectionNote(text: "Deeper than the bit's flutes (\(units.format(tool.fluteLength)) \(units.symbol)): a full-depth finish is refused. Use Each pass.", warning: true)
                }
            }
        }
    }
}

/// A profile's tabs (shape, placement, size) and its chosen start points.
struct TabsSection: View {
    @Binding var params: ProfileParams
    let tool: Tool
    let stock: Stock
    let units: LengthUnit
    let shapes: [DesignShape]
    /// The models whose 3D toolpaths leave strips under these tabs (`HoldingTabs`).
    var leftBy: [String] = []

    private func fmt(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }

    var body: some View {
        let p = params
        Section("Tabs") {
            Toggle("Add tabs", isOn: Binding(get: { p.tabs.enabled }, set: { params.tabs.enabled = $0 }))
            if p.tabs.enabled {
                Picker("Shape", selection: Binding(get: { p.tabs.shape }, set: { params.tabs.shape = $0 })) {
                    ForEach(TabShape.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if let placed = p.tabs.placed {
                    let found = ContourMarks.matchedCount(placed, shapes: shapes, toolRadius: tool.radius)
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Placed by hand: \(found) tab\(found == 1 ? "" : "s")")
                            if found < placed.count {
                                Text("\(placed.count - found) no longer on \(placed.count - found == 1 ? "its shape" : "their shapes"), left off")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Button("Reset") { params = params.resettingTabs() }
                            .controlSize(.small)
                            .help("Go back to evenly spaced tabs")
                    }
                } else {
                    IntField(title: "Tabs per contour", value: Binding(get: { p.tabs.count }, set: { params.tabs.count = $0 }), range: 1...40)
                }
                LengthField(title: "Tab length", mm: Binding(get: { p.tabs.width }, set: { params.tabs.width = max(0.1, $0) }), units: units)
                LengthField(title: "Tab thickness", mm: Binding(get: { p.tabs.thickness }, set: { params.tabs.thickness = max(0.1, $0) }), units: units)
                if p.tabs.shape == .triangular {
                    if tool.shape.hasFlatBottom {
                        let angle = atan2(p.tabs.thickness, max(p.tabs.width / 2, 1e-9)) * 180 / .pi
                        Text(angle > 45 + 1e-9
                             ? "Ramps at \(Int(angle.rounded()))°, steeper than 45°: the tool comes down off each tab at the plunge rate."
                             : "Ramps at \(Int(angle.rounded()))°; full thickness at the centre, for a bit diameter.")
                            .font(.caption).foregroundStyle(angle > 45 + 1e-9 ? .orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Triangular tabs need a flat-bottomed bit; this one cuts them rectangular.")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
                // Into the spoilboard, the tab left on the part is thinner than set.
                let below = p.depth.cutDepth - stock.thickness
                if stock.rotary == nil, below > 1e-6 {
                    Text("Leaves \(fmt(max(0, p.tabs.thickness - below))) above the material's bottom (the cut goes \(fmt(below)) into the spoilboard).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !leftBy.isEmpty {
                    Text("Also left by 3D toolpaths on \(leftBy.map { "'\($0)'" }.joined(separator: ", ")), as strips under each tab.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text(p.tabs.isPlaced
                     ? "Click the cut on the canvas to add a tab, click a tab to remove it, or drag it along the cut."
                     : "Click the cut on the canvas to place tabs by hand: the evenly spaced ones become the first placed.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if p.side != .on {
                let starts = p.startPoints?.count ?? 0
                HStack {
                    Text(starts == 0 ? "Start: nearest the tool" : "Start: chosen on the canvas (\(starts) loop\(starts == 1 ? "" : "s"))")
                    Spacer()
                    if starts > 0 {
                        Button("Clear") { params.startPoints = nil }
                            .controlSize(.small)
                            .help("Start every loop where it's nearest the tool again")
                    }
                }
                Text("Right-click the cut on the canvas and choose Start Here to start a loop there; drag the green square to move it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
