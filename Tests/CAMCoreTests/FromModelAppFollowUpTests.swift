import Foundation
import Testing
@testable import CAMCore

/// 2.5D from a 3D model in the app, the follow-ups (#364): the menu's reason, Create and Cancel, one undo step per edit
/// (the document refreshes derived shapes in the same write), the follow-depth switch, derived shapes held still, copies
/// as plain vectors, and saved files.
@MainActor @Suite struct FromModelAppFollowUpTests {
    typealias Live = FromModelLiveTests
    static let eighth = FromModelFloorsHolesTests.eighth

    /// A document as the app's (`NativeCAMDocument`): its project refreshes in the same write (`RefreshingDerived`), and
    /// each edit registers one undo step, as SwiftUI does for each write to a document.
    @MainActor final class Doc {
        @RefreshingDerived var project: Project
        let undo = UndoManager()
        private(set) var writes = 0

        init(_ p: Project) {
            project = p
            undo.groupsByEvent = false
        }

        func edit(_ change: (inout Project) -> Void) {
            let before = project
            var p = project
            change(&p)
            undo.beginUndoGrouping()
            undo.registerUndo(withTarget: self) { $0.restore(before) }
            project = p
            writes += 1
            undo.endUndoGrouping()
        }

        private func restore(_ p: Project) {
            let now = project
            undo.registerUndo(withTarget: self) { $0.restore(now) }
            project = p
            writes += 1
        }

        /// How many undo steps there are.
        func steps() -> Int {
            var n = 0
            while undo.canUndo { undo.undo(); n += 1 }
            for _ in 0..<n { undo.redo() }
            return n
        }
    }

    static func request(_ tool: Tool = Live.endMill) -> DeriveRequest {
        var r = DeriveRequest(outline: true, floors: true, holes: true, tool: tool)
        r.advice = .dialog
        return r
    }

    // MARK: The menu

    /// The menu item is on with one flat model, and says why it's off otherwise.
    @Test func theMenuSaysWhyItsOff() throws {
        #expect(Project().fromModelUnavailable(selected: [])?.contains("no 3D model") == true)
        let p = try Live.job("test-block.stl")
        #expect(p.fromModelUnavailable(selected: []) == nil)
        var two = p
        var other = try #require(p.shape(id: Live.id(2)))
        other.id = Live.id(3)
        two.shapes.append(other)
        #expect(two.fromModelUnavailable(selected: [])?.contains("2 flat 3D models: select") == true)
        #expect(two.fromModelUnavailable(selected: [Live.id(3)]) == nil)
        var onBlank = try CLIImportTests.project("rotary-finish-v7")
        _ = try onBlank.importFile(at: FromModelSectionsTests.url("test-block.stl"))
        #expect(onBlank.fromModelUnavailable(selected: [])?.contains("rotary blank") == true)
    }

    // MARK: Create, Cancel and undo

    /// Create is one undo step: Undo takes away the shapes, toolpaths and group; Redo brings them back. Cancel applies
    /// nothing, so there's no step at all.
    @Test func createIsOneUndoStep() throws {
        let start = try Live.job("test-block.stl")
        let doc = Doc(start)
        #expect(doc.steps() == 0) // Cancel: nothing applied
        doc.edit { $0.createFromModel(Live.id(2), Self.request()) }
        let made = doc.project
        #expect(made.toolpathGroups.count == 1 && made.shapes.count > start.shapes.count)
        #expect(doc.writes == 1)
        #expect(doc.steps() == 1)
        doc.undo.undo()
        #expect(doc.project == start.refreshingDerived())
        #expect(doc.project.toolpathGroups.isEmpty && doc.project.operations.isEmpty)
        doc.undo.redo()
        #expect(doc.project == made)
    }

    /// A re-run (holes with a smaller bit) is one more step: Undo brings back the job as Create left it.
    @Test func aRerunIsOneUndoStep() throws {
        let doc = Doc(try Live.job("cabinet-side.3mf", units: .inch))
        doc.edit { $0.createFromModel(Live.id(2), Self.request()) }
        let first = doc.project
        var again = Self.request(Self.eighth)
        again.outline = false
        again.floors = false
        doc.edit { $0.createFromModel(Live.id(2), again) }
        #expect(doc.project.operations.count > first.operations.count)
        #expect(doc.steps() == 2)
        doc.undo.undo()
        #expect(doc.project == first)
        doc.undo.redo()
        #expect(doc.project.operations.count > first.operations.count)
    }

    /// Place at True Size in the dialog is applied with Create, in the same step: the model goes to scale 1 and its own
    /// height, and the shapes are made from it there. Until Create, the job is as it was.
    @Test func trueSizeGoesWithCreate() throws {
        var p = try Live.job("test-block.stl")
        let i = try #require(p.shapes.firstIndex { $0.id == Live.id(2) })
        p.shapes[i].scale = 0.8
        let doc = Doc(p)
        doc.edit { $0.createFromModel(Live.id(2), Self.request(), placeAtTrueSize: true) }
        #expect(doc.project.shape(id: Live.id(2))?.scale == 1)
        var plain = p
        plain.placeAtTrueSize(Live.id(2))
        plain.deriveFromModelGrouped(Live.id(2), Self.request())
        #expect(doc.project.shapes.map(\.name) == plain.shapes.map(\.name))
        #expect(doc.steps() == 1)
        doc.undo.undo()
        #expect(doc.project.shape(id: Live.id(2))?.scale == 0.8 && doc.project.operations.isEmpty)
    }

    /// Moving the model is one step, its shapes following in the same write; Undo brings both back, and the job it
    /// brings back needs no refresh (which used to be a second write, so Undo was re-done at once).
    @Test func movingTheModelIsOneUndoStep() throws {
        let doc = Doc(try Live.job("test-block.stl"))
        doc.edit { $0.createFromModel(Live.id(2), Self.request()) }
        let made = doc.project
        let outline = try #require(Live.outline(made)).polylines().bounds
        doc.edit { p in
            if let i = p.shapes.firstIndex(where: { $0.id == Live.id(2) }) { p.shapes[i].position += Vec2(10, 0) }
        }
        let moved = try #require(Live.outline(doc.project)).polylines().bounds
        #expect(abs(moved.min.x - outline.min.x - 10) < 1e-6)
        #expect(doc.project.refreshingDerived() == doc.project)
        #expect(doc.steps() == 2)
        doc.undo.undo()
        #expect(doc.project == made && doc.project.refreshingDerived() == doc.project)
    }

    /// The follow-depth switch: off, a depth set by hand stays through a change of the model's depth; on again, the
    /// model's depth comes back in the same step. Each is one undo step.
    @Test func theFollowSwitchIsUndoable() throws {
        let doc = Doc(try Live.job("test-block.stl"))
        doc.edit { $0.createFromModel(Live.id(2), Self.request()) }
        let k = try #require(doc.project.operations.firstIndex { if case .pocket = $0.kind { true } else { false } })
        func depth(_ p: Project) -> Double {
            if case let .pocket(pp) = p.operations[k].kind { return pp.depth.cutDepth }
            return .nan
        }
        let modelDepth = depth(doc.project)
        // Off, with a depth of its own.
        doc.edit { p in
            guard case var .pocket(pp) = p.operations[k].kind else { return }
            pp.depth.followsModel = nil
            pp.depth.cutDepth = 14
            p.operations[k].kind = .pocket(pp)
        }
        #expect(depth(doc.project) == 14)
        // The model changes depth: the hand-set depth stays.
        doc.edit { p in
            if let i = p.shapes.firstIndex(where: { $0.id == Live.id(2) }), case var .model(spec) = p.shapes[i].kind {
                spec.depth -= 2
                p.shapes[i].kind = .model(spec)
            }
        }
        #expect(depth(doc.project) == 14)
        doc.undo.undo()
        // On again: the model's depth is back in the same write.
        doc.edit { p in
            guard case var .pocket(pp) = p.operations[k].kind else { return }
            pp.depth.followsModel = true
            p.operations[k].kind = .pocket(pp)
        }
        #expect(abs(depth(doc.project) - modelDepth) < 1e-9)
        #expect(doc.project.refreshingDerived() == doc.project)
        doc.undo.undo()
        #expect(depth(doc.project) == 14)
        doc.undo.redo()
        #expect(abs(depth(doc.project) - modelDepth) < 1e-9)
    }

    /// The refresh is idempotent, and the document's wrapper stores it once: setting the refreshed value again changes
    /// nothing.
    @Test func theRefreshIsIdempotent() throws {
        var p = try Live.job("test-block.stl")
        p.createFromModel(Live.id(2), Self.request())
        if let i = p.shapes.firstIndex(where: { $0.id == Live.id(2) }) { p.shapes[i].position += Vec2(3, 4) }
        let once = p.refreshingDerived()
        #expect(once != p)
        #expect(once.refreshingDerived() == once)
        let doc = Doc(p)
        #expect(doc.project == once)
        doc.project = doc.project
        #expect(doc.project == once)
    }

    // MARK: Moving and copying derived shapes

    /// A drag or nudge doesn't move a derived shape (the rest of the selection still moves), and says which it held.
    @Test func derivedShapesStayPut() throws {
        var p = try Live.job("test-block.stl")
        p.createFromModel(Live.id(2), Self.request())
        p.shapes.append(DesignShape(name: "Plain", kind: .rectangle(width: 10, height: 10, cornerRadius: 0), position: .zero))
        let plain = try #require(p.shapes.last).id
        let derived = Set(p.shapes.filter { $0.derived != nil }.map(\.id))
        var q = p
        let held = q.translate(derived.union([plain]), by: Vec2(5, 0))
        #expect(Set(held.map(\.id)) == derived)
        #expect(q.shapes.filter { derived.contains($0.id) } == p.shapes.filter { derived.contains($0.id) })
        #expect(q.shape(id: plain)?.position == Vec2(5, 0))
        #expect(q.refreshingDerived() == q)
        // The canvas says why they stayed put, not just a beep.
        #expect(Project.heldMessage(held, moved: true)?.hasSuffix("stayed put: move the model instead.") == true)
        var r = p
        let alone = r.translate([derived.first!], by: Vec2(5, 0))
        #expect(Project.heldMessage(alone, moved: false) == "“\(alone[0].name)” is derived from the model: move the model instead.")
        #expect(Project.heldMessage([], moved: true) == nil)
    }

    /// A copy of a derived shape is plain vectors of its loops as they stand, with no link to the model: a later change
    /// to the model doesn't touch it.
    @Test func aCopyIsPlainVectors() throws {
        var p = try Live.job("test-block.stl")
        p.createFromModel(Live.id(2), Self.request())
        let outline = try #require(Live.outline(p))
        var copy = outline.asCopy
        copy.id = UUID()
        #expect(copy.derived == nil && copy.polylines() == outline.polylines())
        p.shapes.append(copy)
        if let i = p.shapes.firstIndex(where: { $0.id == Live.id(2) }) { p.shapes[i].position += Vec2(20, 0) }
        p.refreshDerived()
        #expect(p.shape(id: copy.id)?.polylines() == copy.polylines())
        #expect(p.sourceModel(of: p.shape(id: copy.id)!) == nil)
        let ordinary = DesignShape(name: "Plain", kind: .rectangle(width: 10, height: 10, cornerRadius: 0), position: .zero)
        #expect(ordinary.asCopy == ordinary)
    }

    // MARK: Saved files

    /// Saved projects with derived shapes load as before and refresh to the same thing: read, written and read again,
    /// nothing changes, and the file needs no newer format.
    @Test(arguments: ["t16-outline-v37", "t16-from-model-v38", "t16-mixed-cutout-v37", "rerun-before-cutout-345",
                      "from-model-drilled-holes-346", "from-model-rerun-364"])
    func savedProjectsRefreshTheSame(_ name: String) throws {
        let url = GoldenPostTests.projects.appendingPathComponent(name + ".nativecam")
        if name == "from-model-rerun-364" { _ = try GoldenPostTests.savedProject(name, make: { Self.rerun() }) }
        let data = try Data(contentsOf: url)
        let p = try Project.decode(data)
        #expect(p.shapes.contains { $0.derived != nil })
        #expect(p.refreshingDerived() == p)
        #expect(try Project.decode(p.encoded()) == p)
        #expect(p.formatVersion <= 38)
    }

    /// A file written headless holds its derived shapes and the depths that follow them as the model stands, even when
    /// the project in memory was edited without a refresh (the CLI's rebind, save and import all write this way).
    @Test func aWrittenFileIsRefreshed() throws {
        var p = try Live.job("test-block.stl")
        p.createFromModel(Live.id(2), Self.request())
        let i = try #require(p.shapes.firstIndex { $0.id == Live.id(2) })
        guard case var .model(spec) = p.shapes[i].kind else { return }
        spec.depth -= 2
        p.shapes[i].kind = .model(spec) // no refresh: the floors and the pocket's depth are stale
        #expect(p.refreshingDerived() != p)
        // The file as written, read without the refresh that reading a project does.
        struct Raw: Decodable {
            var shapes: [DesignShape]
            var operations: [CAMOperation]
        }
        let raw = try JSONDecoder().decode(Raw.self, from: try p.encoded())
        let fresh = p.refreshingDerived()
        #expect(raw.shapes == fresh.shapes)
        #expect(raw.operations == fresh.operations)
        #expect(raw.operations != p.operations, "the pocket's depth and name follow the floor's new depth")
    }

    /// The cabinet side made, then made again for its holes with the 1/8" bit, as the app does it: saved as a fixture.
    static func rerun() -> Project {
        var p = try! Live.job("cabinet-side.3mf", units: .inch)
        p.createFromModel(Live.id(2), request())
        var again = request(eighth)
        again.outline = false
        again.floors = false
        p.createFromModel(Live.id(2), again)
        var n = 40
        for old in p.shapes.map(\.id) + p.operations.map(\.id) + p.toolpathGroups.map(\.id) where old != Live.id(2) {
            let new = Live.id(n)
            n += 1
            for j in p.shapes.indices where p.shapes[j].id == old { p.shapes[j].id = new }
            for j in p.toolpathGroups.indices where p.toolpathGroups[j].id == old { p.toolpathGroups[j].id = new }
            for j in p.operations.indices {
                if p.operations[j].id == old { p.operations[j].id = new }
                if p.operations[j].groupID == old { p.operations[j].groupID = new }
                p.operations[j].shapeIDs = p.operations[j].shapeIDs.map { $0 == old ? new : $0 }
            }
        }
        p.name = "from-model made then re-run for its holes, grouped (#364)"
        return p
    }
}
