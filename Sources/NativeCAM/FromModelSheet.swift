import CAMCore
import SwiftUI

/// Toolpaths ▸ 2.5D from 3D Model… on a flat 3D model, waiting in a sheet.
struct FromModelRequest: Identifiable {
    let id = UUID()
    let model: UUID
}

/// Toolpaths ▸ 2.5D from 3D Model… (#180): the app's face of `nativecam-cli from-model`. It makes shapes that follow a
/// flat 3D model (its outline, its flat floors, its round holes and slices at depths) and the toolpaths that go with
/// them (a cut-out, a pocket per floor, a drill per hole size), each checked against the model when it's generated. The
/// list below the settings is what Create makes, worked out on a copy of the job as the settings change, with every
/// warning; nothing changes until Create.
struct FromModelSheet: View {
    let project: Project
    let model: UUID
    let tools: [Tool]
    /// The sheet's height (taller in snapshot checks, to show it all).
    var height: CGFloat = 720
    let onCreate: (Creation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var request: DeriveRequest
    /// Place at True Size was pressed: shown here at once, applied with Create (#364), so Cancel changes nothing.
    @State private var trueSize: Bool
    @State private var slicesText: String
    /// What Create makes for `shown`, worked out in the background (a large model takes seconds).
    @State private var preview: Preview?

    /// The request run on a copy of the job.
    struct Preview: Sendable {
        var request: DeriveRequest
        var trueSize: Bool = false
        var project: Project
        var result: DeriveResult
    }

    /// What Create applies, in one change (`Project.createFromModel`).
    struct Creation: Hashable, Sendable {
        var request: DeriveRequest
        var trueSize: Bool
    }

    init(project: Project, model: UUID, tools: [Tool], request: DeriveRequest? = nil, trueSize: Bool = false, preview: Preview? = nil,
         height: CGFloat = 720, onCreate: @escaping (Creation) -> Void) {
        self.project = project
        self.model = model
        self.tools = tools
        self.height = height
        self.onCreate = onCreate
        _trueSize = State(initialValue: trueSize)
        var r = request ?? Self.defaults(tools: tools)
        r.advice = .dialog
        _request = State(initialValue: r)
        _slicesText = State(initialValue: r.sliceDepths.map { project.displayUnits.format($0) }.joined(separator: ", "))
        _preview = State(initialValue: preview)
    }

    /// `request` run on a copy of `project` (placed at true size first, when `trueSize`), as Create would.
    nonisolated static func preview(of project: Project, model: UUID, request: DeriveRequest, trueSize: Bool = false) -> Preview {
        var copy = project
        let result = copy.createFromModel(model, request, placeAtTrueSize: trueSize)
        return Preview(request: request, trueSize: trueSize, project: copy, result: result)
    }

    /// The outline, floors and holes, with the library's first 1/4" (or first) flat end mill and its first drill, as
    /// `from-model` makes with no feature flags.
    static func defaults(tools: [Tool]) -> DeriveRequest {
        let mills = tools.filter { $0.shape == .flatEndMill }
        let bit = mills.first { abs($0.diameter - 0.25.inch) < 0.01 } ?? mills.first ?? ToolLibrary.starter.tool(number: 1)!
        var r = DeriveRequest(outline: true, floors: true, holes: true, tool: bit, drillTool: tools.first { $0.shape == .drill })
        r.advice = .dialog
        return r
    }

    private var units: LengthUnit { project.displayUnits }
    private func len(_ mm: Double) -> String { "\(units.format(mm + 0)) \(units.symbol)" }
    /// The job as the dialog shows it: with the model at its true size once Place at True Size is pressed.
    private var working: Project {
        guard trueSize else { return project }
        var p = project
        p.placeAtTrueSize(model)
        return p
    }
    private var shape: DesignShape? { working.shape(id: model) }

    /// The slice depths typed, in display units; nil when one doesn't read or isn't inside the model.
    private var sliceDepths: [Double]? {
        let parts = slicesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [Double] = []
        for p in parts {
            guard let v = Double(p), v > 0 else { return nil }
            out.append(units.toMM(v))
        }
        return out
    }

    /// The request as Create would send it.
    private var effective: DeriveRequest? {
        guard let depths = sliceDepths else { return nil }
        var r = request
        r.sliceDepths = depths
        if !r.outline && !r.floors && !r.holes && depths.isEmpty { return nil }
        return r
    }

    var body: some View {
        let current = effective.flatMap { r in preview?.request == r && preview?.trueSize == trueSize ? preview : nil }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("2.5D from 3D Model").font(.headline)
                Text("Makes vectors that follow “\(shape?.name ?? "the model")” and toolpaths on them. Each is worked out from the model again "
                     + "when it moves, and checked against it when it's generated, so nothing cuts into it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            Form {
                size
                features
                bits
                tolerances
                result(current)
            }
            .formStyle(.grouped)
            .task(id: effective.map { Creation(request: $0, trueSize: trueSize) }) {
                guard let r = effective, preview?.request != r || preview?.trueSize != trueSize else { return }
                let p = project, m = model, t = trueSize
                let made = await Task.detached(priority: .userInitiated) { Self.preview(of: p, model: m, request: r, trueSize: t) }.value
                if !Task.isCancelled { preview = made }
            }
            Divider()
            HStack {
                if effective == nil {
                    Text(sliceDepths == nil ? "Slice depths are numbers above zero, separated by commas." : "Choose something to make.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    if let r = effective { onCreate(Creation(request: r, trueSize: trueSize)) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(effective == nil)
            }
            .padding(16)
        }
        .frame(width: 560, height: height)
    }

    /// The model's size as placed against its true size and the material, with Place at True Size when they differ.
    @ViewBuilder private var size: some View {
        if let shape, let notes = ModelFeatures.sizeNotes(shape, stock: working.stock, units: units, advice: .dialog) {
            Section("Size") {
                Text(notes.info).font(.callout).fixedSize(horizontal: false, vertical: true)
                ForEach(notes.warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if trueSize {
                    HStack {
                        Text("Placed at its true size when you press Create.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Keep as Placed") { trueSize = false }
                            .help("Leave the model as it's placed now")
                    }
                } else if !notes.warnings.isEmpty {
                    HStack {
                        Spacer()
                        Button("Place at True Size") { trueSize = true }
                            .help("Scale 1, carved to the model's own height from the material top, as import --true-size places it. Applied with Create")
                    }
                }
            }
        }
    }

    private var features: some View {
        Section("Make") {
            Toggle("Outline, with a cut-out round it", isOn: $request.outline)
            Toggle("Flat floors, each pocketed to its depth", isOn: $request.floors)
            Toggle("Round holes, drilled or bored by size", isOn: $request.holes)
            if request.holes {
                Picker("Hole size", selection: $request.holeSize) {
                    Text("Inscribed (inside the facets)").tag(DerivedFeature.HoleSize.inscribed)
                    Text("Vertex (the CAD size)").tag(DerivedFeature.HoleSize.vertex)
                }
                .help("Inscribed never cuts the facets; vertex cuts their corners, so groups whose facets are too coarse are left out")
            }
            TextField("Slices at depths (\(units.symbol))", text: $slicesText, prompt: Text("none, or e.g. 0.25, 0.5"))
                .help("Depths below the material top, separated by commas: at each, the area nothing of the model is above, for a profile round a part's top")
            if !(sliceDepths ?? []).isEmpty {
                Toggle("The true cross-section at each, for reference", isOn: $request.sections)
            }
            Toggle("Toolpaths too, not only the vectors", isOn: $request.toolpaths)
        }
    }

    private var bits: some View {
        Section("Bits") {
            Picker("Bit", selection: Binding(get: { request.tool.id }, set: { id in
                if let t = tools.first(where: { $0.id == id }) { request.tool = t }
            })) {
                ForEach(tools.filter { $0.shape == .flatEndMill || $0.shape == .ballNose || $0.shape == .bullNose }) { t in
                    Text("T\(t.number) \(t.name)").tag(t.id)
                }
            }
            .help("Cuts the outline, pockets the floors, and bores holes at least 1.05 × its size")
            Picker("Drill", selection: Binding(get: { request.drillTool?.id }, set: { id in
                request.drillTool = id.flatMap { i in tools.first { $0.id == i } }
            })) {
                Text("None").tag(UUID?.none)
                ForEach(tools.filter { $0.shape == .drill }) { t in
                    Text("T\(t.number) \(t.name)").tag(Optional(t.id))
                }
            }
            .help("Plunges the holes it fits, 0.95 to 1 × the hole")
        }
    }

    private var tolerances: some View {
        Section("Tolerances") {
            LengthField(title: "Clearance", mm: Binding(get: { request.clearance }, set: { request.clearance = min(1, max(0, $0)) }), units: units,
                        help: "How far every cut keeps from the model; the vectors are grown by this plus the machine's arc tolerances")
            LabeledContent("Flat within", value: "\(FromModelSettings().flatAngle.formatted())°")
            LabeledContent("One floor within", value: len(FromModelSettings().levelTolerance))
        }
    }

    @ViewBuilder private func result(_ preview: Preview?) -> some View {
        Section("What Create makes") {
            if let preview {
                let made = preview.project, r = preview.result
                let shapes = (r.added + r.moved).compactMap { made.shape(id: $0) }
                if shapes.isEmpty && r.operations.isEmpty {
                    Text("Nothing new: everything asked for is already made.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(shapes, id: \.id) { s in
                    Label(s.name, systemImage: r.moved.contains(s.id) ? "arrow.uturn.backward" : "square.dashed").font(.callout)
                }
                ForEach(r.operations.compactMap { id in made.operations.first { $0.id == id } }, id: \.id) { op in
                    Label("\(op.name), T\(op.tool.number)", systemImage: "point.topleft.down.to.point.bottomright.curvepath").font(.callout)
                }
                ForEach(r.warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(r.notes, id: \.self) { n in
                    Text(n).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else if effective != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Working out what Create makes…").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }
}
