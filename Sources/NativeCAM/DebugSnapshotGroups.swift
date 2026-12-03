import AppKit
import CAMCore
import SwiftUI

extension DebugSnapshot {
    /// Toolpath groups and hiding (#174), on a project that has them: logs the sidebar's run-order rows as drawn (each
    /// group's state and each toolpath's group, hidden and included), what Optimize Run Order finds across groups, and
    /// each group's export (Export Group…) with its header and checks, checking that it holds exactly the full job's
    /// toolpaths for the group and that hidden toolpaths are still in the full export. Draws each group's inspector
    /// (`inspector-group-<n>.png`).
    @MainActor
    static func groupsCheck(_ project: Project, workspace ws: Workspace, out: URL, log: (String) -> Void, spin: (Double) -> Void) {
        let hidden = project.operations.filter(\.isHidden)
        guard !project.toolpathGroups.isEmpty || !hidden.isEmpty else { return }
        func check(_ name: String, _ ok: Bool) { log("check \(ok ? "PASS" : "FAIL"): \(name)") }
        for row in project.runOrderRows() {
            switch row {
            case let .group(g):
                guard let group = project.toolpathGroup(id: g) else { continue }
                let members = project.members(ofGroup: g)
                log("groups row: group “\(group.name)” \(group.collapsed ? "folded" : "open"), \(members.count) toolpaths, "
                    + "include \(project.inclusion(ofGroup: g)), \(members.filter(\.isHidden).count) hidden")
            case let .operation(id):
                guard let op = project.operations.first(where: { $0.id == id }) else { continue }
                let group = op.groupID.flatMap { project.toolpathGroup(id: $0)?.name }
                log("groups row: toolpath “\(op.name)”\(group.map { " in “\($0)”" } ?? ""), "
                    + "\(op.enabled ? "included" : "not included")\(op.isHidden ? ", hidden" : "")")
            }
        }
        let order = OperationScheduler.optimize(project)
        for late in order.crossGroup {
            let a = project.operations.first { $0.id == late.operation }?.name ?? "?"
            let b = project.operations.first { $0.id == late.mustPrecede }?.name ?? "?"
            log("groups optimize: “\(a)” has to run before “\(b)”, in a group that runs earlier")
        }
        let kept = project.toolpathGroups.allSatisfy { g in
            let at = order.order.enumerated().filter { i in project.operations.first { $0.id == i.element }?.groupID == g.id }.map(\.offset)
            return at.isEmpty || at.last! - at.first! == at.count - 1
        }
        check("Optimize Run Order keeps every group in one piece", kept)
        guard let job = ws.job else { return log("groups: no job") }
        if !hidden.isEmpty, let full = JobExport.files(project, job: job) {
            let exported = Set(full.files.flatMap(\.toolpaths).map(\.sourceOperationID))
            check("hidden toolpaths are still exported", hidden.filter(\.enabled).allSatisfy { exported.contains($0.id) })
        }
        for (i, group) in project.toolpathGroups.enumerated() {
            guard let request = JobSubset.Request.group(group.id, in: project) else { continue }
            do {
                let subset = try JobSubset.make(project, job: job, request: request)
                log("groups export “\(group.name)”: " + subset.header.joined(separator: " | "))
                for issue in subset.issues where issue.severity != .info { log("groups export “\(group.name)” \(issue.severity.rawValue): \(issue.text)") }
                let ids = Set(subset.included.map(\.id))
                let expected = job.toolpaths.filter { ids.contains($0.sourceOperationID) && !$0.isEmpty }.map(\.motions)
                // Only the group's own toolpaths: a group that starts a two-sided job's export brings the registration holes too.
                let exported = subset.job.toolpaths.filter { ids.contains($0.sourceOperationID) && !$0.isEmpty }.map(\.motions)
                check("export of “\(group.name)” cuts the full job's toolpaths for it", exported == expected)
            } catch {
                log("groups export “\(group.name)” refused: \(error.localizedDescription)")
            }
            render(GroupInspector(project: .constant(project), workspace: ws, group: group.id), size: NSSize(width: 440, height: 900),
                   out: out, name: "inspector-group-\(i).png", spin: spin)
        }
    }
}

extension DebugSnapshot {
    /// Toolpaths ▸ 2.5D from 3D Model… (#180), with `-NativeCAMSnapshotFromModel YES`, on the job's first flat 3D model:
    /// draws the sheet as it opens (`from-model-sheet.png`), makes what it makes as Create does (the toolpaths in one
    /// group), logs each shape, toolpath, warning and note and the job's checks, checks that no toolpath cuts into the
    /// model, and draws a derived shape's inspector (`inspector-derived.png`) and the model's (`inspector-model.png`).
    @MainActor
    static func fromModel(_ project: Project, out: URL, log: (String) -> Void, spin: (Double) -> Void) -> Project {
        func check(_ name: String, _ ok: Bool) { log("check \(ok ? "PASS" : "FAIL"): \(name)") }
        guard let model = project.shapes.first(where: { $0.modelSpec.map { $0.rotary == nil } ?? false }) else {
            log("from-model: the job has no flat 3D model")
            return project
        }
        let tools = ToolLibraryStore.shared.tools
        let request = FromModelSheet.defaults(tools: tools)
        // The preview worked out first, as the sheet does in the background, so the drawing shows it.
        render(FromModelSheet(project: project, model: model.id, tools: tools, request: request,
                              preview: FromModelSheet.preview(of: project, model: model.id, request: request), height: 1100,
                              onCreate: { _ in }),
               size: NSSize(width: 560, height: 1100), out: out, name: "from-model-sheet.png", spin: spin)
        followUps(project, model: model.id, request: request, tools: tools, out: out, log: log, spin: spin)
        var p = project
        let r = p.deriveFromModelGrouped(model.id, request)
        for id in r.added { if let s = p.shape(id: id) { log("from-model shape: \(s.name), layer “\(s.layer)”") } }
        for id in r.operations {
            if let op = p.operations.first(where: { $0.id == id }) { log("from-model toolpath: \(op.name), T\(op.tool.number)\(op.followsModel ? ", depth follows the model" : "")") }
        }
        for w in r.warnings { log("from-model warning: \(w)") }
        for n in r.notes { log("from-model note: \(n)") }
        let job = CAMEngine.generate(p)
        for issue in job.issues where issue.severity != .info { log("from-model check [\(issue.severity)] \(issue.operation ?? "job"): \(issue.message)") }
        check("2.5D from 3D Model made toolpaths", !r.operations.isEmpty || !request.toolpaths)
        check("no toolpath made from the model cuts into it", !job.issues.contains { $0.message.contains("into the 3D model") && $0.severity == .error })
        if let derived = p.shapes.first(where: { $0.derived != nil }) {
            render(ShapeInspector(shape: .constant(derived), units: p.displayUnits, stock: p.stock, layers: p.layerNames,
                                  derivedSummary: p.derivedSummary(of: derived), selectModel: {}, fromModel: {}),
                   size: NSSize(width: 440, height: 700), out: out, name: "inspector-derived.png", spin: spin)
            log("from-model inspector: \(p.derivedSummary(of: derived) ?? "")")
        }
        render(ShapeInspector(shape: .constant(model), units: p.displayUnits, stock: p.stock, layers: p.layerNames, fromModel: {}),
               size: NSSize(width: 440, height: 1000), out: out, name: "inspector-model.png", spin: spin)
        return p
    }
}

extension DebugSnapshot {
    /// The dialog's and the document's follow-ups (#364), logged as checks:
    /// - Place at True Size (when the model isn't at it) is drawn staged (`from-model-sheet-true-size.png`) and leaves
    ///   the job as it was until Create;
    /// - Cancel applies nothing;
    /// - Create, a re-run, moving the model and turning a depth's following back on are each one undo step on a document
    ///   that refreshes in the same write (`RefreshingDerived`), as the app's does; Undo brings back the job before, which
    ///   needs no refresh, and Redo the job after;
    /// - a derived shape isn't moved by a drag or nudge, and a copy of one is plain vectors.
    @MainActor
    static func followUps(_ project: Project, model: UUID, request: DeriveRequest, tools: [Tool], out: URL, log: (String) -> Void,
                          spin: (Double) -> Void) {
        func check(_ name: String, _ ok: Bool) { log("check \(ok ? "PASS" : "FAIL"): \(name)") }
        var created = 0
        if let shape = project.shape(id: model),
           ModelFeatures.sizeNotes(shape, stock: project.stock, units: project.displayUnits)?.warnings.isEmpty == false {
            let staged = FromModelSheet.preview(of: project, model: model, request: request, trueSize: true)
            render(FromModelSheet(project: project, model: model, tools: tools, request: request, trueSize: true, preview: staged,
                                  height: 1100, onCreate: { _ in created += 1 }),
                   size: NSSize(width: 560, height: 1100), out: out, name: "from-model-sheet-true-size.png", spin: spin)
            check("Place at True Size is staged: the preview has the model at scale 1",
                  staged.project.shape(id: model)?.scale == 1)
        }
        // The sheet drawn and closed without Create: nothing was applied.
        render(FromModelSheet(project: project, model: model, tools: tools, request: request, height: 720, onCreate: { _ in created += 1 }),
               size: NSSize(width: 560, height: 720), out: out, name: "from-model-sheet-cancel.png", spin: spin)
        check("Cancel applies nothing", created == 0)

        // A document as the app's: each write refreshes in the same write, and registers one undo step.
        final class Doc {
            @RefreshingDerived var project: Project
            let undo = UndoManager()
            init(_ p: Project) { project = p; undo.groupsByEvent = false }
            func edit(_ change: (inout Project) -> Void) {
                let before = project
                var p = project
                change(&p)
                undo.beginUndoGrouping()
                undo.registerUndo(withTarget: self) { $0.restore(before) }
                project = p
                undo.endUndoGrouping()
            }
            private func restore(_ p: Project) {
                let now = project
                undo.registerUndo(withTarget: self) { $0.restore(now) }
                project = p
            }
        }
        let doc = Doc(project)
        let before = doc.project
        doc.edit { _ = $0.createFromModel(model, request) }
        let after = doc.project
        check("Create is one undo step", doc.undo.canUndo && { doc.undo.undo(); return !doc.undo.canUndo }())
        check("Undo after Create brings the job back as it was", doc.project == before && doc.project.refreshingDerived() == doc.project)
        doc.undo.redo()
        check("Redo brings back what Create made", doc.project == after)
        if let small = tools.filter({ $0.shape == .flatEndMill }).min(by: { $0.diameter < $1.diameter }), small.id != request.tool.id {
            var again = request
            again.outline = false
            again.floors = false
            again.tool = small
            doc.edit { _ = $0.createFromModel(model, again) }
            doc.undo.undo()
            check("a re-run is one undo step, and Undo brings back the job before it", doc.project == after)
        }
        doc.edit { p in
            if let i = p.shapes.firstIndex(where: { $0.id == model }) { p.shapes[i].position += Vec2(10, 0) }
        }
        let moved = doc.project
        check("moving the model moves its shapes in the same step", moved.refreshingDerived() == moved)
        doc.undo.undo()
        check("Undo after moving the model brings it and its shapes back", doc.project == after)

        var dragged = after
        let derivedIDs = Set(after.shapes.filter { $0.derived != nil }.map(\.id))
        let held = dragged.translate(derivedIDs, by: Vec2(5, 5))
        check("a derived shape isn't moved by a drag or nudge", dragged == after && held.count == derivedIDs.count)
        check("a refused drag says why: \(Project.heldMessage(held, moved: false) ?? "nothing")",
              Project.heldMessage(held, moved: false)?.hasSuffix("move the model instead.") == true)
        if let d = after.shapes.first(where: { $0.derived != nil }) {
            check("a copy of a derived shape is plain vectors", d.asCopy.derived == nil && d.asCopy.polylines() == d.polylines())
        }
    }
}
