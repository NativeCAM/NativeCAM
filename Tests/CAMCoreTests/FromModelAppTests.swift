import Foundation
import Testing
@testable import CAMCore

/// 2.5D from a 3D model in the app (#180, PR 4): what the dialog and the inspector rest on.
@Suite struct FromModelAppTests {
    typealias Live = FromModelLiveTests

    /// Create puts the toolpaths in one group named for the model, in their run order (the cut-out last).
    @Test func createGroupsTheToolpaths() throws {
        var p = try Live.job("test-block.stl")
        let r = p.deriveFromModelGrouped(Live.id(2), DeriveRequest(outline: true, floors: true, holes: true, tool: Live.endMill))
        let group = try #require(p.toolpathGroups.first { $0.name == "From Block" })
        let members = p.members(ofGroup: group.id).map(\.id)
        #expect(Set(members) == Set(r.operations) && members.last.flatMap { id in p.operations.first { $0.id == id }?.name } == "Cut out Block")
        #expect(!CAMEngine.generate(p).hasErrors)
    }

    /// Place at True Size: a model File ▸ Import fitted to the material goes back to scale 1 and its own height, and its
    /// derived shapes follow.
    @Test func placeAtTrueSize() throws {
        var p = try Live.job("big-disc.stl")
        let i = try #require(p.shapes.firstIndex { $0.id == Live.id(2) })
        guard case var .model(spec) = p.shapes[i].kind else { return }
        spec.depth = 10
        spec.topOffset = 2
        p.shapes[i].kind = .model(spec)
        p.shapes[i].scale = 0.5
        p.deriveFromModel(Live.id(2), DeriveRequest(outline: true, toolpaths: false, tool: Live.endMill))
        let small = try #require(Live.outline(p)).polylines().bounds
        p.placeAtTrueSize(Live.id(2))
        let model = try #require(p.shape(id: Live.id(2)))
        #expect(model.scale == 1 && abs(model.modelSpec!.depth - model.modelSpec!.naturalSize.z) < 1e-9 && model.modelSpec!.topOffset == 0)
        let big = try #require(Live.outline(p)).polylines().bounds
        #expect(big.width > small.width * 1.9, "\(small.width) → \(big.width)")
    }

    /// The inspector's line for each kind of derived shape, and for one whose model is gone.
    @Test func theInspectorSaysWhatItFollows() throws {
        var p = try Live.job("faceted-holes.stl")
        p.deriveFromModel(Live.id(2), DeriveRequest(outline: true, sliceDepths: [5], sections: true, floors: true, holes: true,
                                                    toolpaths: false, tool: FromModelFloorsHolesTests.eighth))
        let lines = p.shapes.filter { $0.derived != nil }.compactMap { p.derivedSummary(of: $0) }
        for start in ["The outline of “Block”", "The slice 5.000 mm down", "The cross-section 5.000 mm down", "The floor ", "The inscribed-size holes Ø"] {
            #expect(lines.contains { $0.hasPrefix(start) }, "\(start): \(lines)")
        }
        #expect(lines.allSatisfy { $0.contains("follows it") })
        #expect(p.derivedSummary(of: p.shape(id: Live.id(2))!) == nil)
        p.shapes.removeAll { $0.id == Live.id(2) }
        p.refreshDerived()
        #expect(p.derivedSummary(of: p.shapes.first { $0.derived != nil }!)?.contains("no longer in the job") == true)
    }

    /// When the model changes depth, the depth that follows it changes with it, and the job says the model's floor moved,
    /// not that a depth was put back (the #322 re-check's nit).
    @Test func aMovedFloorIsSaidAsSuch() throws {
        var (p, _) = FromModelFloorsHolesTests.derived(try Live.job("test-block.stl"))
        let i = try #require(p.shapes.firstIndex { $0.id == Live.id(2) })
        guard case var .model(spec) = p.shapes[i].kind else { return }
        spec.depth -= 4
        p.shapes[i].kind = .model(spec)
        let issues = CAMEngine.generate(p).issues.filter { $0.severity == .info }.map(\.message)
        #expect(issues.contains { $0.hasPrefix("The 3D model's floor moved, so its depth follows it from") }, "\(issues)")
        #expect(!issues.contains { $0.contains("was put back from") }, "\(issues)")
        // A drill on the blind holes: it's the holes' bottom that moved, not a floor (#344 tryout).
        let holes = CAMEngine.generate(p).issues.filter { $0.severity == .info && $0.operation?.hasPrefix("Bore holes") == true }
            .map(\.message).filter { $0.contains("moved") }
        #expect(!holes.isEmpty && holes.allSatisfy { $0.hasPrefix("The bottom of the 3D model's holes moved, so its depth follows it from") },
                "\(holes)")
    }

    /// When the model changes depth and the depth had been set by hand, the job says the hand-set depth was replaced,
    /// rather than saying the model moved from it (#344 tryout).
    @Test func aHandSetDepthReplacedIsSaid() throws {
        var (p, _) = FromModelFloorsHolesTests.derived(try Live.job("test-block.stl"))
        let k = try #require(p.operations.firstIndex { if case .pocket = $0.kind { true } else { false } })
        guard case var .pocket(pp) = p.operations[k].kind else { return }
        pp.depth.cutDepth = 14
        p.operations[k].kind = .pocket(pp)
        let i = try #require(p.shapes.firstIndex { $0.id == Live.id(2) })
        guard case var .model(spec) = p.shapes[i].kind else { return }
        spec.depth -= 4
        p.shapes[i].kind = .model(spec)
        // The pocket is renamed for the floor's new depth, so it's found by kind.
        let said = CAMEngine.generate(p).issues.filter { $0.severity == .info && $0.operation?.hasPrefix("Pocket") == true }
            .map(\.message).filter { $0.contains("moved") }
        #expect(said.count == 1 && said[0].hasPrefix("The 3D model's floor moved to ") && said[0].contains("replacing the 14.000 mm set by hand"),
                "\(said)")
    }

    /// The dialog's advice names its own controls, the CLI's its flags (#344 tryout).
    @Test func theDialogsAdviceNamesItsControls() throws {
        var dialog = DeriveRequest(outline: true, floors: true, holes: true, tool: Live.endMill)
        dialog.advice = .dialog
        let cli = DeriveRequest(outline: true, floors: true, holes: true, tool: Live.endMill)
        var a = try Live.job("test-block.stl"), b = a
        let inDialog = a.deriveFromModel(Live.id(2), dialog).warnings, inCLI = b.deriveFromModel(Live.id(2), cli).warnings
        #expect(inDialog.contains { $0.contains("Choose a smaller Bit") } && !inDialog.contains { $0.contains("--") }, "\(inDialog)")
        #expect(inCLI.contains { $0.contains("(--bit)") }, "\(inCLI)")
        var c = try Live.job("cabinet-side.3mf", units: .inch), d = c
        let holesDialog = c.deriveFromModel(Live.id(2), dialog).warnings, holesCLI = d.deriveFromModel(Live.id(2), cli).warnings
        #expect(holesDialog.contains { $0.contains("Choose a smaller Drill") } && !holesDialog.contains { $0.contains("--") }, "\(holesDialog)")
        #expect(holesCLI.contains { $0.contains("(--drill-bit)") }, "\(holesCLI)")
        var shape = try #require(a.shape(id: Live.id(2)))
        shape.scale = 0.5
        let size = try #require(ModelFeatures.sizeNotes(shape, stock: a.stock, units: .mm, advice: .dialog)).warnings
        #expect(size.contains { $0.contains("Press Place at True Size") } && !size.contains { $0.contains("--") }, "\(size)")
        #expect(try #require(ModelFeatures.sizeNotes(shape, stock: a.stock, units: .mm)).warnings.contains { $0.contains("--true-size") })
    }

    /// Run again from the dialog (holes with a smaller bit), the new toolpaths join the model's "From <model>" group
    /// just before its cut-out, rather than making a second group or going after the cut-out (#345).
    @Test func aRerunJoinsTheGroupBeforeTheCutOut() throws {
        var p = try Live.job("cabinet-side.3mf", units: .inch)
        p.deriveFromModelGrouped(Live.id(2), DeriveRequest(outline: true, floors: true, holes: true, tool: Live.endMill))
        let r = p.deriveFromModelGrouped(Live.id(2), DeriveRequest(outline: false, holes: true, tool: FromModelFloorsHolesTests.eighth))
        #expect(!r.operations.isEmpty)
        #expect(p.toolpathGroups.count == 1, "\(p.toolpathGroups.map(\.name))")
        let group = try #require(p.toolpathGroups.first { $0.name.hasPrefix("From ") })
        let members = p.members(ofGroup: group.id).map(\.id)
        #expect(Set(r.operations).isSubset(of: Set(members)))
        let names = p.operations.map(\.name)
        let cut = try #require(names.firstIndex { $0.hasPrefix("Cut out") })
        #expect(cut == names.count - 1, "\(names)")
        #expect(r.operations.allSatisfy { id in (p.operations.firstIndex { $0.id == id } ?? .max) < cut })
        #expect(!CAMEngine.generate(p).issues.contains { $0.message.contains("has cut its part free") })
    }

    /// Which model 2.5D from 3D Model… works on: the selected flat model; the model a selected derived shape follows; the
    /// only flat model when nothing is selected; none with two and none selected; none for a model on a rotary blank. A
    /// two-sided job's model works as any other.
    @Test func theModelTheDialogWorksOn() throws {
        var p = try Live.job("test-block.stl")
        let model = Live.id(2)
        #expect(p.fromModelTarget(selected: []) == model)
        #expect(p.fromModelTarget(selected: [model]) == model)
        p.deriveFromModel(model, DeriveRequest(outline: true, toolpaths: false, tool: Live.endMill))
        let outline = try #require(Live.outline(p))
        #expect(p.fromModelTarget(selected: [outline.id]) == model)
        var two = p
        var other = p.shape(id: model)!
        other.id = Live.id(3)
        other.position.x += 1
        two.shapes.append(other)
        #expect(two.fromModelTarget(selected: []) == nil)
        #expect(two.fromModelTarget(selected: [Live.id(3)]) == Live.id(3))
        var flipped = p
        flipped.flip = FlipSetup()
        #expect(flipped.fromModelTarget(selected: []) == model)
        // On a rotary blank: the model is wrapped, so there's nothing to work on.
        let rotary = try CLIImportTests.project("rotary-finish-v7")
        var onBlank = rotary
        _ = try onBlank.importFile(at: FromModelSectionsTests.url("test-block.stl"))
        #expect(onBlank.fromModelTarget(selected: []) == nil)
        #expect(onBlank.fromModelTarget(selected: onBlank.shapes.map(\.id)) == nil)
    }
}
