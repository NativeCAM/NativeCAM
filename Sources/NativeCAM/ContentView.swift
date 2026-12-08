import AppKit
import CAMCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Binding var document: NativeCAMDocument
    @State private var workspace: Workspace
    @State private var canvas: CanvasController
    @State private var showInspector = true
    @State private var isDropTargeted = false
    @State private var alert: AlertInfo?
    @State private var debugSetup: DebugSetup?
    @State private var debugPost: DebugPost?
    @State private var pendingTemplate: PendingTemplate?
    @State private var nesting: NestRequest?
    @State private var calibrating = false
    @State private var surfacing = false
    @Environment(ToolLibraryStore.self) private var library
    @Environment(\.openWindow) private var openWindow

    private var project: Project { document.project }

    /// `side`: the side of a two-sided job the canvas starts on (snapshot mode draws side B). `workspace`: the window's
    /// workspace, when snapshot mode needs to put the window in a state (a selection, a simulation part way, a canvas
    /// notice) once it has drawn; a new one otherwise.
    init(document: Binding<NativeCAMDocument>, side: FlipSide = .a, workspace: Workspace? = nil) {
        _document = document
        let ws = workspace ?? Workspace()
        ws.show(side: side, project: document.wrappedValue.project)
        _workspace = State(initialValue: ws)
        let canvas = CanvasController(project: document.project, workspace: ws)
        canvas.setView = { ws.viewPreset = $0 }
        canvas.fit = { ws.fitRequest += 1 }
        _canvas = State(initialValue: canvas)
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(project: $document.project, workspace: workspace)
                .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 360)
        } detail: {
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    MetalViewport(scene: workspace.viewportScene(project),
                                  preset: Binding(get: { workspace.viewPreset }, set: { workspace.viewPreset = $0 }),
                                  fitRequest: workspace.fitRequest,
                                  focusRequest: workspace.focusRequest,
                                  interaction: canvas)
                    ViewportOverlay(workspace: workspace, project: project)
                        .padding(10)
                    if workspace.isSimulating && workspace.showDeviation {
                        DeviationLegend(workspace: workspace, project: project)
                            .padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                    if project.shapes.isEmpty && !workspace.isSimulating {
                        EmptyCanvasHint(project: $document.project, workspace: workspace, importAction: importVectors)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if let notice = workspace.canvasNotice {
                        Text(notice)
                            .font(.callout)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .padding(12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .allowsHitTesting(false)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    if isDropTargeted {
                        DropTargetOverlay()
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)
                SimulationBar(workspace: workspace, project: project)
            }
        }
        .inspector(isPresented: $showInspector) {
            InspectorView(project: $document.project, workspace: workspace)
                .inspectorColumnWidth(min: 300, ideal: 330, max: 460)
        }
        .toolbar(id: "nativecam.main") { toolbarContent }
        .toolbarRole(.editor)
        .navigationSubtitle(subtitle)
        .focusedSceneValue(\.workspaceActions, actions)
        .onAppear {
            workspace.regenerate(project, debounce: false)
            workspace.viewPreset = .iso
        }
        .onChange(of: document.project) { _, new in
            // Shapes derived from a 3D model have already followed it, in the same write (`RefreshingDerived`, #364).
            workspace.rebuildVectorLines(new) // outlines follow edits instantly; toolpaths catch up in the background
            workspace.regenerate(new)
        }
        .onChange(of: workspace.selection) { _, _ in
            // A shape picked in the sidebar on another sheet shows that sheet; on the other side of a two-sided job, that
            // side, and so does a toolpath or group on it.
            if let id = workspace.selectedShapeIDs.first, let shape = project.shape(id: id), !workspace.isShown(shape, in: project) {
                if project.isTwoSided {
                    workspace.show(side: shape.flipSide, project: project)
                } else {
                    workspace.show(sheet: project.sheetIndex(of: shape), project: project)
                }
            } else if project.isTwoSided, let id = workspace.selectedOperationIDs(in: project).first,
                      let op = project.operations.first(where: { $0.id == id }), op.flipSide != workspace.side {
                workspace.show(side: op.flipSide, project: project)
            }
            workspace.rebuildLines(project)
        }
        .onChange(of: workspace.showVectors) { _, _ in workspace.rebuildLines(project) }
        .onChange(of: workspace.showToolpaths) { _, _ in workspace.rebuildLines(project) }
        .onChange(of: workspace.showPartLabels) { _, _ in workspace.rebuildVectorLines(project) }
        .onChange(of: workspace.showRapids) { _, _ in workspace.rebuildLines(project) }
        .onChange(of: workspace.showModelPreview) { _, _ in workspace.rebuildLines(project) }
        .onChange(of: workspace.showToolpathsWhileSimulating) { _, _ in workspace.rebuildLines(project) }
        .onChange(of: workspace.subsetExport) { _, request in
            guard let request else { return }
            workspace.subsetExport = nil
            Task { await exportSubset(request) }
        }
        .onReceive(NotificationCenter.default.publisher(for: DebugCapture.command)) { handleDebug($0.userInfo ?? [:]) }
        .sheet(item: $debugPost) { d in
            VectricPostSheet(pp: d.pp, machine: project.machine, applied: false) { _ in }
        }
        .sheet(item: $debugSetup) { d in
            MachineSetupView(offerUseHere: true, start: (d.selection, d.step)) { _, _, _ in }
        }
        .sheet(item: $pendingTemplate) { pending in
            ApplyTemplateSheet(template: pending.template, project: project, library: ToolLibrary(tools: library.tools),
                               selection: pending.selection) { result, addTools in
                finishApplying(result, addTools: addTools)
            }
        }
        .sheet(isPresented: $calibrating) {
            CalibrationSheet(project: project, tools: library.tools) { fit, toLibrary in applyCalibration(fit, toLibrary: toLibrary) }
        }
        .sheet(isPresented: $surfacing) {
            SurfacingSheet(machine: project.machine, tools: library.tools)
        }
        .sheet(item: $workspace.restartPreset) { preset in
            if let job = workspace.job {
                ExportRestartSheet(project: project, job: job, preset: preset.request) { output in saveRestart(output) }
            }
        }
        .sheet(item: $nesting) { request in
            NestPartsSheet(session: request.session) { applied in finishNesting(applied) }
        }
        .sheet(item: $workspace.fromModelRequest) { request in
            FromModelSheet(project: project, model: request.model, tools: library.tools, onCreate: { r in
                // One document change: the shapes and toolpaths, in one toolpath group, so a single ⌘Z takes them away.
                var p = document.project
                let result = p.createFromModel(request.model, r.request, placeAtTrueSize: r.trueSize)
                document.project = p
                if let first = result.operations.first { workspace.selection = [.operation(first)] }
            })
        }
        .sheet(item: $workspace.inlayRequest) { request in
            InlaySheet(project: project, selection: request.selection, tools: library.tools) { settings in
                // One document change, so a single ⌘Z takes both sides away.
                var p = document.project
                if let pair = p.addInlay(settings, shapes: request.selection) {
                    p.putOperations([pair.pocket.id, pair.plug.id], on: workspace.side)
                    document.project = p
                    workspace.selection = [.operation(pair.pocket.id)]
                }
            }
        }
        .alert(item: $alert) { info in
            Alert(title: Text(info.title), message: Text(info.message))
        }
    }

    private var subtitle: String {
        let m = project.machine
        return (workspace.sideTitle(project).map { $0 + " · " } ?? "") + "\(m.shortName) · \(project.displayUnits.format(project.stock.thickness, decimals: 3)) \(project.displayUnits.symbol) \(project.stock.materialName)"
    }

    /// Customizable (right-click the toolbar ▸ Customize Toolbar…), like other document apps.
    @ToolbarContentBuilder
    private var toolbarContent: some CustomizableToolbarContent {
        ToolbarItem(id: "add-shape", placement: .navigation) {
            Menu {
                AddShapeMenu(project: $document.project, workspace: workspace)
            } label: {
                Label("Add Shape", systemImage: "square.on.circle")
            }
            .help("Draw a rectangle, circle, polygon, star or text")
        }
        ToolbarItem(id: "import", placement: .navigation) {
            Button { importVectors() } label: { Label("Import", systemImage: "square.and.arrow.down") }
                .help("Import vectors (DXF, SVG, PDF, AI) or 3D models (STL, OBJ, 3MF, USDZ) — ⌘I, or drop files on the canvas")
        }
        ToolbarItem(id: "add-toolpath", placement: .primaryAction) {
            Menu {
                AddOperationMenu(project: $document.project, workspace: workspace, library: library)
            } label: {
                Label("Add Toolpath", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            }
            .help("Create a profile, pocket, drill or V-carve toolpath from the selected shapes")
        }
        ToolbarItem(id: "simulate", placement: .primaryAction) {
            Button { simulate() } label: { Label("Simulate", systemImage: "play") }
                .help("Simulate material removal (⌘R)")
                .disabled(workspace.job?.toolpaths.isEmpty ?? true)
        }
        ToolbarItem(id: "export", placement: .primaryAction) {
            Button { exportGCode() } label: { Label("Export G-code", systemImage: "square.and.arrow.up") }
                .help("Save G-code for the machine (⌘E)")
                .disabled(workspace.job?.toolpaths.isEmpty ?? true)
        }
        ToolbarItem(id: "tools", placement: .primaryAction) {
            Button { openWindow(id: ToolLibraryWindow.id) } label: { Label("Tool Library", systemImage: "wrench.and.screwdriver") }
                .help("Open the tool library (⇧⌘T)")
        }
        ToolbarItem(id: "inspector", placement: .primaryAction) {
            Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                .help("Show or hide the inspector (⌥⌘I)")
        }
    }

    // MARK: Actions

    private var actions: WorkspaceActions {
        WorkspaceActions(
            importVectors: importVectors,
            simulateGCodeFile: simulateGCodeFile,
            exportGCode: exportGCode,
            exportAirCut: exportAirCut,
            exportRestart: { if jobForExport()?.toolpaths.isEmpty == false { workspace.restartPreset = RestartPreset(request: Restart.Request()) } },
            exportSetupSheet: exportSetupSheet,
            exportSelected: {
                let ids = workspace.selectedOperationIDs(in: project)
                let g = workspace.selectedGroupID
                let whole = g.map { Set(project.members(ofGroup: $0).map(\.id)) == ids } ?? false
                if !ids.isEmpty { workspace.subsetExport = SubsetExportRequest(operationIDs: ids, group: whole ? g : nil) }
            },
            groupSelected: {
                let ids = workspace.selectedOperationIDs(in: project)
                if let g = document.project.groupOperations(ids) { workspace.selection = [.toolpathGroup(g)] }
            },
            ungroupSelected: {
                guard let g = workspace.selectedGroupID else { return }
                let members = project.members(ofGroup: g).map(\.id)
                document.project.ungroup(g)
                workspace.selection = Set(members.map { .operation($0) })
            },
            showAllToolpaths: { document.project.setHidden(Set(project.operations.map(\.id)), false) },
            showOnlySelected: { document.project.showOnly(workspace.selectedOperationIDs(in: project)) },
            hasSelectedToolpaths: !workspace.selectedOperationIDs(in: project).isEmpty,
            hasSelectedGroup: workspace.selectedGroupID != nil,
            hasHiddenToolpaths: project.operations.contains(where: \.isHidden),
            calibrate: { calibrating = true },
            surfaceSpoilboard: { surfacing = true },
            regenerate: recalculateAll,
            simulate: simulate,
            stopSimulation: { workspace.stopSimulation(project) },
            optimizeOrder: optimizeOrder,
            nestParts: nestParts,
            canNest: !project.shapes.isEmpty && !workspace.isSimulating,
            fromModel: { if let m = fromModelTarget { workspace.fromModelRequest = FromModelRequest(model: m) } },
            canFromModel: fromModelTarget != nil && !workspace.isSimulating,
            fromModelUnavailable: project.fromModelUnavailable(selected: workspace.selectedShapeIDs),
            saveTemplate: saveTemplate,
            applyTemplate: applyTemplate,
            chooseTemplate: chooseTemplate,
            hasToolpaths: !project.operations.isEmpty,
            setView: { workspace.viewPreset = $0 },
            fit: { workspace.fitRequest += 1 },
            duplicate: { canvas.viewportPerform(.duplicate) },
            canDuplicate: !workspace.selectedShapeIDs.isEmpty,
            copyToOtherSide: { canvas.copyToOtherSide(text: $0) },
            otherSide: project.isTwoSided && !workspace.selectedShapeIDs.isEmpty ? workspace.side.other : nil,
            textSelected: project.shapes.contains { s in
                workspace.selectedShapeIDs.contains(s.id) && { if case .text = s.kind { true } else { false } }()
            },
            showSide: { workspace.show(side: $0, project: project) },
            sideShown: project.isTwoSided ? workspace.side : nil,
            toggleInspector: { showInspector.toggle() },
            inspectorShown: showInspector,
            exportNestReport: exportNestReport,
            exportPartLabels: exportPartLabels,
            togglePartLabels: { workspace.showPartLabels.toggle() },
            partLabelsShown: workspace.showPartLabels
        )
    }

    /// Developer capture hook (see DebugCapture): put the window in a given state.
    private func handleDebug(_ info: [AnyHashable: Any]) {
        if let sel = info["select"] as? String {
            let parts = sel.split(separator: ":")
            let index = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            switch parts.first {
            case "op" where index < project.operations.count: workspace.selection = [.operation(project.operations[index].id)]
            case "shape" where index < project.shapes.count: workspace.selection = [.shape(project.shapes[index].id)]
            case "none": workspace.selection = []
            default: workspace.selection = [.setup]
            }
        }
        if let sim = info["simulate"] as? String {
            if sim == "stop" {
                workspace.stopSimulation(project)
            } else {
                workspace.startSimulation(project)
                workspace.isPlaying = false
                workspace.seek(to: workspace.simDuration * (Double(sim) ?? 1))
            }
        }
        if let v = info["view"] as? String, let preset = ViewPreset(rawValue: v) { workspace.viewPreset = preset }
        if info["tools"] != nil { openWindow(id: ToolLibraryWindow.id) }
        if let path = info["import"] as? String { importFiles([URL(fileURLWithPath: path)]) }
        if let i = info["inspector"] as? String { showInspector = i != "hide" }
        if info["optimize"] != nil { optimizeOrder() }
        if info["nest"] != nil { nestParts() }
        if let path = info["vectricpp"] as? String, let text = try? String(contentsOfFile: path, encoding: .utf8),
           let pp = try? VectricPost.parse(text) {
            debugPost = DebugPost(pp: pp)
        }
        if let setup = info["machinesetup"] as? String {
            // "sienci-altmill-4x4:summary" opens the setup assistant on that machine at that step.
            let parts = setup.split(separator: ":").map(String.init)
            let step = parts.count > 1 ? MachineSetupView.Step.allCases.first { "\($0)" == parts[1] } ?? .machine : .machine
            debugSetup = DebugSetup(selection: parts.first ?? "generic", step: step)
        }
    }

    // MARK: Drag and drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in openDropped(url) }
            }
        }
        return accepted
    }

    private func openDropped(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if Self.importExtensions.contains(ext) {
            importFiles([url])
            return
        }
        switch ext {
        case "tap", "nc", "gcode", "ngc", "cnc", "txt", "sbp":
            simulateFile(url)
        case "nativecam":
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        default:
            NSSound.beep()
        }
    }

    private func simulate() {
        workspace.startSimulation(project)
    }

    /// One document change, so a single ⌘Z puts the old order back.
    private func optimizeOrder() {
        let r = OperationScheduler.optimize(project)
        guard r.changed else {
            let n = r.toolChangesBefore
            alert = AlertInfo(title: "Run order is already optimal",
                              message: n == 0 ? "Every toolpath uses the same tool, so there are no tool changes to save."
                                : "This job has \(n) tool change\(n == 1 ? "" : "s"). Fewer would mean cutting a part free "
                                + "before the work inside it, or swapping the order of toolpaths that overlap.")
            return
        }
        document.project.applyRunOrder(r.order)
    }

    /// Toolpaths ▸ Nest Parts…: the selected parts (or every part), nested in a sheet with a preview; nothing moves
    /// until Apply.
    /// Calibration Programs' Apply: the fitted values into this document's machine (one undoable change) and, when asked,
    /// into its entry in the machine library, whose own other settings stay as they are.
    private func applyCalibration(_ fit: Calibration.FitResult, toLibrary: Bool) {
        var machine = document.project.machine
        fit.apply(to: &machine)
        if toLibrary, let id = machine.libraryID, let entry = MachineLibraryFile.library.machine(id: id) {
            var profile = entry.profile
            fit.apply(to: &profile)
            if let saved = MachineLibraryFile.update(id, profile: profile) {
                // Still the library's copy when nothing else differs: take its new revision, so no "has changed" note shows.
                var mine = machine
                mine.libraryID = nil
                mine.libraryRevision = nil
                if mine == saved.profile { machine.libraryRevision = saved.revision }
            }
        }
        document.project.machine = machine
    }

    /// The flat 3D model 2.5D from 3D Model… works on: the one selected (or the one a selected derived shape follows), or
    /// the job's only flat model.
    private var fromModelTarget: UUID? { project.fromModelTarget(selected: workspace.selectedShapeIDs) }

    private func nestParts() {
        if project.stock.rotary != nil {
            alert = AlertInfo(title: "Can't nest a rotary job", message: NestJob.Refusal.rotary.localizedDescription
                + " Nest the parts in a flat job, then copy them over.")
            return
        }
        nesting = NestRequest(session: NestSession(project: project, selection: Set(workspace.selectedShapeIDs)))
    }

    /// One document change, so a single ⌘Z puts every part back where it was.
    private func finishNesting(_ outcome: Result<NestJob.Applied, NestCheckFailure>) {
        let applied: NestJob.Applied
        switch outcome {
        case let .success(a): applied = a
        case let .failure(failure):
            alert = AlertInfo(title: "Nothing was moved",
                              message: "The layout didn't pass the final check, so the parts stay where they were: "
                                + failure.problems.prefix(4).joined(separator: " ") + " Please report this.")
            return
        }
        document.project = applied.project
        workspace.show(sheet: min(workspace.sheet, applied.sheetCount - 1), project: applied.project)
        if !applied.movedAside.isEmpty {
            alert = AlertInfo(title: "Some parts didn't fit",
                              message: "Moved beside the sheet, where nested parts would otherwise cut into them: "
                                + applied.movedAside.joined(separator: ", ")
                                + ". Their toolpaths are off the material now: nest again with more sheets allowed, or turn the toolpaths off.")
        }
    }

    private func importVectors() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.importExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = "Choose vectors (DXF, SVG, PDF, AI) or 3D models (STL, OBJ, 3MF, USDZ, PLY) to import"
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    static let vectorExtensions = ["dxf", "svg", "pdf", "ai"]
    static var importExtensions: [String] { vectorExtensions + ModelImporter.supportedExtensions }

    private func importFiles(_ urls: [URL]) {
        var added: [UUID] = []
        var warnings: [String] = []
        for url in urls {
            do {
                // The import the command line and snapshot mode share: shapes per layer on the sheet shown, models
                // centred, fitted and (on a rotary blank) laid along the axis.
                var p = document.project
                let file = try p.importFile(at: url, options: ImportOptions(sheet: workspace.sheet))
                warnings.append(contentsOf: file.warnings.map { "\(url.lastPathComponent): \($0)" })
                if file.shapeIDs.isEmpty {
                    warnings.append("\(url.lastPathComponent): no usable vectors found.")
                } else {
                    // On a two-sided job, onto the side shown.
                    let ids = Set(file.shapeIDs)
                    for i in p.shapes.indices where ids.contains(p.shapes[i].id) { p.shapes[i] = p.placedOnSide(p.shapes[i], workspace.side) }
                    document.project = p
                    added.append(contentsOf: file.shapeIDs)
                }
            } catch {
                warnings.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !added.isEmpty {
            // Toolpaths that find their vectors by layer or kind pick up the new ones.
            var p = document.project
            if p.bindVectors() { document.project = p }
            workspace.selection = Set(added.map { .shape($0) })
        }
        if !warnings.isEmpty {
            alert = AlertInfo(title: "Import notes", message: warnings.prefix(12).joined(separator: "\n"))
        }
    }

    /// Toolpaths ▸ Recalculate All: toolpaths that find their vectors by layer or kind look again (one change, so ⌘Z
    /// puts the old shapes back), then everything is regenerated at once.
    private func recalculateAll() {
        var p = project
        if p.bindVectors() { document.project = p }
        workspace.regenerate(document.project, debounce: false)
    }

    // MARK: Templates

    private func saveTemplate() {
        let selected = project.operations.filter { workspace.selection.contains(.operation($0.id)) }.map(\.id)
        let options = TemplateSaveOptions(selectedCount: selected.count, totalCount: project.operations.count)
        let panel = NSSavePanel()
        panel.title = "Save Toolpaths as Template"
        panel.message = "Templates in this folder are listed under Toolpaths ▸ Apply Template."
        panel.prompt = "Save Template"
        panel.allowedContentTypes = [.nativecamTemplate]
        panel.directoryURL = TemplateLibrary.ensureFolder()
        panel.nameFieldStringValue = project.name
        let accessory = NSHostingView(rootView: TemplateSaveAccessory(options: options))
        accessory.frame.size = accessory.fittingSize
        panel.accessoryView = accessory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ids = options.offersSelection && options.onlySelected ? Set(selected) : nil
        let template = ToolpathTemplate(name: url.deletingPathExtension().lastPathComponent, project: project, operationIDs: ids,
                                        includeJobSetup: options.includeJobSetup)
        do {
            try template.encoded().write(to: url, options: .atomic)
            TemplateLibrary.shared.refresh()
        } catch {
            alert = AlertInfo(title: "Couldn't save the template", message: error.localizedDescription)
        }
    }

    private func chooseTemplate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.nativecamTemplate]
        panel.directoryURL = TemplateLibrary.ensureFolder()
        panel.message = "Choose a toolpath template to add its toolpaths to this job"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        applyTemplate(url)
    }

    /// Reads a template and shows what it would add; nothing changes until Add Toolpaths.
    private func applyTemplate(_ url: URL) {
        do {
            let template = try ToolpathTemplate.decode(Data(contentsOf: url))
            pendingTemplate = PendingTemplate(template: template, selection: workspace.selectedShapeIDs)
        } catch {
            alert = AlertInfo(title: "Couldn't open “\(url.deletingPathExtension().lastPathComponent)”", message: error.localizedDescription)
        }
    }

    /// One document change, so a single ⌘Z takes the template's toolpaths (and job setup) off again.
    private func finishApplying(_ result: ToolpathTemplate.Application, addTools: Bool) {
        if addTools {
            let known = Set(library.tools.map(\.id))
            library.tools.append(contentsOf: result.newTools.filter { !known.contains($0.id) })
        }
        var applied = result.project
        // On a two-sided job the template's toolpaths go on the side shown.
        applied.putOperations(result.addedOperationIDs, on: workspace.side)
        document.project = applied
        if let first = result.addedOperationIDs.first { workspace.selection = [.operation(first)] }
    }

    private func simulateGCodeFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.gcodeTap, .plainText] + ["nc", "gcode", "ngc", "cnc", "sbp"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a G-code file to simulate with this project's material and tool library"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        simulateFile(url)
    }

    private func simulateFile(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let text = String(decoding: data, as: UTF8.self)
            // Tapping and boring cycles are read the way this project's controller runs them.
            let letter = Character(project.machine.rotary?.letter.rawValue ?? "A")
            let program = url.pathExtension.lowercased() == "sbp" ? OpenSBPParser.parse(text)
                : try GCodeParser.parse(text, controller: Dialect.for(project.machine), rotaryLetter: letter)
            let fallback = library.tools.first ?? ToolLibrary.starter.tools[0]
            // Read in the project's frame, so a file for a rotary axis along Y lands on the design the right way round,
            // and on a rotary blank round it: wrapped moves on the blank, indexed ones on their faces (#342).
            let tps = program.readBack(tools: library.tools, project: project, fallback: fallback).toolpaths
            workspace.simulateProgram(tps, name: url.lastPathComponent, project: project)
            var notes = program.warnings
            if program.turnsRotary && project.stock.rotary == nil {
                notes.append("This program turns a rotary axis (\(letter) words), but this project has no rotary blank, so the "
                    + "preview shows every cut as if the blank never turned. Open the rotary project to simulate it round the blank.")
            }
            if !notes.isEmpty {
                alert = AlertInfo(title: "G-code notes", message: notes.joined(separator: "\n"))
            }
        } catch {
            alert = AlertInfo(title: "Couldn't read G-code", message: error.localizedDescription)
        }
    }

    private func exportGCode() { export(airCut: nil) }

    /// Asks how far to raise Z, then exports the job as an air cut.
    private func exportAirCut() {
        guard workspace.job?.toolpaths.isEmpty == false else { return }
        let u = project.displayUnits
        let ask = NSAlert()
        ask.messageText = "Export Air Cut"
        ask.informativeText = "Saves the same program with every Z raised, so the machine traces the job above the material "
            + "with X and Y unchanged. Zero the machine as usual, and make sure Z can rise this far above your safe height."
        let field = NSTextField(string: u == .inch ? "1.0" : "25")
        field.frame = NSRect(x: 0, y: 0, width: 90, height: 22)
        let label = NSTextField(labelWithString: "\(u.symbol) higher")
        let row = NSStackView(views: [field, label])
        row.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        ask.accessoryView = row
        ask.addButton(withTitle: "Continue")
        ask.addButton(withTitle: "Cancel")
        ask.window.initialFirstResponder = field
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        guard let value = Double(field.stringValue.replacingOccurrences(of: ",", with: ".")), value > 0 else {
            alert = AlertInfo(title: "Can't export an air cut", message: "Enter a height above zero.")
            return
        }
        export(airCut: u.toMM(value))
    }

    /// Posts the job (raised for an air cut when `airCut` is set), checks the files NativeCAM is about to save, and
    /// saves them: one file, or one per tool when the controller can't stop for a tool change; on a tiled job, that for
    /// each tile, with a setup sheet beside them.
    private func export(airCut height: Double?) {
        guard let job = jobForExport(), !job.toolpaths.isEmpty else { return }
        guard let output = JobExport.files(project, job: job, airCut: height) else { return noPost() }
        // Nothing to cut anywhere (#305): said plainly, unless the job's errors (shown by the review below) are why.
        if output.files.isEmpty, !job.hasErrors {
            alert = AlertInfo(title: "Can't export G-code", message: JobExport.nothingToCut(job))
            return
        }
        let post = output.post
        // The job's checks, then each file's own: read back against the controller, the toolpaths and the machine.
        var fileIssues: [(file: String?, issue: GCodeCheck.Issue)] = []
        var allChecks: [GCodeCheck.Issue] = []
        for (n, file) in output.files.enumerated() {
            let checks = GCodeCheck.run(file.gcode, toolpaths: file.toolpaths, project: file.project, dialect: post.dialect)
            allChecks += checks
            let label = output.files.count > 1 ? (file.suffix ?? "File \(n + 1)") : nil
            fileIssues += checks.map { (label, $0) }
        }
        let review = ExportReview(jobIssues: job.issues, fileIssues: fileIssues, operations: project.operations)
        let files = output.files.count
        let what = (height == nil ? "" : "the air cut, ") + (files > 1 ? "these \(files) files" : "this file")
            + (job.tiling != nil || job.sheets != nil || job.sides != nil ? " and their setup sheet" : "")
        guard ExportChecks.confirm(review, what: what), !output.files.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: post.fileExtension, conformingTo: .plainText) ?? .plainText]
        let base = project.name.isEmpty ? "Untitled" : project.name
        panel.nameFieldStringValue = base + (height == nil ? "" : " (air cut)") + "." + post.fileExtension
        if let tiled = job.tiling {
            panel.message = "Saves \(output.files.count) files, one \(output.files.count > tiled.layout.count ? "per tool in each tile" : "per tile"), "
                + "named after this one, and a setup sheet with a page for each tile."
        } else if let sheets = job.sheets {
            panel.message = "Saves \(output.files.count) files, one \(output.files.count > sheets.count ? "per tool on each sheet" : "per sheet"), "
                + "named after this one, and a setup sheet with a page for each sheet."
        } else if let sides = job.sides, let flip = project.flip {
            let cutting = sides.filter(\.cutsAnything).count
            panel.message = "Saves \(output.files.count) file\(output.files.count == 1 ? "" : "s")"
                + (output.files.count > cutting ? ", one per tool on each side," : cutting > 1 ? ", side A then side B," : "")
                + " named after this one, and a setup sheet with the turn (\(flip.axis.turn)) and a page for each side."
        } else if output.files.count > 1 {
            panel.message = "\(post.name) can't stop for a tool change, so each tool gets its own file "
                + "(\(output.files.count) files, named after this one). Re-zero Z before running each."
        } else {
            panel.message = height == nil ? "Save G-code for \(post.name)" : "Save an air cut for \(post.name)"
        }
        // Hiding is display only: say that the hidden toolpaths are in the file.
        let included = project.operations.filter(\.enabled)
        let hidden = included.filter(\.isHidden).count
        if hidden > 0 {
            panel.message += " — saves all \(included.count) included toolpaths (\(hidden) hidden in the view are included)."
        }
        // The nest report and parts list (#179), beside the G-code: on by default with 2 or more parts. Never for an air cut.
        let report = height == nil && project.stock.rotary == nil ? NestReport(project: project, job: job) : nil
        let reportBoxes = report.map { Self.reportAccessory(on: $0.parts.count >= 2, labels: project.labelSettings ?? LabelSettings()) }
        if let reportBoxes { panel.accessoryView = reportBoxes.view }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // "Sign.nc" becomes "Sign 1 of 2 - T5.nc", "Sign 2 of 2 - T1.nc", or "Sign - tile 1 of 2.nc"; an air cut is always
        // "Sign (air cut).nc" (or "Sign (air cut) - tile 1 of 2.nc"), even when " (air cut)" was taken out of the name (#192).
        let folder = url.deletingLastPathComponent()
        let stem = AirCut.unmarked(url.deletingPathExtension().lastPathComponent)
        let paths = AirCut.paths(output.files, stem: folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent).path,
                                 airCut: height != nil, fileExtension: post.fileExtension)
        if let problem = AirCut.namingProblemOnDisk(paths, airCut: height != nil) {
            alert = AlertInfo(title: "Not saved", message: problem)
            return
        }
        do {
            for (file, path) in zip(output.files, paths) {
                try file.gcode.data(using: .ascii, allowLossyConversion: true)?.write(to: URL(fileURLWithPath: path))
            }
            if output.files.count > 1 || job.sides != nil {
                // A tiled job's setup sheet says where to move the material and the dowels before each file; a nested
                // job's, which sheet each file cuts; a two-sided job's, how to turn the board over and where the dowels go.
                if job.tiling != nil || job.sheets != nil || job.sides != nil {
                    let sheet = SetupSheet.html(project: project, job: job, gcodeFile: stem + "." + post.fileExtension, checks: allChecks)
                    try Data(sheet.utf8).write(to: folder.appendingPathComponent(stem + " setup sheet.html"))
                }
            }
            if let reportBoxes, reportBoxes.report.state == .on || reportBoxes.csv.state == .on || reportBoxes.labels.state == .on {
                // Named after the files as saved, so its file column matches them.
                let named = NestReport(project: project, job: job, gcodeFile: stem + "." + post.fileExtension)
                if reportBoxes.report.state == .on {
                    try Data(named.page().utf8).write(to: folder.appendingPathComponent(stem + " nest report.html"))
                }
                if reportBoxes.csv.state == .on {
                    try Data(named.csv().utf8).write(to: folder.appendingPathComponent(stem + " parts.csv"))
                }
                if reportBoxes.labels.state == .on {
                    let html = PartLabels.html(named, material: project.stock.materialName, settings: project.labelSettings ?? LabelSettings())
                    try Data(html.utf8).write(to: folder.appendingPathComponent(stem + " labels.html"))
                }
            }
        } catch {
            alert = AlertInfo(title: "Couldn't save G-code", message: error.localizedDescription)
        }
    }

    /// The job to export: the one generated from the project as it is now. While an edit is still being generated, it
    /// says so and returns nil, so a file is never saved from toolpaths made before the edit.
    private func jobForExport() -> JobResult? {
        guard workspace.job != nil else { return nil }
        guard let job = workspace.currentJob(for: project) else {
            alert = AlertInfo(title: "Toolpaths are still being generated",
                              message: "The toolpaths for your last change aren't ready yet. Export again when they've finished.")
            return nil
        }
        return job
    }

    /// Export Group… / Export Selected Toolpaths…: the full job cut down to those toolpaths (`JobSubset`), never
    /// generated on its own. When the file assumes earlier toolpaths were cut, it offers to retract fully between cuts,
    /// which generates the job again with full retracts for this export. Saves the file(s) and a setup sheet beside them.
    private func exportSubset(_ request: SubsetExportRequest) async {
        guard let job = jobForExport(), !job.toolpaths.isEmpty else { return }
        let project = self.project
        let groupName = request.group.flatMap { project.toolpathGroup(id: $0)?.name }
        var subset = request.group.flatMap { JobSubset.Request.group($0, in: project) }
            ?? JobSubset.Request.toolpaths(request.operationIDs, in: project)
        var output: JobSubset.Output
        do {
            output = try JobSubset.make(project, job: job, request: subset)
        } catch {
            alert = AlertInfo(title: "Can't export the \(subset.label)", message: error.localizedDescription)
            return
        }
        if output.offersFullRetract {
            let ask = NSAlert()
            ask.messageText = "Retract fully between cuts?"
            ask.informativeText = "The \(subset.label) runs after toolpaths it isn't in: "
                + output.assumedCut.map { "\($0.name) (T\($0.tool.number))" }.joined(separator: ", ")
                + ". Its links stay low over the material those clear, so cut them first. If they weren't cut, retracting "
                + "fully between cuts keeps every link above the material (the job is generated again for this file)."
            ask.addButton(withTitle: "Keep Links Low")
            ask.addButton(withTitle: "Retract Fully")
            ask.addButton(withTitle: "Cancel")
            switch ask.runModal() {
            case .alertFirstButtonReturn: break
            case .alertSecondButtonReturn:
                subset.fullRetract = true
                let request = subset
                do {
                    output = try await Task.detached(priority: .userInitiated) { try JobSubset.make(project, request: request) }.value
                } catch {
                    alert = AlertInfo(title: "Can't export the \(subset.label)", message: error.localizedDescription)
                    return
                }
            default: return
            }
        }
        // The checks of the job the file is cut from (generated again with full retracts, when asked): the subset's
        // toolpaths' warnings, and every error, whichever toolpath it's under; then the subset's own and its files'.
        let review = ExportReview(jobIssues: output.job.issues, fileIssues: output.issues.map { (nil, $0) },
                                  operations: project.operations, scope: Set(output.included.map(\.id)))
        guard ExportChecks.confirm(review, what: "the \(subset.label)" + (output.files.count > 1 ? " (\(output.files.count) files)" : ""))
        else { return }
        let post = output.post
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: post.fileExtension, conformingTo: .plainText) ?? .plainText]
        let base = project.name.isEmpty ? "Untitled" : project.name
        let part = groupName ?? (output.included.count == 1 ? output.included[0].name : "selected")
        panel.nameFieldStringValue = base + " - " + part + "." + post.fileExtension
        var message = "Saves the \(subset.label): \(output.included.count) toolpath\(output.included.count == 1 ? "" : "s")"
        if output.files.count > 1 { message += " in \(output.files.count) files, named after this one" }
        message += ", and a setup sheet beside it."
        if !output.skipped.isEmpty { message += " \(output.skipped.count) not included in output are left out." }
        let hidden = output.included.filter(\.isHidden).count
        if hidden > 0 { message += " \(hidden) hidden in the view are included." }
        panel.message = message
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Named as `post --group` names it, an air cut with " (air cut)" (#192).
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let paths = AirCut.paths(output.files, stem: folder.appendingPathComponent(stem).path, airCut: subset.airCut != nil,
                                 fileExtension: post.fileExtension)
        if let problem = AirCut.namingProblemOnDisk(paths, airCut: subset.airCut != nil) {
            alert = AlertInfo(title: "Not saved", message: problem)
            return
        }
        let names = paths.map { ($0 as NSString).lastPathComponent }
        do {
            for (file, path) in zip(output.files, paths) {
                try file.gcode.data(using: .ascii, allowLossyConversion: true)?.write(to: URL(fileURLWithPath: path))
            }
            let sheet = SetupSheet.html(project: output.project, job: output.job, gcodeFile: names.first, checks: output.issues,
                                        part: output.setupSheetLines)
            try Data(sheet.utf8).write(to: folder.appendingPathComponent(stem + " setup sheet.html"))
        } catch {
            alert = AlertInfo(title: "Couldn't save G-code", message: error.localizedDescription)
        }
    }

    /// Saves a restart file from the restart sheet, after reviewing what's left to check, as Export does: the job's
    /// checks on the toolpaths the restart cuts (and every error in the job), then the restart's own and its file's.
    private func saveRestart(_ output: Restart.Output) {
        // Never from toolpaths made before an edit (Restart Here opens the sheet on the job as it was).
        guard let job = jobForExport() else { return }
        let cut = Set(output.toolpaths.map(\.sourceOperationID))
        let review = ExportReview(jobIssues: job.issues, fileIssues: output.issues.map { (nil, $0) }, operations: project.operations,
                                  scope: cut)
        guard ExportChecks.confirm(review, what: "the restart") else { return }
        let ext = output.post.fileExtension
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ext, conformingTo: .plainText) ?? .plainText]
        panel.nameFieldStringValue = (project.name.isEmpty ? "Untitled" : project.name) + (output.file.suffix ?? "") + "." + ext
        panel.message = output.fileCount > 1 ? "Save a restart that replaces only the file that was running" : "Save a restart for \(output.post.name)"
        guard panel.runModal() == .OK, var url = panel.url else { return }
        // An air cut of the restart keeps " (air cut)" in its name, put back when it was taken out (#192).
        let isAir = output.file.suffix?.hasPrefix(AirCut.marker) == true
        let chosen = url.deletingPathExtension().lastPathComponent
        if isAir, !chosen.contains("(air cut)") {
            url = url.deletingLastPathComponent().appendingPathComponent(chosen + AirCut.marker + "." + ext)
        }
        if let problem = AirCut.namingProblemOnDisk([url.path], airCut: isAir) {
            alert = AlertInfo(title: "Not saved", message: problem)
            return
        }
        do {
            try output.file.gcode.data(using: .ascii, allowLossyConversion: true)?.write(to: url)
        } catch {
            alert = AlertInfo(title: "Couldn't save the restart", message: error.localizedDescription)
        }
    }

    private func noPost() {
        alert = AlertInfo(title: "Can't export G-code",
                          message: PostProcessors.unavailableReason(for: project.machine) ?? "No post processor for this machine.")
    }

    /// The Export panel's nest report checkboxes: the report (on when the job has 2 or more parts) and the parts list.
    private static func reportAccessory(on: Bool, labels settings: LabelSettings) -> (view: NSView, report: NSButton, csv: NSButton, labels: NSButton) {
        let report = NSButton(checkboxWithTitle: "Save a nest report (part IDs, yield, leftover)", target: nil, action: nil)
        report.state = on ? .on : .off
        let csv = NSButton(checkboxWithTitle: "Save a parts list (CSV)", target: nil, action: nil)
        csv.state = .off
        let labels = NSButton(checkboxWithTitle: "Save part labels to print (\(settings.template.label))", target: nil, action: nil)
        labels.state = on ? .on : .off
        let stack = NSStackView(views: [report, csv, labels])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        return (stack, report, csv, labels)
    }

    /// File ▸ Export Part Labels…: a page of labels to print at 100 %, one per part cut free, on the label stock chosen
    /// (kept with the project), with QR codes if asked for.
    private func exportPartLabels() {
        guard let job = jobForExport(), !job.toolpaths.isEmpty else { return }
        guard project.stock.rotary == nil else {
            alert = AlertInfo(title: "No part labels for a rotary job", message: "Part labels are for parts cut from flat sheets.")
            return
        }
        let report = NestReport(project: project, job: job)
        guard !report.parts.isEmpty else {
            alert = AlertInfo(title: "No parts to label", message: "No closed shape is cut free all the way round and through. "
                              + "The nest report lists the shapes that aren't parts, with why.")
            return
        }
        var settings = project.labelSettings ?? LabelSettings()
        let template = NSPopUpButton(frame: .zero, pullsDown: false)
        for t in LabelTemplate.allCases { template.addItem(withTitle: t.label) }
        template.selectItem(at: LabelTemplate.allCases.firstIndex(of: settings.template) ?? 0)
        let qr = NSButton(checkboxWithTitle: "QR code of each label's text (no web address)", target: nil, action: nil)
        qr.state = settings.qrCode ? .on : .off
        let row = NSStackView(views: [NSTextField(labelWithString: "Labels:"), template])
        let box = NSStackView(views: [row, qr])
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 6
        box.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = (project.name.isEmpty ? "Untitled" : project.name) + " labels.html"
        panel.message = "\(report.parts.count) label\(report.parts.count == 1 ? "" : "s"), one per part. Open it in a browser and print at 100 %."
        panel.accessoryView = box
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.template = LabelTemplate.allCases[max(0, template.indexOfSelectedItem)]
        settings.qrCode = qr.state == .on
        if settings != project.labelSettings { document.project.labelSettings = settings }
        do {
            try Data(PartLabels.html(report, material: project.stock.materialName, settings: settings).utf8).write(to: url)
        } catch {
            alert = AlertInfo(title: "Couldn't save the part labels", message: error.localizedDescription)
        }
    }

    /// File ▸ Export Nest Report…: each sheet's parts with their IDs and sizes, the yield, the leftover strip and the
    /// closed shapes that aren't parts; with a parts list (CSV) beside it if asked for.
    private func exportNestReport() {
        guard let job = jobForExport(), !job.toolpaths.isEmpty else { return }
        guard project.stock.rotary == nil else {
            alert = AlertInfo(title: "No nest report for a rotary job", message: "A nest report lists the parts cut from flat sheets.")
            return
        }
        let report = NestReport(project: project, job: job)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        let base = project.name.isEmpty ? "Untitled" : project.name
        panel.nameFieldStringValue = base + " nest report.html"
        panel.message = report.summaryLine()
        let csv = NSButton(checkboxWithTitle: "Also save a parts list (CSV)", target: nil, action: nil)
        csv.state = .off
        let box = NSStackView(views: [csv])
        box.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        panel.accessoryView = box
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(report.page().utf8).write(to: url)
            if csv.state == .on {
                let stem = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " nest report", with: "")
                try Data(report.csv().utf8).write(to: url.deletingLastPathComponent().appendingPathComponent(stem + " parts.csv"))
            }
        } catch {
            alert = AlertInfo(title: "Couldn't save the nest report", message: error.localizedDescription)
        }
    }

    /// Saves a printable setup sheet: material and zero, tools in order, run order with times, clamps, open checks.
    private func exportSetupSheet() {
        guard let job = jobForExport(), !job.toolpaths.isEmpty else { return }
        var checks: [GCodeCheck.Issue] = []
        if let output = JobExport.files(project, job: job) {
            for file in output.files {
                checks += GCodeCheck.run(file.gcode, toolpaths: file.toolpaths, project: file.project, dialect: output.post.dialect)
            }
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = (project.name.isEmpty ? "Untitled" : project.name) + " setup sheet.html"
        panel.message = "Save a setup sheet to print or keep beside the machine"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(SetupSheet.html(project: project, job: job, checks: checks).utf8).write(to: url)
        } catch {
            alert = AlertInfo(title: "Couldn't save the setup sheet", message: error.localizedDescription)
        }
    }
}

/// Toolpaths ▸ Nest Parts… open in a sheet.
struct NestRequest: Identifiable {
    let id = UUID()
    let session: NestSession
}

/// A template read and waiting for Add Toolpaths, with the shapes selected when it was chosen.
struct PendingTemplate: Identifiable {
    let id = UUID()
    var template: ToolpathTemplate
    var selection: [UUID]
}

/// Developer capture state for the Vectric post sheet.
struct DebugPost: Identifiable {
    let id = UUID()
    var pp: VectricPost
}

/// Developer capture state for the machine setup assistant.
struct DebugSetup: Identifiable {
    let id = UUID()
    var selection: String
    var step: MachineSetupView.Step
}

struct AlertInfo: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// View controls floating over the 3D view.
struct ViewportOverlay: View {
    @Bindable var workspace: Workspace
    let project: Project

    var body: some View {
        HStack(spacing: 8) {
            Picker("View", selection: Binding(get: { workspace.shownView }, set: { workspace.viewPreset = $0 })) {
                ForEach(ViewPreset.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 150)
            Button { workspace.fitRequest += 1 } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .help("Zoom to fit (⌘0)")
            Menu {
                Toggle("Vectors", isOn: $workspace.showVectors)
                Toggle("Toolpaths", isOn: $workspace.showToolpaths)
                Toggle("Rapid Moves", isOn: $workspace.showRapids)
                Toggle("3D Model Preview", isOn: $workspace.showModelPreview)
                Toggle("Part Labels", isOn: $workspace.showPartLabels)
                Divider()
                Toggle("Toolpaths While Simulating", isOn: $workspace.showToolpathsWhileSimulating)
            } label: {
                Label("Show", systemImage: "eye")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose what the canvas shows")
            if project.isTwoSided {
                SideSwitch(workspace: workspace, project: project)
            }
            if workspace.isGenerating {
                ProgressView().controlSize(.small).padding(.leading, 4)
            }
        }
        .controlSize(.small)
        .padding(6)
        .nativeGlass(cornerRadius: 10)
    }
}

/// On a two-sided job (#175): which side the canvas shows (keys 1 and 2), with side B tinted and titled "Side B (turned
/// over)".
struct SideSwitch: View {
    @Bindable var workspace: Workspace
    let project: Project

    var body: some View {
        HStack(spacing: 6) {
            Picker("Side", selection: Binding(get: { workspace.side }, set: { workspace.show(side: $0, project: project) })) {
                Text("Side A").tag(FlipSide.a)
                Text("Side B").tag(FlipSide.b)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 120)
            .help("Show side A or side B (keys 1 and 2). Side B is the board turned over \(project.flip?.axis.turn ?? ""); the other side's outlines show through it.")
            Text(workspace.sideTitle(project) ?? "")
                .font(.caption.weight(.semibold))
                .foregroundStyle(workspace.side == .b ? Color(simd: Workspace.sideBTint) : .secondary)
                .fixedSize()
        }
        .padding(.leading, 4)
    }
}

/// Shown on an empty canvas: the two ways to get started.
struct EmptyCanvasHint: View {
    @Binding var project: Project
    let workspace: Workspace
    let importAction: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.on.circle")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("No Vectors Yet").font(.title3.weight(.semibold))
            Text("Draw a shape or add text, or drop DXF, SVG, PDF or 3D model files here.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Menu("Add Shape") { AddShapeMenu(project: $project, workspace: workspace) }
                    .fixedSize()
                Button("Import…", action: importAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .nativeGlass(cornerRadius: 18)
    }
}

/// Highlight shown while files are dragged over the canvas.
struct DropTargetOverlay: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .padding(6)
            Label("Drop vectors or 3D models to import, or a .tap file to simulate", systemImage: "arrow.down.doc")
                .font(.headline)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .nativeGlass(cornerRadius: 12)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Liquid Glass on macOS 26, a regular material before that.
    @ViewBuilder
    func nativeGlass(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}
