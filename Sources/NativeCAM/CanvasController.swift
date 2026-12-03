import AppKit
import CAMCore
import SwiftUI
import UniformTypeIdentifiers

/// Standard editing commands the canvas forwards from the responder chain (Edit menu, keyboard).
enum CanvasCommand {
    case selectAll, delete, cut, copy, paste, duplicate, deselect
}

/// What the Metal canvas asks of the app. All points are design-space millimetres on the material top (z = 0).
@MainActor
protocol ViewportInteractionDelegate: AnyObject {
    /// Mouse went down on the canvas. Return true to take the drag (moving shapes); false lets the canvas
    /// orbit / marquee instead.
    func viewportMouseDown(at p: Vec2, tolerance: Double, modifiers: NSEvent.ModifierFlags) -> Bool
    func viewportDragMoved(to p: Vec2)
    func viewportDragEnded(at p: Vec2, moved: Bool, clickCount: Int, modifiers: NSEvent.ModifierFlags)
    /// A click on empty canvas (no drag).
    func viewportClickedEmpty(modifiers: NSEvent.ModifierFlags)
    /// Marquee finished; `quad` is the dragged rectangle's corners projected onto the material plane.
    func viewportMarquee(_ quad: [Vec2], modifiers: NSEvent.ModifierFlags)
    func viewportMenu(at p: Vec2, tolerance: Double) -> NSMenu?
    /// Arrow keys, Escape, Delete. Return true if handled.
    func viewportKeyDown(_ event: NSEvent) -> Bool
    func viewportPerform(_ command: CanvasCommand)
    func viewportCanPerform(_ command: CanvasCommand) -> Bool
    /// While Compare is on: the point on the carved stock under the pointer, nil when it's off the stock.
    func viewportHover(_ point: SIMD3<Float>?)
    /// While Compare is on: a click on the carved stock, without a drag.
    func viewportProbeClick(_ point: SIMD3<Float>)
}

/// Mac-style direct manipulation of design shapes: click/shift-click selection, marquee, drag to move,
/// arrow-key nudging, cut/copy/paste/duplicate/delete, and a context menu.
@MainActor
final class CanvasController: ViewportInteractionDelegate {
    var project: Binding<Project>
    let workspace: Workspace
    /// Called to change the camera from the context menu.
    var setView: (ViewPreset) -> Void = { _ in }
    var fit: () -> Void = {}

    private var dragStart: Vec2?
    private var dragIDs: Set<UUID> = []
    private var downHit: UUID?
    /// A tab or chosen start of the selected profile being dragged along its loop.
    private var tabDrag: (operation: UUID, tab: TabMark)?
    private var startDrag: (operation: UUID, start: StartMark)?
    /// A registration hole of a two-sided job being dragged (its index in `Workspace.registrationHoles`), and the four
    /// holes as they were when it started.
    private var holeDrag: (index: Int, holes: [Vec2], start: Vec2)?
    /// The click tolerance of the last mouse down (a dragged start snaps to vertices within it).
    private var downTolerance = 0.0

    static let pasteboardType = NSPasteboard.PasteboardType("com.nativecam.shapes")

    init(project: Binding<Project>, workspace: Workspace) {
        self.project = project
        self.workspace = workspace
    }

    private var p: Project { project.wrappedValue }
    private var selected: Set<UUID> { Set(workspace.selectedShapeIDs) }

    private func select(_ ids: Set<UUID>) {
        workspace.selection = Set(ids.map { SidebarItem.shape($0) })
    }

    // MARK: Mouse

    func viewportMouseDown(at point: Vec2, tolerance: Double, modifiers: NSEvent.ModifierFlags) -> Bool {
        // A corner mark of the selected toolpath: step that corner to its next relief (and take the click, so
        // nothing starts moving).
        if let mark = workspace.cornerHit(point, tolerance: tolerance, project: p) {
            setCorner(mark.corner, to: mark.corner.nextRelief, in: mark.operation)
            return true
        }
        // The selected profile's start and tabs: drag the start square or a tab along its loop, click a tab to remove it
        // (on mouse up, so a drag doesn't), click the cut to add one.
        downTolerance = tolerance
        // A registration hole of a two-sided job: drag it (its pair follows, mirrored across the turn line).
        if let i = workspace.holeHit(point, tolerance: tolerance, project: p) {
            holeDrag = (i, workspace.registrationHoles(p), point)
            return true
        }
        if let hit = workspace.startHit(point, tolerance: tolerance, project: p) {
            startDrag = (hit.marks.operation, hit.start)
            return true
        }
        if let hit = workspace.tabHit(point, tolerance: tolerance, project: p) {
            tabDrag = (hit.marks.operation, hit.tab)
            return true
        }
        if let hit = workspace.cutHit(point, tolerance: tolerance, project: p), hit.marks.params.tabs.enabled {
            editProfile(hit.marks.operation) { $0.addingTab(hit.mark, shown: hit.marks.tabs) }
            return true
        }
        guard let hit = workspace.hitTest(point, tolerance: tolerance, project: p) else { return false }
        let extend = modifiers.contains(.shift) || modifiers.contains(.command)
        if extend {
            var s = selected
            if s.contains(hit) { s.remove(hit) } else { s.insert(hit) }
            select(s)
            // Shift-click toggles; it doesn't start a move of a just-deselected shape.
            guard selected.contains(hit) else { return true }
        } else if !selected.contains(hit) {
            select([hit])
        }
        dragStart = point
        dragIDs = selected
        downHit = hit
        return true
    }

    func viewportDragMoved(to point: Vec2) {
        if let drag = holeDrag {
            workspace.holeDragPreview = (drag.index, drag.holes[drag.index] + (point - drag.start))
            workspace.rebuildVectorLines(p)
            return
        }
        if tabDrag != nil || startDrag != nil {
            let mark = workspace.cutHit(point, tolerance: 1e6, project: p)?.mark
            if let mark, let shape = p.shape(id: mark.shapeID) {
                workspace.markDragPreview = shape.transform.apply(mark.point)
            } else {
                workspace.markDragPreview = nil
            }
            workspace.rebuildLines(p)
            return
        }
        guard let start = dragStart, !dragIDs.isEmpty else { return }
        workspace.setDragPreview(dragIDs, offset: point - start, project: p)
    }

    func viewportDragEnded(at point: Vec2, moved: Bool, clickCount: Int, modifiers: NSEvent.ModifierFlags) {
        if let drag = holeDrag {
            holeDrag = nil
            workspace.holeDragPreview = nil
            if moved {
                // One document change, so one Undo puts the holes back.
                project.wrappedValue.moveRegistrationHole(drag.index, to: drag.holes[drag.index] + (point - drag.start), holes: drag.holes)
            } else {
                workspace.rebuildVectorLines(p)
            }
            return
        }
        if let drag = tabDrag {
            tabDrag = nil
            workspace.markDragPreview = nil
            guard let marks = workspace.selectedProfileMarks(p) else { return }
            if moved {
                // Slid along the loop it's on: the nearest point of that shape's outline.
                if let mark = workspace.cutHit(point, tolerance: 1e6, project: p)?.mark, mark.shapeID == drag.tab.shapeID {
                    editProfile(drag.operation) { $0.movingTab(drag.tab, to: mark, shown: marks.tabs, tolerance: 1e-3) }
                } else {
                    workspace.rebuildLines(p)
                }
            } else {
                editProfile(drag.operation) { $0.removingTab(drag.tab, shown: marks.tabs, tolerance: 1e-3) }
            }
            return
        }
        if let drag = startDrag {
            startDrag = nil
            workspace.markDragPreview = nil
            guard moved, let marks = workspace.selectedProfileMarks(p) else { workspace.rebuildLines(p); return }
            // Within the click tolerance of a vertex it snaps there; otherwise mid-edge.
            let snap = downTolerance
            if let mark = workspace.cutHit(point, tolerance: 1e6, snap: snap, project: p)?.mark {
                editProfile(drag.operation) { q in
                    q.settingStart(drag.start.mark, clear: true, index: marks.index, tolerance: marks.tolerance)
                        .settingStart(mark, index: marks.index, tolerance: marks.tolerance)
                }
            }
            return
        }
        defer {
            dragStart = nil
            dragIDs = []
            downHit = nil
        }
        guard let start = dragStart else { return }
        if moved, !dragIDs.isEmpty {
            let delta = point - start
            workspace.setDragPreview([], offset: nil, project: p)
            translate(dragIDs, by: delta)
        } else {
            workspace.setDragPreview([], offset: nil, project: p)
            // Plain click on one of several selected shapes narrows the selection to it.
            let extend = modifiers.contains(.shift) || modifiers.contains(.command)
            if !extend, dragIDs.count > 1, let hit = downHit { select([hit]) }
        }
    }

    func viewportHover(_ point: SIMD3<Float>?) {
        workspace.hoverProbe(at: point.map { Vec2(Double($0.x), Double($0.y)) })
    }

    func viewportProbeClick(_ point: SIMD3<Float>) {
        workspace.pinProbe(at: Vec2(Double(point.x), Double(point.y)))
    }

    func viewportClickedEmpty(modifiers: NSEvent.ModifierFlags) {
        if !modifiers.contains(.shift) && !modifiers.contains(.command) { workspace.selection = [] }
    }

    func viewportMarquee(_ quad: [Vec2], modifiers: NSEvent.ModifierFlags) {
        guard quad.count == 4 else { return }
        let poly = Polyline(quad, closed: true)
        var ids = Set<UUID>()
        for shape in p.shapes where workspace.isShown(shape, in: p) {
            let b = workspace.outlines(shape).bounds
            guard !b.isEmpty else { continue }
            let corners = [b.min, Vec2(b.max.x, b.min.y), b.max, Vec2(b.min.x, b.max.y)]
            if corners.allSatisfy({ poly.contains($0) }) { ids.insert(shape.id) }
        }
        if modifiers.contains(.shift) || modifiers.contains(.command) { ids.formUnion(selected) }
        select(ids)
    }

    // MARK: Keyboard

    func viewportKeyDown(_ event: NSEvent) -> Bool {
        guard let key = event.specialKey else {
            if event.keyCode == 53 { // Escape
                workspace.selection = []
                return true
            }
            // 1 and 2 show side A and side B of a two-sided job.
            let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            if plain, p.isTwoSided, let c = event.charactersIgnoringModifiers, c == "1" || c == "2" {
                workspace.show(side: c == "1" ? .a : .b, project: p)
                return true
            }
            return false
        }
        let big = event.modifierFlags.contains(.shift)
        let step: Double = p.displayUnits == .inch ? (big ? 1.inch : 0.0625.inch) : (big ? 10 : 1)
        switch key {
        case .leftArrow: nudge(Vec2(-step, 0))
        case .rightArrow: nudge(Vec2(step, 0))
        case .upArrow: nudge(Vec2(0, step))
        case .downArrow: nudge(Vec2(0, -step))
        case .delete, .deleteForward, .backspace: viewportPerform(.delete)
        default: return false
        }
        return true
    }

    private func nudge(_ d: Vec2) {
        guard !selected.isEmpty else { NSSound.beep(); return }
        translate(selected, by: d)
    }

    private func translate(_ ids: Set<UUID>, by d: Vec2) {
        guard d.length > 1e-9 else { return }
        var proj = p
        // Shapes derived from a 3D model stay with it (#364): moving the model moves them.
        let held = proj.translate(ids, by: d)
        let moved = held.count < ids.count
        if let message = Project.heldMessage(held, moved: moved) { workspace.showCanvasNotice(message) }
        if !moved {
            NSSound.beep()
            workspace.rebuildVectorLines(p) // the drag preview goes back
            return
        }
        project.wrappedValue = proj // one document change = one undo step
    }

    // MARK: Edit commands

    func viewportCanPerform(_ command: CanvasCommand) -> Bool {
        switch command {
        case .selectAll: return p.shapes.contains { workspace.isShown($0, in: p) }
        case .paste: return NSPasteboard.general.data(forType: Self.pasteboardType) != nil
        case .deselect: return !workspace.selection.isEmpty
        case .delete, .cut, .copy, .duplicate: return !selected.isEmpty
        }
    }

    func viewportPerform(_ command: CanvasCommand) {
        switch command {
        case .selectAll:
            select(Set(p.shapes.filter { workspace.isShown($0, in: p) }.map(\.id)))
        case .deselect:
            workspace.selection = []
        case .delete:
            deleteSelected()
        case .copy:
            copySelected()
        case .cut:
            copySelected()
            deleteSelected()
        case .paste:
            paste()
        case .duplicate:
            insert(p.shapes.filter { selected.contains($0.id) }, offset: pasteOffset)
        }
    }

    private var pasteOffset: Vec2 { p.displayUnits == .inch ? Vec2(0.25.inch, -0.25.inch) : Vec2(5, -5) }

    private func deleteSelected() {
        let ids = selected
        guard !ids.isEmpty else { return }
        var proj = p
        proj.shapes.removeAll { ids.contains($0.id) }
        for i in proj.operations.indices { proj.operations[i].shapeIDs.removeAll { ids.contains($0) } }
        // A last sheet left with nothing on it goes too (in the same Undo step).
        proj.removeEmptySheets()
        project.wrappedValue = proj
        workspace.selection = []
    }

    private func copySelected() {
        let shapes = p.shapes.filter { selected.contains($0.id) }
        guard !shapes.isEmpty, let data = try? JSONEncoder().encode(shapes) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: Self.pasteboardType)
        pb.setString(shapes.map(\.name).joined(separator: "\n"), forType: .string)
    }

    private func paste() {
        guard let data = NSPasteboard.general.data(forType: Self.pasteboardType),
              let shapes = try? JSONDecoder().decode([DesignShape].self, from: data), !shapes.isEmpty else { NSSound.beep(); return }
        // Offset only if the originals are still here (pasting into another document keeps positions).
        let existing = Set(p.shapes.map(\.id))
        insert(shapes, offset: shapes.contains { existing.contains($0.id) } ? pasteOffset : .zero)
    }

    private func insert(_ shapes: [DesignShape], offset: Vec2) {
        guard !shapes.isEmpty else { return }
        var proj = p
        var newIDs = Set<UUID>()
        for var s in shapes {
            // A copy of a shape derived from a 3D model is plain vectors, with no link to the model (#364).
            s = s.asCopy
            s.id = UUID()
            s.position += offset
            // Pasted onto the sheet shown (a duplicate stays on its own sheet, which is the one shown).
            s = workspace.placedOnSheet(s, of: proj)
            proj.shapes.append(s)
            newIDs.insert(s.id)
        }
        project.wrappedValue = proj
        select(newIDs)
    }

    // MARK: Context menu

    // MARK: Corner reliefs

    /// Gives one corner of a profile or pocket its own relief (nil: back to the toolpath's setting). One undo step.
    private func setCorner(_ corner: ReliefCorner, to relief: ReliefCorner.Relief?, in operation: UUID) {
        var proj = p
        guard let i = proj.operations.firstIndex(where: { $0.id == operation }) else { return }
        switch proj.operations[i].kind {
        case var .profile(q):
            guard let s = q.cornerRelief else { return }
            q.cornerRelief = s.setting(relief, for: corner)
            proj.operations[i].kind = .profile(q)
        case var .pocket(q):
            guard let s = q.cornerRelief else { return }
            q.cornerRelief = s.setting(relief, for: corner)
            proj.operations[i].kind = .pocket(q)
        default:
            return
        }
        project.wrappedValue = proj
    }

    // MARK: Tabs and starts

    /// Changes the profile toolpath `operation`'s settings. One undo step.
    private func editProfile(_ operation: UUID, _ change: (ProfileParams) -> ProfileParams) {
        var proj = p
        guard let i = proj.operations.firstIndex(where: { $0.id == operation }), case let .profile(q) = proj.operations[i].kind else { return }
        let new = change(q)
        guard new != q else { return }
        proj.operations[i].kind = .profile(new)
        project.wrappedValue = proj
    }

    /// The right-click menu on the selected profile's tabs, start or cut, nil when the click isn't on one of them.
    private func profileMarksMenu(at point: Vec2, tolerance: Double) -> NSMenu? {
        let start = workspace.startHit(point, tolerance: tolerance, project: p)
        let tab = start == nil ? workspace.tabHit(point, tolerance: tolerance, project: p) : nil
        let cut = workspace.cutHit(point, tolerance: tolerance, snap: tolerance, project: p)
        guard let marks = start?.marks ?? tab?.marks ?? cut?.marks, start != nil || tab != nil || cut != nil else { return nil }
        let id = marks.operation
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let reason = tab?.tab.flag {
            let item = NSMenuItem(title: reason, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            menu.addItem(.separator())
        }
        if let tab = tab?.tab {
            menu.addItem(ClosureMenuItem("Remove Tab") { [weak self] in
                self?.editProfile(id) { $0.removingTab(tab, shown: marks.tabs, tolerance: 1e-3) }
            })
        } else if let mark = cut?.mark, start == nil {
            menu.addItem(ClosureMenuItem("Add Tab Here") { [weak self] in
                self?.editProfile(id) { $0.addingTab(mark, shown: marks.params.tabs.enabled ? marks.tabs : []) }
            })
        }
        if let mark = cut?.mark, start == nil {
            menu.addItem(ClosureMenuItem("Start Here") { [weak self] in
                self?.editProfile(id) { $0.settingStart(mark, index: marks.index, tolerance: marks.tolerance) }
            })
        }
        menu.addItem(.separator())
        let removeAll = ClosureMenuItem("Remove All Tabs") { [weak self] in
            self?.editProfile(id) { q in var q = q; q.tabs.placed = []; return q }
        }
        removeAll.isEnabled = marks.params.tabs.enabled && !(marks.params.tabs.placed?.isEmpty ?? false)
        menu.addItem(removeAll)
        let even = ClosureMenuItem("Use Evenly Spaced Tabs") { [weak self] in self?.editProfile(id) { $0.resettingTabs() } }
        even.isEnabled = marks.params.tabs.isPlaced
        menu.addItem(even)
        menu.addItem(.separator())
        if let start = start?.start {
            menu.addItem(ClosureMenuItem("Clear Start Point") { [weak self] in
                self?.editProfile(id) { $0.settingStart(start.mark, clear: true, index: marks.index, tolerance: marks.tolerance) }
            })
        }
        let clearAll = ClosureMenuItem("Clear All Start Points") { [weak self] in
            self?.editProfile(id) { q in var q = q; q.startPoints = nil; return q }
        }
        clearAll.isEnabled = marks.params.startPoints?.isEmpty == false
        menu.addItem(clearAll)
        return menu
    }

    /// A wall as it looks in the Top view.
    static func wallName(_ wall: ReliefCorner.Wall) -> String {
        var angle = atan2(wall.direction.y, wall.direction.x) * 180 / .pi
        angle = angle.truncatingRemainder(dividingBy: 180)
        if angle < 0 { angle += 180 }
        if angle < 1 || angle > 179 { return "horizontal side" }
        if abs(angle - 90) < 1 { return "vertical side" }
        return "side at \(Int(angle.rounded()))°"
    }

    /// Why a corner is drawn in orange, for the top of its menu.
    static func flagReason(_ corner: ReliefCorner) -> String? {
        switch (corner.blocked, corner.otherPart) {
        case let (true, other?): "Left off: it would cut into the part \u{201C}\(other)\u{201D} cuts"
        case (true, nil): "Left off: it would cut into nearby geometry"
        case let (false, other?): "Cuts into the part \u{201C}\(other)\u{201D} cuts"
        case (false, nil): nil
        }
    }

    private func cornerMenu(_ corner: ReliefCorner, operation: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let reason = Self.flagReason(corner) {
            let item = NSMenuItem(title: reason, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            menu.addItem(.separator())
        }
        var choices: [(String, ReliefCorner.Relief)] = [("Dogbone", .dogbone)]
        for (k, wall) in corner.walls.enumerated() { choices.append(("T-bone into the \(Self.wallName(wall))", .tBone(wall: k))) }
        choices.append(("No Relief", .asCut))
        for (title, relief) in choices {
            let item = ClosureMenuItem(title) { [weak self] in self?.setCorner(corner, to: relief, in: operation) }
            item.state = corner.relief == relief ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let reset = ClosureMenuItem("Use Toolpath Setting") { [weak self] in self?.setCorner(corner, to: nil, in: operation) }
        reset.isEnabled = corner.isChanged
        menu.addItem(reset)
        return menu
    }

    func viewportMenu(at point: Vec2, tolerance: Double) -> NSMenu? {
        if p.flip?.holes != nil, workspace.holeHit(point, tolerance: tolerance, project: p) != nil {
            let menu = NSMenu()
            menu.addItem(ClosureMenuItem("Place Registration Holes Automatically") { [weak self] in
                self?.project.wrappedValue.placeRegistrationHolesAutomatically()
            })
            return menu
        }
        if let mark = workspace.cornerHit(point, tolerance: tolerance, project: p) {
            return cornerMenu(mark.corner, operation: mark.operation)
        }
        if let menu = profileMarksMenu(at: point, tolerance: tolerance) { return menu }
        let menu = NSMenu()
        if let hit = workspace.hitTest(point, tolerance: tolerance, project: p) {
            // Mac convention: right-clicking an unselected item selects it first.
            if !selected.contains(hit) { select([hit]) }
            let toolpaths = NSMenuItem(title: "Add Toolpath", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let isModel = p.shape(id: hit)?.modelSpec != nil
            let kinds: [(String, AddOperationMenu.Kind)] = isModel
                ? [("3D Roughing", .rough3D), ("3D Finishing", .finish3D)]
                : [("Profile", .profile), ("Edge Profile", .edgeProfile), ("Pocket", .pocket), ("Drill", .drill), ("V-carve", .vcarve),
                   ("Chamfer", .chamfer), ("Fluting", .fluting), ("Prism", .prism)]
                    + (p.stock.rotary == nil ? [("Moulding", .moulding)] : [])
                    + (p.stock.rotary != nil && ShapeFactory.turningProfile(workspace.selectedShapeIDs, project: p) != nil
                       ? [("Turned Profile", .turning)] : [])
            for (title, kind) in kinds {
                sub.addItem(ClosureMenuItem(title) { [weak self] in self?.addOperation(kind) })
                if kind == .vcarve {
                    sub.addItem(ClosureMenuItem("Inlay…") { [weak self] in
                        guard let self else { return }
                        self.workspace.inlayRequest = InlayRequest(selection: self.workspace.selectedShapeIDs)
                    })
                }
            }
            toolpaths.submenu = sub
            menu.addItem(toolpaths)
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Cut") { [weak self] in self?.viewportPerform(.cut) })
            menu.addItem(ClosureMenuItem("Copy") { [weak self] in self?.viewportPerform(.copy) })
            menu.addItem(ClosureMenuItem("Duplicate") { [weak self] in self?.viewportPerform(.duplicate) })
            menu.addItem(ClosureMenuItem("Delete") { [weak self] in self?.viewportPerform(.delete) })
            if p.isTwoSided {
                menu.addItem(.separator())
                addCopyToOtherSide(to: menu)
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Center on Material") { [weak self] in self?.centerSelection() })
        } else {
            let paste = ClosureMenuItem("Paste") { [weak self] in self?.viewportPerform(.paste) }
            paste.isEnabled = viewportCanPerform(.paste)
            menu.autoenablesItems = false
            menu.addItem(paste)
            let all = ClosureMenuItem("Select All") { [weak self] in self?.viewportPerform(.selectAll) }
            all.isEnabled = viewportCanPerform(.selectAll)
            menu.addItem(all)
        }
        menu.addItem(.separator())
        for preset in ViewPreset.allCases {
            menu.addItem(ClosureMenuItem("\(preset.label) View") { [weak self] in self?.setView(preset) })
        }
        menu.addItem(ClosureMenuItem("Zoom to Fit") { [weak self] in self?.fit() })
        return menu
    }

    private func addOperation(_ kind: AddOperationMenu.Kind) {
        let ids = workspace.selectedShapeIDs
        guard !ids.isEmpty else { return }
        let op = ShapeFactory.operation(kind, shapes: ids, project: p, library: ToolLibraryStore.shared.tools)
        var proj = p
        proj.addOperation(op)
        proj.putOperations([op.id], on: workspace.side)
        project.wrappedValue = proj
        workspace.selection = [.operation(op.id)]
    }

    // MARK: Copy to Other Side (#175)

    /// Copy to Other Side's items: one for shapes, or, with text selected, the two ways text can read from the back.
    func addCopyToOtherSide(to menu: NSMenu) {
        let other = workspace.side.other
        let title = "Copy to Side \(other.label)"
        let hasText = p.shapes.contains { s in selected.contains(s.id) && { if case .text = s.kind { true } else { false } }() }
        if hasText {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.addItem(ClosureMenuItem("Text Reads Correctly (from Side \(other.label))") { [weak self] in self?.copyToOtherSide(text: .readable) })
            sub.addItem(ClosureMenuItem("Text Mirrored (as Seen Through the Board)") { [weak self] in self?.copyToOtherSide(text: .mirrorImage) })
            item.submenu = sub
            menu.addItem(item)
        } else {
            menu.addItem(ClosureMenuItem(title) { [weak self] in self?.copyToOtherSide(text: .readable) })
        }
    }

    /// Copies the selected shapes to the other side, each where it lines up through the board, then shows that side with
    /// the copies selected. One document change. 3D models and spirals can't be mirrored: it says so.
    func copyToOtherSide(text: DesignShape.MirroredText) {
        let ids = p.shapes.filter { selected.contains($0.id) }.map(\.id)
        guard p.isTwoSided, !ids.isEmpty else { NSSound.beep(); return }
        var proj = p
        let made = proj.copyToOtherSide(ids, text: text)
        let skipped = ids.count - made.count
        if !made.isEmpty {
            project.wrappedValue = proj
            workspace.show(side: workspace.side.other, project: proj)
            select(Set(made.map(\.to)))
        }
        if skipped > 0 {
            let alert = NSAlert()
            alert.messageText = made.isEmpty ? "Nothing was copied" : "Some shapes weren't copied"
            alert.informativeText = "\(skipped) of the shapes selected can't be mirrored to the other side: a 3D model's mirror image "
                + "is a model of the other hand, a spiral wraps round a rotary blank, and a shape made from a 3D model follows its model. "
                + "Place a 3D model on the other side directly, and make its 2.5D shapes there."
            alert.runModal()
        }
    }

    private func centerSelection() {
        let ids = selected
        let b = p.shapes.filter { ids.contains($0.id) }.map { workspace.outlines($0).bounds }.reduce(Rect2.empty) { $0.union($1) }
        guard !b.isEmpty else { return }
        translate(ids, by: Vec2(p.stock.width / 2, p.stock.height / 2) - b.center)
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}
