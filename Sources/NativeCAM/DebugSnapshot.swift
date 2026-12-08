import AppKit
import CAMCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Developer check:
///   NativeCAM -NativeCAMSnapshotProject <project.nativecam> -NativeCAMSnapshotOut <out-dir>
/// renders the main window and the finished simulation offscreen to PNGs, then quits. The `-Key value` form is read
/// from the user-defaults argument domain, so AppKit doesn't treat the paths as documents to open.
///
/// With `-NativeCAMSnapshotTemplate <template.nativecamtemplate>` it first applies that template to the project (with
/// its job setup when `-NativeCAMSnapshotTemplateSetup YES`, and `-NativeCAMSnapshotTemplateMissing create|skip` for the
/// layers the design lacks; unset, the sheet waits for that choice and the toolpaths are added empty), logs Toolpaths ▸ Apply Template's items (the templates
/// folder can be pointed elsewhere with `-NativeCAMTemplatesFolder <dir>`) and what each toolpath found, draws the
/// Apply Template sheet and the save panel's options, then snapshots the project with the template applied.
/// `-NativeCAMSnapshotImport <file.dxf|svg|pdf>` first imports vectors into the project as File ▸ Import does (one shape
/// per layer), logging each shape's layer.
///
/// With `-NativeCAMSnapshotNest YES` it nests every part as Toolpaths ▸ Nest Parts… does (300 layouts, or
/// `-NativeCAMSnapshotNestLayouts n`, so the result repeats), logs the layout and checks it with the parts' exact
/// outlines, draws the Nest Parts sheet (nest-sheet.png) and the toolpaths from above before and after
/// (nest-before.png, nest-after.png), then snapshots the project with the parts moved.
///
/// With `-NativeCAMSnapshotFromModel YES` it opens Toolpaths ▸ 2.5D from 3D Model… on the first flat 3D model
/// (from-model-sheet.png), makes what it makes and checks that nothing cuts into the model, and draws a derived shape's
/// and the model's inspector (inspector-derived.png, inspector-model.png); see `fromModel`.
/// With `-NativeCAMSnapshotInlay YES` it makes an inlay pair from every closed vector as Add Toolpath ▸ Inlay… does,
/// with `-NativeCAMSnapshotInlayBoundary margin|vector|board` and, with `-NativeCAMSnapshotInlayRaster YES`, the V-bit
/// clearing the flats in raster lines. It draws the dialog for each boundary (inlay-sheet-*.png), logs the pair and its
/// checks, draws the plug's inspector with its pocket depth changed so the offer to update the pocket shows
/// (inspector-inlay-mismatch.png), then snapshots the project with the pair added.
///
/// With `-NativeCAMSnapshotRestart YES` it draws File ▸ Export Restart…'s sheet at pass 2 of the second toolpath
/// (restart-sheet.png), exactly at a line (restart-sheet-line.png) and past the end (restart-sheet-refused.png), and logs
/// each restart's header and checks.
///
/// With `-NativeCAMSnapshotCalibration YES` it saves the calibration programs for the project's machine as File ▸
/// Calibration Programs… does (to `calibration/` in the output folder), logs their checks, draws the sheet's Programs tab
/// (calibration-programs.png), fits times made up from slower settings and draws the Enter Times tab with the fit
/// (calibration-fit.png).
///
/// With `-NativeCAMSnapshotSurfacing YES` it builds File ▸ Surface Spoilboard…'s program for the project's machine (whole
/// bed, then a 24 × 36 in board along Y, one way), saves both to `surfacing/` in the output folder as the sheet does, logs
/// each one's plan and checks, and draws the sheet (surfacing-sheet.png, surfacing-sheet-custom.png) and a refusal
/// (surfacing-sheet-refused.png).
///
/// On a two-sided job (#175), `-NativeCAMSnapshotSide B` draws the window and the simulation on side B (the board turned
/// over), with side A's outlines as a ghost through the board; A, or no option, draws side A. Either way it draws each
/// side's canvas from above (side-a-top.png, side-b-top.png) with the registration holes and the rulers, logs where the
/// holes are, and writes the setup sheet (setup-sheet.html).
///
/// For tutorial screenshots it can also put the window in a state, each drawn to its own PNG (see `windowHooks`):
/// `-NativeCAMSnapshotSelect <n|name>` selects a toolpath (window-selected.png, #384); `-NativeCAMSnapshotSimProgress
/// <0.4|40%|move:N>` pauses the simulation part way (window-sim.png, sim-progress-iso.png, sim-progress-top.png, #363);
/// `-NativeCAMSnapshotCanvasNotice YES` shows the note a refused drag of a derived shape gives
/// (window-canvas-notice.png, #370); and `-NativeCAMSnapshotFromModelMenu YES` draws 2.5D from 3D Model… greyed out with
/// each reason (from-model-menu-*.png, #370).
///
/// With `-NativeCAMSnapshotLaunch YES` it draws the launch window, shown when the app opens with no project, with the
/// snapshot project as its one recent project (launch-window.png) and with none (launch-window-empty.png).
enum DebugSnapshot {
    static var requested: (project: String, outDir: String)? {
        let d = UserDefaults.standard
        guard let project = d.string(forKey: "NativeCAMSnapshotProject"), let out = d.string(forKey: "NativeCAMSnapshotOut") else { return nil }
        return (project, out)
    }

    @MainActor
    static func run(projectPath: String, outDir: String) {
        // Called from App.init before any scene exists. Pumping the run loop here (outside any dispatch block)
        // lets SwiftUI updates and main-actor tasks run between steps.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let out = URL(fileURLWithPath: outDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: projectPath)),
              let loaded = try? Project.decode(data) else {
            print("snapshot: can't read \(projectPath)")
            exit(1)
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func log(_ s: String) { FileHandle.standardError.write(("snapshot: " + s + "\n").data(using: .utf8)!) }
        log("start")
        var project = loaded
        if let path = UserDefaults.standard.string(forKey: "NativeCAMSnapshotImport") {
            let url = URL(fileURLWithPath: path)
            do {
                // File ▸ Import's import, shared with the command line's.
                let file = try project.importFile(at: url)
                project.bindVectors()
                for shape in project.shapes where file.shapeIDs.contains(shape.id) { log("import \(shape.name): layer “\(shape.layer)”") }
            } catch {
                log("import failed: \(error.localizedDescription)")
            }
        }
        if let path = UserDefaults.standard.string(forKey: "NativeCAMSnapshotTemplate") {
            project = applyTemplate(path, to: project, out: out, log: log, spin: spin)
        }
        if UserDefaults.standard.bool(forKey: "NativeCAMSnapshotNest") {
            project = nest(project, out: out, log: log, spin: spin)
        }
        if UserDefaults.standard.bool(forKey: "NativeCAMSnapshotInlay") {
            project = inlay(project, out: out, log: log, spin: spin)
        }
        if UserDefaults.standard.bool(forKey: "NativeCAMSnapshotFromModel") {
            project = fromModel(project, out: out, log: log, spin: spin)
        }
        if UserDefaults.standard.bool(forKey: "NativeCAMSnapshotCalibration") {
            calibration(project, out: out, log: log, spin: spin)
        }
        if UserDefaults.standard.bool(forKey: "NativeCAMSnapshotSurfacing") {
            surfacing(project, out: out, log: log, spin: spin)
        }
        if UserDefaults.standard.bool(forKey: "NativeCAMSnapshotRestart") {
            restart(project, out: out, log: log, spin: spin)
        }

        if UserDefaults.standard.bool(forKey: "NativeCAMSnapshotLaunch") {
            let none = LaunchActions(newProject: {}, openProject: {}, openRecent: { _ in }, newDemo: { _ in })
            let recents = [URL(fileURLWithPath: projectPath)]
            render(LaunchView(recents: recents, actions: none), size: LaunchView.size, out: out, name: "launch-window.png", spin: spin)
            render(LaunchView(recents: [], actions: none), size: LaunchView.size, out: out, name: "launch-window-empty.png", spin: spin)
            log("launch window drawn with \(recents.count) recent project and with none")
        }

        let side: FlipSide = project.isTwoSided && UserDefaults.standard.string(forKey: "NativeCAMSnapshotSide")?.uppercased() == "B" ? .b : .a

        // The job, generated here first so the window's picture can wait for the 3D view to show all of it (#394).
        let ws = Workspace()
        ws.regenerate(project, debounce: false)
        let deadline = Date().addingTimeInterval(30)
        while ws.job == nil && Date() < deadline { spin(0.05) }
        log("job ready: \(ws.job != nil)")
        ws.show(side: side, project: project)
        ws.rebuildLines(project)
        let shownScene = ws.viewportScene(project)
        let expected = ViewportContent(toolpaths: ws.pathLineToolpaths, model: shownScene.heightField != nil || shownScene.rotary?.radial != nil)
        if side != .a { ws.show(side: .a, project: project) }
        frameCheckSelfTest(log: log)

        // 1. The whole window (sidebar, viewport, inspector), as the window server composites it.
        captureWindow(project, side: side, expected: ws.job == nil ? nil : expected, out: out, log: log, spin: spin)
        // The window put in a state for a tutorial (#363, #370, #384), each to its own PNG; see DebugSnapshotHooks.
        windowHooks(project, side: side, out: out, log: log, spin: spin)

        // 2. The finished simulation through the real Metal renderer.
        if project.isTwoSided { twoSides(project, workspace: ws, side: side, out: out, log: log) }
        ws.startSimulation(project)
        // Part way through, with -NativeCAMSnapshotSimProgress (#363): sim-progress-iso.png and sim-progress-top.png.
        if let text = UserDefaults.standard.string(forKey: "NativeCAMSnapshotSimProgress"), let point = SimulationTimeline.Point(text),
           let timeline = ws.session?.timeline {
            do {
                let t = try timeline.time(at: point)
                ws.isPlaying = false
                ws.seek(to: t)
                // The last move finished by then (a pause between toolpaths isn't one), and the toolpath under way.
                let i = timeline.stepIndex(at: t)
                let move = i.flatMap { timeline.steps[...$0].last(where: { $0.move != nil && $0.startTime + $0.duration <= t + 1e-9 })?.move } ?? 0
                let name = i.map { timeline.toolpaths[timeline.steps[$0].toolpathIndex].name } ?? "?"
                log("sim progress: \(duration(t)) of \(duration(timeline.duration)), move \(move) of \(timeline.moveCount), in \(name)")
                for preset in [ViewPreset.iso, .top] {
                    if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: preset) {
                        write(img, to: out.appendingPathComponent("sim-progress-\(preset.rawValue).png"))
                    }
                }
            } catch {
                log("check FAIL: -NativeCAMSnapshotSimProgress \(text): \(error.localizedDescription)")
            }
        }
        ws.jumpToEnd()
        let scene = ws.viewportScene(project)
        for preset in [ViewPreset.iso, .top] {
            if let img = ViewportRenderer.snapshot(scene: scene, width: 1600, height: 1000, preset: preset) {
                write(img, to: out.appendingPathComponent("sim-\(preset.rawValue).png"))
            }
        }
        // The iso view from underneath: the block's bottom face, open under the through cuts.
        if let img = ViewportRenderer.snapshot(scene: scene, width: 1600, height: 1000, preset: .iso, below: true) {
            write(img, to: out.appendingPathComponent("sim-below.png"))
        }
        // Compare (#172) on a flat job it can judge (a 3D model, or a 2.5D toolpath it can judge): the finished stock coloured, from
        // above and in iso (sim-deviation.png, sim-deviation-iso.png), with the legend and the summary popover
        // (deviation-legend.png, deviation-summary.png), and the summary logged.
        if DeviationTarget.appRefusal(for: project) == nil {
            ws.setDeviation(true, project: project)
            let until = Date().addingTimeInterval(120)
            while ws.deviation?.report == nil && ws.deviationProblem == nil && Date() < until { spin(0.05) }
            if let problem = ws.deviationProblem { log("deviation: \(problem)") }
            if let report = ws.deviation?.report {
                report.lines(units: project.displayUnits).forEach { log("deviation: \($0)") }
                let compared = ws.viewportScene(project)
                log("deviation overlay in scene: \(compared.deviation != nil)")
                for (preset, name) in [(ViewPreset.top, "sim-deviation.png"), (.iso, "sim-deviation-iso.png")] {
                    if let img = ViewportRenderer.snapshot(scene: compared, width: 1600, height: 1000, preset: preset) {
                        write(img, to: out.appendingPathComponent(name))
                    }
                }
                render(DeviationLegend(workspace: ws, project: project), size: NSSize(width: 330, height: 170), out: out,
                       name: "deviation-legend.png", spin: spin)
                render(DeviationSummary(workspace: ws, project: project), size: NSSize(width: 420, height: 420), out: out,
                       name: "deviation-summary.png", spin: spin)
                // The probe, pinned at the worst place (deviation-probe.png), and a pick from the top view landing on it.
                if let spot = report.gouges.first ?? report.leftovers.first {
                    func check(_ name: String, _ ok: Bool) { log("check \(ok ? "PASS" : "FAIL"): \(name)") }
                    let at = Vec2(spot.x, spot.y)
                    ws.pinProbe(at: at)
                    if let r = ws.deviationReading(at: at), let probe = ws.pinnedProbe {
                        log("deviation probe: \(r.value) mm (vertical \(r.vertical)) at \(at), model \(r.target), stock \(r.height), "
                            + "cut deepest by \(probe.hit.flatMap(ws.toolpathName) ?? "?") move \(probe.hit?.move ?? 0)")
                        check("the probe reads the worst place's own value", abs(Double(r.value) - spot.deviation) < 0.002)
                    }
                    render(DeviationLegend(workspace: ws, project: project), size: NSSize(width: 330, height: 260), out: out,
                           name: "deviation-probe.png", spin: spin)
                    if let renderer = ViewportRenderer() {
                        renderer.update(scene: compared)
                        let aspect: Float = 1.6
                        renderer.camera = renderer.fittedCamera(preset: .top, aspect: aspect)
                        // Centred over the place, as a user looking at it would be: from the whole sheet's top view, the
                        // perspective hides the bottom of a narrow cut (a profile cut inside its outline) behind its wall.
                        renderer.camera.target = SIMD3(Float(spot.x), Float(spot.y), renderer.camera.target.z)
                        let cam = renderer.camera
                        let viewProj: simd_float4x4 = ViewportCamera.projection(fovY: cam.fovY, aspect: aspect, near: 1, far: 100_000)
                            * cam.viewMatrix
                        let surface = SIMD4<Float>(Float(spot.x), Float(spot.y), ws.deviationReading(at: at)?.height ?? 0, 1)
                        let clip = viewProj * surface
                        let picked = renderer.pickHeightField(ndc: SIMD2(clip.x / clip.w, clip.y / clip.w), aspect: aspect)
                        let off = picked.map { Vec2(Double($0.x), Double($0.y)).distance(to: at) } ?? .infinity
                        log("deviation pick from the top view: \(String(format: "%.3f", off)) mm from the place")
                        check("a pick from the top view lands on the place", off < 2 * (ws.deviation?.cellSize ?? 1))
                    }
                    ws.pinnedProbe = nil
                }
            } else {
                log("deviation: no summary within 120 s")
            }
            ws.setDeviation(false, project: project)
        }
        // A tiled job just as its second tile starts, the first one cut in place.
        if let count = ws.tileCount, count > 1 {
            ws.seek(toTile: 1)
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .top) {
                write(img, to: out.appendingPathComponent("sim-tile-2.png"))
            }
            ws.jumpToEnd()
        }
        // A rotary job half way through its first turn of the blank.
        if let turn = ws.session?.timeline.steps.first(where: { $0.turn != nil }) {
            ws.seek(to: turn.startTime + turn.duration / 2)
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .iso) {
                write(img, to: out.appendingPathComponent("sim-turning.png"))
            }
        }
        // 3. Toolpaths (no simulation) from the iso view, then each toolpath with corner reliefs selected in the top
        // view, so its corner marks show (corners-op-N.png), with the reason for each one drawn in orange.
        ws.stopSimulation(project)
        if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .iso) {
            write(img, to: out.appendingPathComponent("toolpaths-iso.png"))
        }
        // A Turned Profile selected (#176): from above, its centreline, mirrored profile, jaw and clearance zones
        // (turning-top.png), and the turned surface on the blank before cutting (turning-preview.png).
        if project.stock.rotary != nil, let t = ws.zonedTurning(project) {
            ws.selection = [.operation(t.op.id)]
            ws.rebuildLines(project)
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .top) {
                write(img, to: out.appendingPathComponent("turning-top.png"))
            }
            ws.showToolpaths = false
            ws.rebuildLines(project)
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .iso) {
                write(img, to: out.appendingPathComponent("turning-preview.png"))
            }
            ws.showToolpaths = true
            ws.selection = []
            ws.rebuildLines(project)
            let refused = ws.job?.toolpaths.first { $0.sourceOperationID == t.op.id }?.errors ?? []
            log("turning \(t.op.name): \(refused.isEmpty ? "turns" : "refused: " + refused.joined(separator: " "))")
            log("turning preview: \(ws.rotaryModelPreview.map { "\($0.columns)×\($0.rows) radii" } ?? "none")")
        }
        // A tiled job from above, with its tile lines, overlaps and registration holes, and its setup sheet.
        if let job = ws.job, job.tiling != nil {
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .top) {
                write(img, to: out.appendingPathComponent("tiles-top.png"))
            }
            try? Data(SetupSheet.html(project: project, job: job).utf8).write(to: out.appendingPathComponent("setup-sheet.html"))
        }
        // A job of 2 or more parts from above with View ▸ Show Part Labels on, a sheet at a time (part-labels.png,
        // part-labels-sheet-2.png, …), with its nest report (#179).
        if let job = ws.job, project.stock.rotary == nil {
            let report = NestReport(project: project, job: job)
            if report.parts.count >= 2 {
                log("parts: \(report.summaryLine())")
                ws.showPartLabels = true
                for k in 0..<project.sheetCount {
                    ws.show(sheet: k, project: project)
                    ws.rebuildLines(project)
                    let name = k == 0 ? "part-labels.png" : "part-labels-sheet-\(k + 1).png"
                    if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .top) {
                        write(img, to: out.appendingPathComponent(name))
                    }
                }
                ws.show(sheet: 0, project: project)
                ws.showPartLabels = false
                ws.rebuildLines(project)
                try? Data(report.page().utf8).write(to: out.appendingPathComponent("nest-report.html"))
                let labels = PartLabels.html(report, material: project.stock.materialName, settings: project.labelSettings ?? LabelSettings())
                try? Data(labels.utf8).write(to: out.appendingPathComponent("part-labels.html"))
            }
        }
        for (i, op) in project.operations.enumerated() {
            guard let corners = ws.job?.toolpaths.first(where: { $0.sourceOperationID == op.id && $0.reliefCorners != nil })?.reliefCorners,
                  !corners.isEmpty else { continue }
            ws.selection = [.operation(op.id)]
            ws.rebuildLines(project)
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .top) {
                write(img, to: out.appendingPathComponent("corners-op-\(i).png"))
            }
            for corner in corners { if let reason = CanvasController.flagReason(corner) { log("corner \(op.name): \(reason)") } }
        }
        // Each profile with tabs or chosen starts selected in the top view, so its tab and start marks show
        // (tabs-op-N.png), with the reason for each flagged tab.
        for (i, op) in project.operations.enumerated() {
            let tps = ws.job?.toolpaths.filter { $0.sourceOperationID == op.id } ?? []
            let tabs = tps.flatMap { $0.tabMarks ?? [] }, starts = tps.flatMap { $0.startMarks ?? [] }
            guard !tabs.isEmpty || !starts.isEmpty else { continue }
            ws.selection = [.operation(op.id)]
            ws.rebuildLines(project)
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .top) {
                write(img, to: out.appendingPathComponent("tabs-op-\(i).png"))
            }
            log("tabs \(op.name): \(tabs.filter(\.cut).count) cut (\(tabs.filter(\.placed).count) placed by hand), \(starts.count) starts")
            for tab in tabs { if let flag = tab.flag { log("tab \(op.name): \(flag)") } }
            for start in starts where start.moved > 0.5 { log("start \(op.name): moved \(String(format: "%.1f", start.moved)) mm") }
        }
        // Each rest toolpath selected in the top view, so its rest areas are shaded (rest-op-N.png).
        for (i, op) in project.operations.enumerated() {
            guard let areas = ws.job?.toolpaths.last(where: { $0.sourceOperationID == op.id && $0.restAreas != nil })?.restAreas else { continue }
            ws.selection = [.operation(op.id)]
            ws.rebuildLines(project)
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .top) {
                write(img, to: out.appendingPathComponent("rest-op-\(i).png"))
            }
            let regions = Region.nest(areas)
            log("rest \(op.name): \(regions.count) areas, \(String(format: "%.1f", regions.reduce(0) { $0 + $1.area })) mm²")
        }
        ws.selection = []
        ws.rebuildLines(project)
        // 4. Each inspector at full height, sections below the fold included, and the checks Export runs.
        renderInspectors(project, workspace: ws, out: out, spin: spin)
        sidebarChecks(project, workspace: ws, out: out, log: log, spin: spin)
        exportCheck(project, job: ws.job, out: out, log: log, spin: spin)
        groupsCheck(project, workspace: ws, out: out, log: log, spin: spin)
        starterLibraryCheck(log: log)
        interactionSelfCheck(project, log: log)
        print("snapshot: wrote PNGs to \(out.path)")
        exit(0)
    }

    /// A window AppKit leaves where it's put, even almost entirely off the screen.
    class OffscreenWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// The main window to window.png, once it has drawn a real frame.
    ///
    /// `cacheDisplay` and a Core Animation render can't draw the Metal viewport or the sidebar's and inspector's
    /// materials (they came out white and pink, #101), so the picture is the window server's, as
    /// `scripts/capture-window.sh` takes it. That needs the window opaque, on screen and drawn: it's put all but one
    /// column of points past the screen's right edge, so it's on screen (AppKit doesn't draw a window it thinks is
    /// hidden) without showing, and captured again until the frame passes `frameProblem` (up to a minute).
    ///
    /// A real frame isn't enough (#394): a heavy 3D job's window shows the empty stock box until its toolpaths and model
    /// preview are generated and drawn. So the picture must also be taken after the 3D view has finished a frame that
    /// shows `expected` (the toolpaths and model snapshot mode's own workspace has for the job, `ViewportDrawLog`);
    /// otherwise, after the minute, the check fails and says what was missing. nil when the job couldn't be generated.
    @MainActor
    private static func captureWindow(_ project: Project, side: FlipSide = .a, expected: ViewportContent?, out: URL,
                                      log: (String) -> Void, spin: (Double) -> Void) {
        let host = NSHostingView(rootView: ContentView(document: .constant(NativeCAMDocument(project: project)), side: side)
            .environment(ToolLibraryStore.shared))
        let window = OffscreenWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 900),
                                     styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            window.setFrameOrigin(NSPoint(x: screen.frame.maxX - 1, y: screen.visibleFrame.minY))
        }
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        log("window created")
        let started = Date()
        spin(2)
        /// Why the picture taken at `taken` isn't of the job, or nil when it is.
        func judge(_ image: CGImage?, taken: Date) -> String? {
            guard let image else { return "the window server gave no picture" }
            if let problem = frameProblem(image) { return problem }
            return jobDrawnProblem(expected: expected, drawn: ViewportDrawLog.shared.last, taken: taken)
        }
        var taken = Date()
        var image = DebugCapture.image(of: window)
        var problem = judge(image, taken: taken)
        while problem != nil, image != nil, Date().timeIntervalSince(started) < 60 {
            spin(0.5)
            taken = Date()
            image = DebugCapture.image(of: window)
            problem = judge(image, taken: taken)
        }
        let waited = String(format: "%.1f", Date().timeIntervalSince(started))
        if let image {
            write(image, to: out.appendingPathComponent("window.png"))
        } else if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            // No window server picture at all: the view as AppKit draws it, which may lack the viewport and materials.
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("window.png"))
        }
        log("window rendered after \(waited) s")
        if let expected, let drawn = ViewportDrawLog.shared.last?.content {
            log("window 3D view drew \(drawn.toolpaths) of \(expected.toolpaths) toolpaths"
                + (expected.model ? ", model \(drawn.model ? "drawn" : "not drawn")" : ""))
        }
        log("check \(problem == nil ? "PASS" : "FAIL"): window.png is a real frame of the job\(problem.map { ": \($0)" } ?? "")")
        window.close()
    }

    /// Why a picture of the window taken at `taken` doesn't show the job (#394), or nil when it does: no frame of the 3D
    /// view finished before it, or the last one lacked toolpaths or the model `expected` has. nil `expected`: not judged.
    static func jobDrawnProblem(expected: ViewportContent?, drawn: (content: ViewportContent, at: Date)?, taken: Date) -> String? {
        guard let expected else { return nil }
        guard let drawn, drawn.at <= taken else { return "the 3D view hadn't finished a frame" }
        return drawn.content.missing(expected)
    }

    /// The window check's own test (#394): a frame of the empty stock box, or of the toolpaths without the model, or one
    /// finished after the picture, doesn't pass for a job with both; one that shows them does.
    static func frameCheckSelfTest(log: (String) -> Void) {
        let job = ViewportContent(toolpaths: 3, model: true)
        let now = Date()
        let cases: [(String, (content: ViewportContent, at: Date)?, Bool)] = [
            ("no frame yet", nil, false),
            ("the empty stock box", (ViewportContent(), now), false),
            ("toolpaths without the model", (ViewportContent(toolpaths: 3, model: false), now), false),
            ("a frame finished after the picture", (job, now.addingTimeInterval(1)), false),
            ("the whole job", (job, now), true),
        ]
        let wrong = cases.filter { (jobDrawnProblem(expected: job, drawn: $0.1, taken: now) == nil) != $0.2 }.map(\.0)
        log("check \(wrong.isEmpty ? "PASS" : "FAIL"): window.png waits for the job to be drawn"
            + (wrong.isEmpty ? "" : ": judged wrongly: " + wrong.joined(separator: ", ")))
    }

    /// Why a capture of the main window isn't a real frame, or nil when it is: a sidebar or inspector with nothing drawn
    /// in it, the pink of a material that wasn't drawn, or a see-through window.
    static func frameProblem(_ image: CGImage) -> String? {
        let w = image.width, h = image.height
        guard w > 100, h > 100,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return "the picture is too small to read" }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var opaque = 0, pink = 0
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2]), a = Int(px[i + 3])
            if a > 240 { opaque += 1 }
            if a > 240, r > 230, (90...170).contains(g), (90...170).contains(b), abs(g - b) < 30 { pink += 1 }
        }
        if Double(opaque) < 0.9 * Double(w * h) { return "the window is see-through" }
        if Double(pink) > 0.02 * Double(w * h) { return "a pink block where a material wasn't drawn" }
        // Text and controls in a column of the window: pixels well away from the column's typical brightness.
        func drawn(_ x0: Double, _ x1: Double) -> Bool {
            var lum: [Int] = []
            let ys = Int(Double(h) * 0.12)..<Int(Double(h) * 0.88), xs = Int(Double(w) * x0)..<Int(Double(w) * x1)
            for y in stride(from: ys.lowerBound, to: ys.upperBound, by: 2) {
                for x in stride(from: xs.lowerBound, to: xs.upperBound, by: 2) {
                    let i = (y * w + x) * 4
                    lum.append((299 * Int(px[i]) + 587 * Int(px[i + 1]) + 114 * Int(px[i + 2])) / 1000)
                }
            }
            guard !lum.isEmpty else { return false }
            let median = lum.sorted()[lum.count / 2]
            return Double(lum.filter { abs($0 - median) > 60 }.count) > 0.003 * Double(lum.count)
        }
        if !drawn(0.01, 0.17) { return "nothing drawn in the sidebar" }
        if !drawn(0.80, 0.99) { return "nothing drawn in the inspector" }
        return nil
    }

    /// Draws `view` offscreen at `size` to `out/name`.
    @MainActor
    static func render(_ view: some View, size: NSSize, out: URL, name: String, spin: (Double) -> Void) {
        let host = NSHostingView(rootView: view.environment(ToolLibraryStore.shared).background(Color(nsColor: .windowBackgroundColor)))
        // Borderless, so AppKit doesn't shrink the window to fit the screen.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        if let screen = NSScreen.main { window.setFrameOrigin(screen.visibleFrame.origin) }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        spin(1.5)
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name))
        }
        window.close()
    }

    /// Applies the template at `path` as Toolpaths ▸ Apply Template does, logging the menu and what it found, and draws
    /// the Apply Template sheet (apply-template.png) and the save panel's options (save-template-options.png).
    @MainActor
    private static func applyTemplate(_ path: String, to project: Project, out: URL, log: (String) -> Void,
                                      spin: (Double) -> Void) -> Project {
        let templates = TemplateLibrary.shared
        templates.refresh()
        log("menu Toolpaths: Save Toolpaths as Template… | Apply Template ▸ "
            + (templates.entries.map(\.name) + ["Choose…", "Show Templates Folder"]).joined(separator: " | "))
        if #available(macOS 15, *) {
            // The submenu's SwiftUI items as AppKit builds them.
            let menu = NSHostingMenu(rootView: TemplateMenuItems(templates: templates, apply: { _ in }, choose: {}))
            menu.update()
            spin(0.2)
            log("menu Apply Template items: " + menu.items.map { $0.isSeparatorItem ? "—" : $0.title + ($0.isEnabled ? "" : " (disabled)") }
                .joined(separator: " | "))
        }
        let template: ToolpathTemplate
        do {
            template = try ToolpathTemplate.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        } catch {
            log("template refused: \(error.localizedDescription)")
            return project
        }
        let useSetup = UserDefaults.standard.bool(forKey: "NativeCAMSnapshotTemplateSetup")
        // "create" or "skip": the choice for the template's missing layers (unset, the sheet waits for one).
        let missingChoice = UserDefaults.standard.string(forKey: "NativeCAMSnapshotTemplateMissing")
            .flatMap(ToolpathTemplate.MissingLayers.init(rawValue:))
        let library = ToolLibrary(tools: ToolLibraryStore.shared.tools)
        let missing = template.missingLayers(in: project)
        if !missing.isEmpty { log("template missing layers: \(missing.joined(separator: ", ")); choice \(missingChoice?.rawValue ?? "none")") }
        let result = template.apply(to: project, library: library, useJobSetup: useSetup, missingLayers: missingChoice ?? .addEmpty)
        for row in result.rows {
            let how = row.skipped ? ", skipped" : row.isEmpty ? ", added empty" : ""
            log("template toolpath \(row.name): \(row.rule?.label(project.displayUnits) ?? "needs no vectors"), \(row.shapeCount) vectors\(how)")
        }
        for use in result.tools {
            log("template tool T\(use.tool.number) \(use.tool.name): \(use.inLibrary ? "in the library" : "new")"
                + (use.templateNumber.map { ", T\($0) in the template" } ?? "") + (use.feedsDiffer ? ", the template's feeds" : ""))
        }
        for change in result.setupChanges { log("template setup \(change.setting): \(change.from) → \(change.to)") }
        if let note = result.machineNote { log("template machine: \(note)") }
        if !result.createdLayers.isEmpty { log("template created layers: \(result.createdLayers.joined(separator: ", "))") }
        render(ApplyTemplateSheet(template: template, project: project, library: library, selection: [], useJobSetup: useSetup,
                                  missingChoice: missingChoice, height: 940) { _, _ in },
               size: NSSize(width: 540, height: 940), out: out, name: "apply-template.png", spin: spin)
        let options = TemplateSaveOptions(selectedCount: 2, totalCount: max(3, project.operations.count))
        render(TemplateSaveAccessory(options: options), size: NSSize(width: 460, height: 120), out: out, name: "save-template-options.png", spin: spin)
        return result.project
    }

    /// Nests every part as Toolpaths ▸ Nest Parts… does, logs and checks the layout, draws the sheet and the toolpaths
    /// from above before and after, and returns the project with the parts moved.
    @MainActor
    private static func nest(_ project: Project, out: URL, log: (String) -> Void, spin: (Double) -> Void) -> Project {
        let layouts = UserDefaults.standard.integer(forKey: "NativeCAMSnapshotNestLayouts")
        let sheets = UserDefaults.standard.integer(forKey: "NativeCAMSnapshotNestSheets")
        let session = NestSession(project: project, selection: [])
        session.runNow(evaluations: layouts > 0 ? layouts : 300, sheets: sheets > 0 ? sheets : nil)
        guard let job = session.job, let result = session.result, case let .success(applied)? = session.applied() else {
            log("nest refused: \(session.phase)")
            return project
        }
        let u = project.displayUnits
        log("nest: \(result.placedCount) of \(job.parts.count) parts placed on \(result.sheetCount) sheet\(result.sheetCount == 1 ? "" : "s") "
            + "(\(result.sheets.map { String($0.partCount) }.joined(separator: " + "))), \(result.inHoles.count) in holes, "
            + "\(job.fixed.count) stay put, \(job.keepOuts.count) keep-outs; "
            + String(format: "utilization %.1f%% of %@ %@ used on the last sheet, %.1f%% of the sheets; %d layouts", result.utilization * 100,
                     u.format(result.usedLength), u.symbol, result.sheetUtilization * 100, result.evaluations))
        log("nest settings: spacing \(u.format(session.settings.spacing)) \(u.symbol), margin \(u.format(session.settings.edgeMargin)) \(u.symbol), "
            + "turns \(session.settings.angles.map { String(Int($0)) }.joined(separator: "/")), grain \(session.settings.keepGrain), "
            + "up to \(session.settings.sheetLimit) sheets, part in part \(session.settings.partInPart)")
        for (i, part) in job.parts.enumerated() {
            let where_ = result.placements[i].map { p in
                "sheet \(p.sheet + 1), turned \(Int(p.rotation))°, centre at \(u.format(p.position.x)), \(u.format(p.position.y))"
                    + (result.insideOf[i].map { ", in a hole of \(job.parts[$0].name)" } ?? "")
            } ?? "didn't fit"
            let holes = part.holes.isEmpty ? "" : ", \(part.holes.count) usable hole\(part.holes.count == 1 ? "" : "s")"
            log("nest part \(part.name): \(where_), reach \(u.format(part.reach)) \(u.symbol)\(part.reachToolpath.map { " (\($0))" } ?? "")\(holes)")
        }
        for note in job.notes { log("nest note: \(note)") }
        for name in applied.movedAside { log("nest moved aside: \(name)") }
        for name in applied.leftInPlace { log("nest left in place: \(name)") }
        let problems = Nesting.violations(job.nestingParts, placements: result.placements, sheet: job.sheet, obstacles: job.obstacles,
                                          settings: session.settings)
        log("check \(problems.isEmpty ? "PASS" : "FAIL"): nested parts keep their gaps, margin and clearances\(problems.isEmpty ? "" : ": " + problems.joined(separator: " "))")
        render(NestPartsSheet(session: session, height: 720, isStatic: true) { _ in }, size: NSSize(width: 940, height: 720),
               out: out, name: "nest-sheet.png", spin: spin)
        // The sheet's own path: toolpaths and parts found in the background, a timed search showing its progress, and a
        // new search when a setting changes.
        let live = NestSession(project: project, selection: [])
        live.remembersSettings = false
        live.start()
        func waitForSearch() -> Bool {
            let deadline = Date().addingTimeInterval(60)
            spin(0.5)
            while (live.phase == .preparing || live.searching) && Date() < deadline { spin(0.1) }
            return live.result != nil && !live.searching
        }
        let first = waitForSearch()
        let firstLayouts = live.result?.evaluations ?? 0, firstUpdates = live.updates
        live.settings.spacing += 0.0625.inch
        let second = waitForSearch()
        log("check \(first && second && firstUpdates > 0 && live.updates > firstUpdates ? "PASS" : "FAIL"): live search "
            + "\(firstLayouts) layouts in \(String(format: "%.1f", live.settings.timeLimit)) s (\(firstUpdates) updates), "
            + "then \(live.result?.evaluations ?? 0) after a spacing change")
        func top(_ p: Project, _ name: String) {
            let ws = Workspace()
            ws.regenerate(p, debounce: false)
            let deadline = Date().addingTimeInterval(30)
            while ws.job == nil && Date() < deadline { spin(0.05) }
            // Each sheet of a job nested onto several: nest-after.png, nest-after-sheet-2.png, …
            for k in 0..<p.sheetCount {
                ws.show(sheet: k, project: p)
                let file = k == 0 ? name : name.replacingOccurrences(of: ".png", with: "-sheet-\(k + 1).png")
                if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(p), width: 1600, height: 1000, preset: .top) {
                    write(img, to: out.appendingPathComponent(file))
                }
            }
        }
        top(project, "nest-before.png")
        top(applied.project, "nest-after.png")
        if applied.sheetCount > 1 {
            // Each sheet's job keeps its toolpaths to its own parts, and each file stays in the machine's travel.
            let job = CAMEngine.generate(applied.project)
            let files = JobExport.files(applied.project, job: job)?.files ?? []
            let travel = applied.project.machine.travel
            let inTravel = files.allSatisfy { f in
                f.toolpaths.compactMap(\.cuttingExtents).allSatisfy { $0.min.x >= -1e-6 && $0.max.x <= travel.x && $0.min.y >= -1e-6 && $0.max.y <= travel.y }
            }
            log("check \(files.count >= applied.sheetCount && inTravel ? "PASS" : "FAIL"): \(applied.sheetCount) sheets export as "
                + "\(files.count) files (\(files.compactMap(\.suffix).joined(separator: ",")))\(inTravel ? ", each in travel" : ", one past the travel")")
        }
        return applied.project
    }

    /// File ▸ Surface Spoilboard… for the project's machine: the whole bed, a custom board along Y one way, and a refusal.
    @MainActor
    private static func surfacing(_ project: Project, out: URL, log: (String) -> Void, spin: (Double) -> Void) {
        let machine = project.machine, u = machine.outputUnits
        let tools = ToolLibraryStore.shared.tools
        let folder = out.appendingPathComponent("surfacing", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var custom = SurfacingSheet.Settings()
        custom.wholeBed = false
        custom.width = 24.inch
        custom.height = 36.inch
        custom.along = .y
        custom.direction = .oneWay
        var refused = SurfacingSheet.Settings()
        refused.wholeBed = false
        refused.width = machine.travel.x - 1.inch
        refused.height = 24.inch
        for (name, settings) in [("surfacing-sheet", SurfacingSheet.Settings()), ("surfacing-sheet-custom", custom),
                                 ("surfacing-sheet-refused", refused)] {
            let tool = Surfacing.bits(tools).first { $0.number == settings.toolNumber } ?? Surfacing.bits(tools)[0]
            let options = SurfacingSheet.options(settings, tool: tool, units: u)
            do {
                let program = try Surfacing.program(machine: machine, options: options)
                let plan = program.plan
                log("surfacing \(name): \(Calibration.size(plan.area, u)), \(plan.lines.count) lines, \(plan.entry), "
                    + "about \(Surfacing.time(program.estimatedSeconds)), passed checks: \(program.passedChecks)")
                for issue in program.issues + program.airIssues { log("surfacing \(name) \(issue.severity.rawValue): \(issue.text)") }
                let saved = SurfacingSheet.write(program, to: folder.appendingPathComponent(program.fileName), airCut: true)
                log("surfacing saved: \(saved.written.joined(separator: ", "))")
            } catch {
                log("surfacing \(name) refused: \(error.localizedDescription)")
            }
            render(SurfacingSheet(machine: machine, tools: tools, settings: settings, height: 1300, bedClear: name == "surfacing-sheet"),
                   size: NSSize(width: 640, height: 1300), out: out, name: name + ".png", spin: spin)
        }
    }

    /// File ▸ Calibration Programs… for the project's machine: saves the programs as the sheet does (to `out/calibration`),
    /// logs each one's sections and checks, draws the Programs tab (calibration-programs.png), then fits times made up
    /// from slower settings than the machine's (60% of its accelerations, three quarters of its Z rapid, 40% of its corner
    /// tolerance, a 60°/s rotary axis) and draws the Enter Times tab with the result (calibration-fit.png).
    @MainActor
    private static func calibration(_ project: Project, out: URL, log: (String) -> Void, spin: (Double) -> Void) {
        let machine = project.machine
        let tools = ToolLibraryStore.shared.tools
        let options = Calibration.TimingOptions.defaults(machine.outputUnits)
        let ladderTool = CalibrationSheet.ladderTools(tools).first { $0.shape == .flatEndMill } ?? CalibrationSheet.ladderTools(tools)[0]
        let folder = out.appendingPathComponent("calibration", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let export = CalibrationExport(machine: machine, timing: options, rotary: Calibration.rotaryRefusal(machine) == nil,
                                       ladder: .init(tool: ladderTool, material: project.stock.material))
        // Saved as the sheet saves them (#234): reviewed first, warnings acknowledged (as the snapshot's click), never
        // past an error.
        let review = export.review
        log("calibration review: \(review.decision), \(review.errorCount) errors, \(review.warningCount) warnings, "
            + "sections \(review.sections.map(\.title).joined(separator: ", "))")
        for section in review.sections { for item in section.items { log("calibration \(item.severity.rawValue): \(item.file ?? section.title): \(item.text)") } }
        let unacknowledged = export.write(to: folder, acknowledged: false)
        log("check \(review.decision == .clear || unacknowledged.written.isEmpty ? "PASS" : "FAIL"): nothing is saved past a "
            + "warning that isn't acknowledged")
        let saved = export.write(to: folder, acknowledged: true)
        log("calibration saved: \(saved.written.joined(separator: ", "))")
        for problem in saved.problems { log("calibration problem: \(problem)") }
        if review.decision != .clear {
            render(ExportChecksView(review: review, what: export.what) { _ in }, size: ExportChecksView.size, out: out,
                   name: "calibration-checks.png", spin: spin)
        }
        // Without the programs that couldn't be made (unticked in the sheet), to draw the warnings left to acknowledge.
        let made = CalibrationExport(programs: export.programs)
        if !export.refusals.isEmpty, made.review.decision == .needsAcknowledgement {
            render(ExportChecksView(review: made.review, what: made.what) { _ in }, size: ExportChecksView.size, out: out,
                   name: "calibration-checks-warnings.png", spin: spin)
        }
        if let refused = Calibration.rotaryRefusal(machine) { log("calibration rotary refused: \(refused.reason)") }
        for build in [{ try Calibration.timing(machine: machine, options: options) }, { try Calibration.rotary(machine: machine) },
                      { try Calibration.ladder(machine: machine, options: .init(tool: ladderTool, material: project.stock.material)) }] {
            guard let program = try? build() else { continue }
            log("calibration \(program.kind.rawValue): \(program.sections.count) sections, \(program.rungs.count) rungs, "
                + "moves \(Int(program.estimatedSeconds.rounded())) s, check \(program.passedChecks ? "PASS" : "FAIL")"
                + (program.issues.isEmpty ? "" : ": " + program.issues.map(\.text).joined(separator: "; ")))
        }
        render(CalibrationSheet(project: project, tools: tools, height: 1000) { _, _ in },
               size: NSSize(width: 640, height: 1000), out: out, name: "calibration-programs.png", spin: spin)

        var truth = machine
        truth.accelerationXY = machine.axisAcceleration.x * 0.6
        truth.accelerationZ = machine.axisAcceleration.z * 0.6
        truth.rapidRateZ = machine.axisRapid.z * 0.75
        truth.junctionDeviation = machine.cornerDeviation * 0.4
        if truth.rotary != nil { truth.rotary?.turnSpeed = 3600 }
        var entries: [String: String] = [:]
        var times: [Calibration.Times] = []
        for blank in Calibration.blankTimes(machine: machine, options: options) {
            var t = blank
            for s in Calibration.sections(blank, machine: truth) {
                let seconds = s.id == "rotary-g93" ? 6.1 : (s.estimate * 10).rounded() / 10
                t.measured[s.id] = seconds
                entries["\(blank.kind.rawValue):\(s.id)"] = Calibration.number(seconds)
            }
            times.append(t)
        }
        do {
            let fit = try Calibration.fit(times, machine: machine)
            for v in fit.values {
                log("calibration fit \(v.label): \(v.text(v.before, machine.outputUnits)) -> \(v.afterText(machine.outputUnits))")
            }
            if let v = fit.fChange { log("calibration F-change \(v.passed ? "PASS" : "FAIL"): \(v.text)") }
            if let v = fit.g93 { log("calibration G93 \(v.passed ? "PASS" : "FAIL"): \(v.text)") }
            render(CalibrationSheet(project: project, tools: tools, tab: .times, entries: entries, fit: fit, height: 2200) { _, _ in },
                   size: NSSize(width: 640, height: 2200), out: out, name: "calibration-fit.png", spin: spin)
        } catch {
            log("calibration fit refused: \(error.localizedDescription)")
        }
    }

    /// File ▸ Export Restart…'s sheet, preset three ways (see the type's notes).
    @MainActor
    private static func restart(_ project: Project, out: URL, log: (String) -> Void, spin: (Double) -> Void) {
        let job = CAMEngine.generate(project)
        let second = min(1, max(0, job.toolpaths.filter { !$0.isEmpty }.count - 1))
        var line = Restart.Request(start: .line(200), exact: true)
        line.airCut = nil
        let presets: [(String, Restart.Request)] = [
            ("restart-sheet.png", Restart.Request(toolpath: second, start: .pass(2))),
            ("restart-sheet-line.png", line),
            ("restart-sheet-refused.png", Restart.Request(toolpath: second, start: .pass(999))),
        ]
        for (name, request) in presets {
            switch ExportRestartSheet.make(project, job, request) {
            case let .ready(r):
                log("restart \(name): " + r.header.joined(separator: " | "))
                for issue in r.issues where issue.severity != .info { log("restart \(name) \(issue.severity.rawValue): \(issue.text)") }
            case let .refused(message):
                log("restart \(name) refused: \(message)")
            }
            render(ExportRestartSheet(project: project, job: job, preset: request) { _ in }, size: NSSize(width: 560, height: 640),
                   out: out, name: name, spin: spin)
        }
    }

    /// Add Toolpath ▸ Inlay… on every closed vector (see the type's notes), returning the project with the pair added.
    @MainActor
    private static func inlay(_ project: Project, out: URL, log: (String) -> Void, spin: (Double) -> Void) -> Project {
        let d = UserDefaults.standard
        let ids = project.inlayShapes(project.shapes.map(\.id)).map(\.id)
        let tools = ToolLibraryStore.shared.tools
        // Each side's quickest end mill, as the dialog works it out, timed once for each set of settings drawn.
        var timed: [InlayPairSettings: InlayClearanceTimes] = [:]
        func times(_ s: InlayPairSettings) -> InlayClearanceTimes? {
            if let t = timed[s.timingKey] { return t }
            let t = project.inlayClearanceTimes(s, shapes: ids, tools: tools)
            timed[s.timingKey] = t
            return t
        }
        func quickest(_ s: InlayPairSettings) -> InlayPairSettings { times(s).map(s.withQuickestClearance) ?? s }
        var settings = InlaySheet.defaults(tools: tools)
        settings.boundary = VCarveInlay.Boundary(rawValue: d.string(forKey: "NativeCAMSnapshotInlayBoundary") ?? "") ?? .margin
        if let t = times(settings) {
            for side in VCarveInlay.Role.allCases {
                let each = t.times(side).map { "T\($0.tool.number) \(Self.duration($0.seconds))" }.joined(separator: ", ")
                log("inlay clearance times, \(side.rawValue) (\(settings.boundary.rawValue) boundary): \(each); "
                    + "quickest T\(t.quickest(side)?.number ?? 0)")
            }
        }
        if d.bool(forKey: "NativeCAMSnapshotInlayRaster") {
            settings.pickClearance(nil, for: .pocket)
            settings.pickClearance(nil, for: .plug)
            settings.flatRaster = VCarveRaster()
        }
        settings = quickest(settings)
        log("menu Add Toolpath: Profile (cut out / inside) | Edge Profile | Pocket | Drill | V-carve | Inlay… | Chamfer | Fluting | Prism")
        // The dialog as it opens, and with each boundary (whole board both ways), the V-bit alone clearing in raster lines.
        var sheets: [(String, InlayPairSettings)] = [("inlay-sheet.png", quickest(InlaySheet.defaults(tools: tools)))]
        for boundary in VCarveInlay.Boundary.allCases {
            var s = settings
            s.boundary = boundary
            sheets.append(("inlay-sheet-\(boundary.rawValue).png", quickest(s)))
        }
        var custom = settings
        custom.boundary = .board
        custom.boardSize = Vec2(project.stock.width / 2, project.stock.height / 2)
        custom.pickClearance(nil, for: .pocket)
        custom.pickClearance(nil, for: .plug)
        custom.flatRaster = VCarveRaster(angle: 45)
        sheets.append(("inlay-sheet-board-size-raster.png", quickest(custom)))
        for (name, s) in sheets {
            render(InlaySheet(project: project, selection: ids, tools: tools, settings: s, times: times(s), height: 1000) { _ in },
                   size: NSSize(width: 520, height: 1000), out: out, name: name, spin: spin)
        }
        var result = project
        guard let pair = result.addInlay(settings, shapes: ids) else {
            log("inlay: no closed vectors to make one from")
            return project
        }
        let u = project.displayUnits
        for op in [pair.pocket, pair.plug] {
            guard case let .vcarve(p) = op.kind else { continue }
            log("inlay \(op.name): \(op.shapeIDs.count) vectors, T\(op.tool.number) \(op.tool.name), "
                + "P \(op.inlayPocketDepth.map { u.format($0) } ?? "-"), clearing \(p.clearanceTool.map { "T\($0.number)" } ?? "V-bit")"
                + (p.flatRaster.map { " raster \(u.format(p.vBitRasterStepover(op.tool), decimals: 4)) at \($0.angle)°" } ?? " rings")
                + (p.inlay.map { " \($0.role.rawValue) boundary \($0.boundary.rawValue)" } ?? "")
                + ", \(op.enabled ? "included" : "not included") in the output")
        }
        let job = CAMEngine.generate(result)
        for issue in job.issues { log("inlay check [\(issue.severity)] \(issue.operation ?? "job"): \(issue.message)") }
        log("inlay differences: \(pair.pocket.inlayDifferences(from: pair.plug).count)")
        // The plug's pocket depth changed: it offers to update the pocket.
        var plug = pair.plug
        if case var .vcarve(p) = plug.kind, var inlay = p.inlay {
            inlay.pocketDepth += 0.05.inch
            p.inlay = inlay
            plug.kind = .vcarve(p)
        }
        var mismatched = result
        if let i = mismatched.operations.firstIndex(where: { $0.id == plug.id }) { mismatched.operations[i] = plug }
        log("inlay differences after a new pocket depth on the plug: "
            + plug.inlayDifferences(from: pair.pocket).map { "\($0)" }.joined(separator: ", "))
        render(OperationInspector(op: .constant(plug), project: mismatched, workspace: Workspace()), size: NSSize(width: 440, height: 2000),
               out: out, name: "inspector-inlay-mismatch.png", spin: spin)
        return result
    }

    /// "3:23", or "1:02:05".
    static func duration(_ seconds: Double) -> String {
        let t = Int(seconds.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// Job Setup, each toolpath's inspector, the first shape's and the machine setup assistant's setup step, to inspector-*.png,
    /// and the tool editor for each bit the toolpaths use, to tool-T*.png.
    /// A two-sided job: each side's canvas from above, with the other side's ghost, the holes and the rulers
    /// (side-a-top.png, side-b-top.png), the holes and the files logged, and the setup sheet. Leaves `ws` on `side`.
    @MainActor
    private static func twoSides(_ project: Project, workspace ws: Workspace, side: FlipSide, out: URL, log: (String) -> Void) {
        guard let job = ws.job, let flip = project.flip else { return }
        let u = project.displayUnits
        let holes = ws.registrationHoles(project)
        log("two sides: turned over \(flip.axis.turn), \(holes.count) registration holes"
            + (flip.holes == nil ? " placed automatically" : " placed by hand") + ": "
            + holes.map { "(\(u.format($0.x)), \(u.format($0.y)))" }.joined(separator: ", "))
        for s in FlipSide.allCases {
            ws.show(side: s, project: project)
            ws.rebuildLines(project)
            let shown = ws.shown(project)
            let ghost = project.shapes.filter { $0.flipSide != s }.count
            log("two sides: \(ws.sideTitle(project) ?? "") shows \(shown.shapes.count) shapes, \(ws.shownJob?.toolpaths.count ?? 0) "
                + "toolpaths, and \(ghost) shapes of the other side as a ghost")
            if let img = ViewportRenderer.snapshot(scene: ws.viewportScene(project), width: 1600, height: 1000, preset: .top) {
                write(img, to: out.appendingPathComponent("side-\(s.rawValue)-top.png"))
            }
        }
        ws.show(side: side, project: project)
        ws.rebuildLines(project)
        if let files = JobExport.files(project, job: job)?.files {
            log("two sides: Export saves \(files.count) files: " + files.map { $0.suffix ?? "" }.joined(separator: ", ") + ", and a setup sheet")
        }
        for issue in job.issues where issue.severity != .info { log("two sides check (\(issue.severity.rawValue)): \(issue.message)") }
        try? Data(SetupSheet.html(project: project, job: job).utf8).write(to: out.appendingPathComponent("setup-sheet.html"))
    }

    @MainActor
    private static func renderInspectors(_ project: Project, workspace ws: Workspace, out: URL, spin: (Double) -> Void) {
        func render(_ view: some View, size: NSSize, name: String) {
            Self.render(view, size: size, out: out, name: name, spin: spin)
        }
        let tall = NSSize(width: 440, height: 2600)
        render(SetupInspector(project: .constant(project)), size: tall, name: "inspector-setup.png")
        for (i, op) in project.operations.enumerated() {
            render(OperationInspector(op: .constant(op), project: project, workspace: ws), size: tall, name: "inspector-op-\(i).png")
        }
        if let shape = project.shapes.first {
            render(ShapeInspector(shape: .constant(shape), units: project.displayUnits, stock: project.stock, layers: project.layerNames,
                                  setLayer: { _ in }), size: NSSize(width: 440, height: 900), name: "inspector-shape-0.png")
        }
        render(MachineSetupView(offerUseHere: false, start: ("generic", .setup), height: 1100) { _, _, _ in },
               size: NSSize(width: 640, height: 1100), name: "inspector-machine-setup.png")
        // The Tool Library's editor for each bit the toolpaths use, with its live drawing (tool-T<number>.png).
        var seen = Set<UUID>()
        for op in project.operations where seen.insert(op.tool.id).inserted {
            render(ToolEditor(tool: .constant(op.tool), units: project.displayUnits), size: NSSize(width: 720, height: 1100),
                   name: "tool-T\(op.tool.number).png")
        }
    }

    /// Logs what the Tool Library's Reset to Starter Library… dialog and Add Missing Starter Tools report say, for a
    /// library saved before the 1/2" end mill joined the starter library, with an edited starter bit and a T10 of its
    /// own (the dialogs themselves can't be drawn offscreen). Changes no library.
    @MainActor
    private static func starterLibraryCheck(log: (String) -> Void) {
        var library = ToolLibrary(tools: ToolLibrary.starter.tools.filter { $0.number != 10 })
        library.tools[0].cutting.feedRate = 150.inch
        var own = ToolLibrary.starter.tools[6]
        own.id = UUID()
        own.number = 10
        own.diameter = 0.375.inch
        own.name = "3/8\" Ball Nose"
        library.tools.append(own)
        let reset = library.starterReset
        log("tool library reset dialog: \(StarterLibraryText.resetTitle(reset)) | \(StarterLibraryText.resetMessage(reset))")
        let report = StarterLibraryText.report(library.missingStarterTools())
        log("tool library add missing: \(report.title) | \(report.message.replacingOccurrences(of: "\n", with: " / "))")
        let none = StarterLibraryText.report(ToolLibrary.starter.missingStarterTools())
        log("tool library add missing (up to date): \(none.title) | \(none.message)")
    }

    /// The sidebar with each toolpath's checks under it, as they open by themselves (sidebar.png), and with every row's
    /// checks closed by hand (sidebar-checks-closed.png); logs where each check went and which rows open (#220).
    @MainActor
    private static func sidebarChecks(_ project: Project, workspace ws: Workspace, out: URL, log: (String) -> Void,
                                      spin: (Double) -> Void) {
        let checks = ws.checks(project)
        for op in project.operations {
            let issues = checks.issues(for: op.id)
            guard let badge = CheckBadge(issues) else { continue }
            log("checks \(op.name): \(badge.severity.rawValue), \(badge.spoken), "
                + (ws.isExpanded(.operation(op.id), issues) ? "open" : "closed"))
        }
        if let badge = checks.jobBadge {
            log("checks job: \(badge.severity.rawValue), \(badge.spoken), " + (ws.isExpanded(.job, checks.jobWide) ? "open" : "closed"))
        }
        let size = NSSize(width: 340, height: 1400)
        var document = project
        let sidebar = { SidebarView(project: Binding(get: { document }, set: { document = $0 }), workspace: ws)
            .environment(ToolLibraryStore.shared) }
        render(sidebar(), size: size, out: out, name: "sidebar.png", spin: spin)
        let saved = ws.checkDisclosure
        for op in project.operations where !checks.issues(for: op.id).isEmpty {
            ws.checkDisclosure.setExpanded(false, .operation(op.id), issues: checks.issues(for: op.id))
        }
        ws.checkDisclosure.setExpanded(false, .job, issues: checks.jobWide)
        render(sidebar(), size: size, out: out, name: "sidebar-checks-closed.png", spin: spin)
        ws.checkDisclosure = saved
    }

    /// Logs the job's issues and the export checks of every file the post writes, and what Export's review decides;
    /// draws the review sheet Export would show (export-checks.png) when there's anything to review, and the same
    /// job with an error added (export-checks-blocked.png), so the blocked sheet is drawn for every project.
    @MainActor
    private static func exportCheck(_ project: Project, job: JobResult?, out: URL, log: (String) -> Void, spin: (Double) -> Void) {
        guard let job, let output = JobExport.files(project, job: job) else { return log("export check: no job or no post") }
        for issue in job.issues { log("job \(issue.severity.rawValue): \(issue.operation.map { "\($0): " } ?? "")\(issue.message)") }
        var fileErrors = 0
        var fileIssues: [(file: String?, issue: GCodeCheck.Issue)] = []
        for (n, file) in output.files.enumerated() {
            if output.files.count > 1 { log("file\(file.suffix ?? ""): \(file.toolpaths.count) toolpaths") }
            let checks = GCodeCheck.run(file.gcode, toolpaths: file.toolpaths, project: file.project, dialect: output.post.dialect)
            fileIssues += checks.map { (output.files.count > 1 ? (file.suffix ?? "File \(n + 1)") : nil, $0) }
            for issue in checks where issue.severity != .info {
                log("G-code\(file.suffix ?? "") \(issue.severity.rawValue): \(issue.text)")
                if issue.severity == .error { fileErrors += 1 }
            }
        }
        log("export check: \(job.issues.filter { $0.severity == .error }.count) job errors, \(fileErrors) G-code errors")
        let review = ExportReview(jobIssues: job.issues, fileIssues: fileIssues, operations: project.operations)
        let what = output.files.count > 1 ? "these \(output.files.count) files" : "this file"
        log("export review: \(review.decision), \(review.errorCount) errors, \(review.warningCount) warnings, \(review.noteCount) notes, "
            + "sections \(review.sections.map(\.title).joined(separator: ", "))")
        let ok = switch review.decision {
        case .clear: review.allowsExport(acknowledged: false)
        case .needsAcknowledgement: !review.allowsExport(acknowledged: false) && review.allowsExport(acknowledged: true)
        case .blocked: !review.allowsExport(acknowledged: false) && !review.allowsExport(acknowledged: true)
        }
        log("check \(ok ? "PASS" : "FAIL"): export review lets the file through only when acknowledged, and never with an error")
        if review.decision != .clear {
            render(ExportChecksView(review: review, what: what) { _ in }, size: ExportChecksView.size, out: out, name: "export-checks.png", spin: spin)
        }
        // The same job with an error under its last toolpath (or the job), to draw the sheet that blocks.
        let last = project.operations.last?.name
        let blocked = ExportReview(jobIssues: job.issues + [JobIssue(.error, "Snapshot: an error added to draw the blocked sheet.", operation: last)],
                                   fileIssues: fileIssues, operations: project.operations)
        log("check \(blocked.decision == .blocked && !blocked.allowsExport(acknowledged: true) ? "PASS" : "FAIL"): an error blocks export")
        render(ExportChecksView(review: blocked, what: what) { _ in }, size: ExportChecksView.size, out: out, name: "export-checks-blocked.png", spin: spin)
    }

    static func write(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    /// Drives CanvasController the way the Metal view does and reports what happened.
    @MainActor
    static func interactionSelfCheck(_ start: Project, log: (String) -> Void) {
        var doc = start
        let binding = Binding(get: { doc }, set: { doc = $0 })
        let ws = Workspace()
        let canvas = CanvasController(project: binding, workspace: ws)
        func check(_ name: String, _ ok: Bool) { log("check \(ok ? "PASS" : "FAIL"): \(name)") }
        guard let pocket = doc.shapes.first(where: { $0.name == "Plaque pocket" }) else { log("no pocket"); return }
        let tol = 0.05.inch
        // Click on the pocket outline (top edge) selects it.
        let edge = Vec2(pocket.position.x, pocket.position.y + 1.25.inch)
        let took = canvas.viewportMouseDown(at: edge, tolerance: tol, modifiers: [])
        check("click on outline selects shape", took && ws.selectedShapeIDs == [pocket.id])
        // Drag 1" right commits one move.
        canvas.viewportDragMoved(to: edge + Vec2(0.5.inch, 0))
        canvas.viewportDragEnded(at: edge + Vec2(1.inch, 0), moved: true, clickCount: 1, modifiers: [])
        let moved = doc.shape(id: pocket.id)!.position
        check("drag moves shape by 1in", abs(moved.x - (pocket.position.x + 1.inch)) < 1e-6 && abs(moved.y - pocket.position.y) < 1e-6)
        // Clicking inside a big outline (away from its lines) does not grab it: it's empty canvas and deselects.
        let inside = Vec2(6.inch, 8.inch)
        let insideHit = canvas.viewportMouseDown(at: inside, tolerance: tol, modifiers: [])
        if !insideHit { canvas.viewportClickedEmpty(modifiers: []) }
        check("click inside sign outline is empty canvas", !insideHit && ws.selection.isEmpty)
        // Clicking inside a letter selects the text.
        if let title = doc.shapes.first(where: { $0.name == "Title" }) {
            let letters = ws.outlines(title)
            let inLetter = letters.compactMap { $0.interiorPoint() }.first { p in letters.filter { $0.contains(p) }.count == 1 }
            if let pt = inLetter {
                _ = canvas.viewportMouseDown(at: pt, tolerance: tol, modifiers: [])
                canvas.viewportDragEnded(at: pt, moved: false, clickCount: 1, modifiers: [])
                check("click inside a letter selects text", ws.selectedShapeIDs == [title.id])
            }
        }
        // Marquee around the two left mounting holes.
        canvas.viewportMarquee([Vec2(1.inch, 1.inch), Vec2(4.inch, 1.inch), Vec2(4.inch, 17.inch), Vec2(1.inch, 17.inch)], modifiers: [])
        let holes = Set(doc.shapes.filter { $0.name.hasPrefix("Mounting hole") && $0.position.x < 5.inch }.map(\.id))
        check("marquee selects enclosed shapes", Set(ws.selectedShapeIDs) == holes && holes.count == 2)
        // Shift-click adds the pocket.
        let pocketEdge = Vec2(moved.x, moved.y + 1.25.inch)
        _ = canvas.viewportMouseDown(at: pocketEdge, tolerance: tol, modifiers: .shift)
        canvas.viewportDragEnded(at: pocketEdge, moved: false, clickCount: 1, modifiers: .shift)
        check("shift-click extends selection", ws.selectedShapeIDs.count == 3)
        // Arrow nudge (right, 1/16").
        let arrow = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        let before = doc.shape(id: pocket.id)!.position.x
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                    characters: arrow, charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 124) {
            _ = canvas.viewportKeyDown(e)
        }
        check("right arrow nudges 1/16in", abs(doc.shape(id: pocket.id)!.position.x - before - 0.0625.inch) < 1e-6)
        // Copy + paste adds three offset copies; delete removes them again.
        let count = doc.shapes.count
        canvas.viewportPerform(.copy)
        canvas.viewportPerform(.paste)
        check("paste adds copies and selects them", doc.shapes.count == count + 3 && ws.selectedShapeIDs.count == 3)
        canvas.viewportPerform(.delete)
        check("delete removes selection", doc.shapes.count == count && ws.selection.isEmpty)
        canvas.viewportPerform(.selectAll)
        check("select all", ws.selectedShapeIDs.count == doc.shapes.count)
        canvas.viewportPerform(.duplicate)
        check("duplicate", doc.shapes.count == count * 2)
        // Deleting a shape also detaches it from operations.
        let opShape = doc.operations[0].shapeIDs[0]
        ws.selection = [.shape(opShape)]
        canvas.viewportPerform(.delete)
        check("delete detaches from toolpaths", !doc.operations.contains { $0.shapeIDs.contains(opShape) })
        check("context menu builds", canvas.viewportMenu(at: Vec2(12.inch, 5.inch), tolerance: tol)?.items.isEmpty == false)
    }
}
