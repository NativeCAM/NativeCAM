import AppKit
import CAMCore
import SwiftUI

/// Snapshot hooks for tutorial screenshots (#363, #370, #384): the main window put in a state a person would click it into,
/// each drawn to its own PNG, so `window.png` and its check stay as they are.
///
/// - `-NativeCAMSnapshotSelect <n|name>`: the window with that toolpath selected, its row highlighted in the sidebar and
///   its inspector open (`window-selected.png`). The row is grey, as AppKit draws a selection in a window that isn't
///   the key one: making it key would bring the app in front of whatever the person at the Mac is doing. Toolpaths are named as `post --toolpaths` names them: by number in the
///   run order from 1, by id, or by a name only one toolpath has.
/// - `-NativeCAMSnapshotSimProgress <0.4|40%|move:N>`: the window with the simulation paused there (`window-sim.png`);
///   `run` also draws the viewport there (`sim-progress-iso.png`, `sim-progress-top.png`).
/// - `-NativeCAMSnapshotCanvasNotice YES`: the window with the note a refused drag of the first shape derived from a 3D
///   model shows over the canvas (`window-canvas-notice.png`).
/// - `-NativeCAMSnapshotFromModelMenu YES`: a drawing of Toolpaths ▸ 2.5D from 3D Model… greyed out, with its help, for
///   each reason it can be off (`from-model-menu-no-model.png`, `-rotary.png`, `-several.png`). It's a drawing of the
///   item, not a capture of the system menu: a real menu would wait for a person to close it.
extension DebugSnapshot {
    /// The window hooks asked for, each in a window of its own.
    @MainActor
    static func windowHooks(_ project: Project, side: FlipSide, out: URL, log: (String) -> Void, spin: (Double) -> Void) {
        func check(_ name: String, _ ok: Bool) { log("check \(ok ? "PASS" : "FAIL"): \(name)") }
        let d = UserDefaults.standard
        if let item = d.string(forKey: "NativeCAMSnapshotSelect") {
            do {
                let op = project.operations[try project.operationIndex(matching: item)]
                captureState(project, side: side, name: "window-selected.png", out: out, log: log, spin: spin) { ws in
                    ws.selection = [.operation(op.id)]
                    return { ws.selection == [.operation(op.id)] ? nil : "the selection changed to \(ws.selection)" }
                }
                log("selected toolpath: \(op.name)")
            } catch {
                check("-NativeCAMSnapshotSelect \(item): \(error.localizedDescription)", false)
            }
        }
        if let text = d.string(forKey: "NativeCAMSnapshotSimProgress") {
            if let point = SimulationTimeline.Point(text) {
                captureState(project, side: side, name: "window-sim.png", out: out, log: log, spin: spin) { ws in
                    ws.startSimulation(project)
                    ws.isPlaying = false
                    guard let timeline = ws.session?.timeline else { return { "the job has nothing to simulate" } }
                    do {
                        let t = try timeline.time(at: point)
                        ws.seek(to: t)
                        return { abs(ws.simTime - t) < 1e-6 && !ws.isPlaying ? nil : "the simulation moved on to \(ws.simTime) s" }
                    } catch {
                        return nil // a move the job hasn't got: `run` logs it, with the 3D view's pictures
                    }
                }
            } else {
                check("-NativeCAMSnapshotSimProgress \(text): give a fraction (0.4 or 40%) or a move (move:120)", false)
            }
        }
        if d.bool(forKey: "NativeCAMSnapshotCanvasNotice") {
            if let derived = project.shapes.first(where: { $0.derived != nil }) {
                captureState(project, side: side, name: "window-canvas-notice.png", out: out, log: log, spin: spin) { ws in
                    // The canvas's own drag (`CanvasController.translate`): the shape is held where it is, and says why.
                    ws.canvasNoticeSeconds = nil
                    ws.selection = [.shape(derived.id)]
                    var dragged = project
                    let held = dragged.translate([derived.id], by: Vec2(5, 5))
                    let message = Project.heldMessage(held, moved: false)
                    if let message { ws.showCanvasNotice(message) }
                    log("canvas notice: \(message ?? "none")")
                    return { ws.canvasNotice == nil ? "no notice showing" : dragged == project ? nil : "the derived shape moved" }
                }
            } else {
                check("-NativeCAMSnapshotCanvasNotice: the job has no shape derived from a 3D model to drag", false)
            }
        }
        if d.bool(forKey: "NativeCAMSnapshotFromModelMenu") {
            var reasons: [String] = []
            for (name, p) in project.fromModelUnavailableCases() {
                let reason = p.fromModelUnavailable(selected: [])
                log("from-model menu \(name): \(reason ?? "on")")
                check("2.5D from 3D Model… is off in the \(name) case, and says why", reason != nil)
                if let reason { reasons.append(reason) }
                render(FromModelMenuDrawing(reason: reason), size: FromModelMenuDrawing.size, out: out,
                       name: "from-model-menu-\(name).png", spin: spin)
            }
            check("each from-model menu reason is different", Set(reasons).count == reasons.count)
        }
    }

    /// The main window to `name`, put in a state by `prepare` once it has drawn the job (`window.png`'s check, #394), so
    /// the window's own first generation can't undo it. `prepare` returns a check, run when the picture is taken, that
    /// gives why the state isn't showing, or nil when it is. The picture is taken once the 3D view has finished a frame
    /// after the state was set, and logged as a check. A nil check from `prepare` draws nothing: the state was refused,
    /// and `prepare` or its caller says why.
    @MainActor
    static func captureState(_ project: Project, side: FlipSide, name: String, out: URL, log: (String) -> Void, spin: (Double) -> Void,
                             prepare: (Workspace) -> (() -> String?)?) {
        let ws = Workspace()
        let host = NSHostingView(rootView: ContentView(document: .constant(NativeCAMDocument(project: project)), side: side, workspace: ws)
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
        let started = Date()
        spin(1)
        // The job generated and drawn, as window.png waits for it.
        func drawnSince(_ t: Date) -> Bool { (ViewportDrawLog.shared.last?.at ?? .distantPast) > t }
        func ready() -> Bool {
            guard ws.job != nil, !ws.isGenerating, drawnSince(started), let image = DebugCapture.image(of: window) else { return false }
            return frameProblem(image) == nil
        }
        while !ready(), Date().timeIntervalSince(started) < 60 { spin(0.25) }
        guard let showing = prepare(ws) else {
            window.close()
            return
        }
        let prepared = Date()
        spin(0.5)
        var image = DebugCapture.image(of: window)
        var problem: String? = "not taken"
        while Date().timeIntervalSince(prepared) < 30 {
            image = DebugCapture.image(of: window)
            if let image {
                problem = frameProblem(image) ?? (drawnSince(prepared) ? nil : "the 3D view hadn't finished a frame since") ?? showing()
            } else {
                problem = "the window server gave no picture"
            }
            if problem == nil { break }
            spin(0.5)
        }
        if let image { write(image, to: out.appendingPathComponent(name)) }
        log("check \(problem == nil ? "PASS" : "FAIL"): \(name) is a real frame in its state\(problem.map { ": \($0)" } ?? "")")
        window.close()
    }
}

/// Toolpaths ▸ 2.5D from 3D Model… greyed out with its help showing beneath it, for snapshot mode (#370). The items
/// round it are the Toolpaths menu's (`NativeCAMCommands`); the help is the item's own (`Project.fromModelUnavailable`).
struct FromModelMenuDrawing: View {
    static let size = NSSize(width: 520, height: 230)
    /// Why the item is off; nil draws it on, with the help it has then.
    var reason: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Toolpaths")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            VStack(alignment: .leading, spacing: 0) {
                item("Optimize Run Order")
                item("Group Selected", shortcut: "⌥⌘G", enabled: false)
                item("Ungroup", shortcut: "⌥⇧⌘G", enabled: false)
                item("Nest Parts…")
                item("2.5D from 3D Model…", enabled: reason == nil)
            }
            .padding(5)
            .frame(width: 280, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            .shadow(radius: 6, y: 2)
            Text(reason ?? WorkspaceActions.fromModelHelp)
                .font(.system(size: 11))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.separator))
                .shadow(radius: 2, y: 1)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 150)
                .padding(.top, -6)
        }
        .padding(20)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func item(_ title: String, shortcut: String? = nil, enabled: Bool = true) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let shortcut { Text(shortcut) }
        }
        .font(.system(size: 13))
        .foregroundStyle(enabled ? .primary : .tertiary)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
    }
}
