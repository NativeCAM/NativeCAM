import AppKit
import CAMCore
import SwiftUI

/// Job Setup ▸ Two sides (#175): a job cut on both faces of the board, turned over onto dowels between the sides.
struct TwoSidesSection: View {
    @Binding var project: Project

    var units: LengthUnit { project.displayUnits }

    var body: some View {
        Section {
            if project.stock.rotary != nil {
                Text("Rotary jobs can't be cut on two sides: the blank turns on its own axis instead.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                // Tiling or several sheets can't be combined with two sides (#326): say so before it's turned on, not at export.
                let conflicts = project.twoSidesConflicts
                Toggle("Cut on two sides", isOn: Binding(get: { project.isTwoSided }, set: { $0 ? turnOn() : turnOff() }))
                    .help("Cut side A, turn the board over onto dowels in holes side A bores, then cut side B: two files and one setup sheet")
                    .disabled(!project.isTwoSided && !conflicts.isEmpty)
                if let why = conflicts.first { SectionNote(text: why, warning: project.isTwoSided) }
                if let flip = project.flip { settings(flip) }
            }
        } header: {
            Text("Two sides")
        } footer: {
            if project.stock.rotary == nil, let flip = project.flip {
                Text(summary(flip)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var flipBinding: Binding<FlipSetup> {
        Binding(get: { project.flip ?? FlipSetup() }, set: { project.flip = $0 })
    }

    @ViewBuilder
    private func settings(_ flip: FlipSetup) -> some View {
        Picker("Turn over", selection: flipBinding.axis) {
            Text("Top to bottom (about X)").tag(FlipSetup.Axis.aboutX)
            Text("Left to right (about Y)").tag(FlipSetup.Axis.aboutY)
        }
        .help("How the board turns over between the sides. It turns about the middle of the material, so it lands on its own footprint and X and Y zero don't change.")
        TurnOverDiagram(axis: flip.axis)
            .frame(height: 96)
            .accessibilityLabel("The board turns over \(flip.axis.turn)")
        let reg = flip.dowels
        let set: (RegistrationHoles) -> Void = { flipBinding.wrappedValue.dowels = $0 }
        LengthField(title: "Dowel diameter", mm: Binding(get: { reg.diameter }, set: { var r = reg; r.diameter = $0; set(r) }),
                    units: units, help: "The hole size: the dowel or pin the board goes onto for side B.", minimum: 1)
        let tools = jobTools.filter { RegistrationHoles.canDrill($0) }
        Picker("Bit", selection: Binding(get: { reg.tool?.id }, set: { id in
            var r = reg
            r.tool = id.flatMap { id in tools.first { $0.id == id } }
            set(r)
        })) {
            Text(reg.tool == nil ? "Automatic (\(reg.resolvedTool(in: project).map { "T\($0.number) \($0.name)" } ?? "none fits"))" : "Automatic")
                .tag(UUID?.none)
            ForEach(tools) { tool in Text("T\(tool.number) \(tool.name)").tag(UUID?.some(tool.id)) }
        }
        .help("The bit that bores the 4 holes, first of all on side A. Automatic picks the job's largest straight bit that fits the hole.")
        LengthField(title: "Into the spoilboard", mm: Binding(get: { reg.spoilboardDepth }, set: { var r = reg; r.spoilboardDepth = $0; set(r) }),
                    units: units, help: "How deep the holes go into the spoilboard below the board, so the dowels stand in it for side B.",
                    minimum: 1)
        LengthField(title: "In from the edges", mm: Binding(get: { reg.edgeOffset }, set: { var r = reg; r.edgeOffset = $0; set(r) }),
                    units: units, help: "How far the holes are in from the edges they go along. Keep them in the waste, clear of the parts and the clamps.",
                    minimum: 0)
        if flip.holes != nil {
            LabeledContent("Holes") {
                Button("Place Automatically") { project.placeRegistrationHolesAutomatically() }
                    .controlSize(.small)
            }
            .help("The holes were dragged on the canvas. This puts them back where NativeCAM places them.")
        }
        LabeledContent("Z zero", value: "\(project.stock.zZero.label) on each side")
            .help(project.stock.zZero == .materialTop
                  ? "Side B's stop says to re-zero Z on the new top: the face that was on the spoilboard."
                  : "Z zero stays on the spoilboard for both sides, so side B needs no re-zero.")
        ForEach(project.twoSidesRefusals, id: \.self) { SectionNote(text: $0, warning: true) }
    }

    private func turnOn() {
        // Side B gets a copy of each of side A's clamps and keep-outs, at the same place on the machine.
        project.enableTwoSides(axis: project.flip?.axis ?? .aboutX)
    }

    /// Turning off with something on side B asks what happens to it: moved to side A as it is, or deleted. Side B's
    /// copies of side A's clamps, still where they were copied, go without asking.
    private func turnOff() {
        var moved = project
        moved.disableTwoSides(.moveToSideA)
        var deleted = project
        deleted.disableTwoSides(.delete)
        guard moved != deleted else { project = moved; return }
        let shapes = project.shapes.filter { $0.side == .b }.count, toolpaths = project.operations.filter { $0.side == .b }.count
        let ask = NSAlert()
        ask.messageText = "Side B has shapes or toolpaths"
        ask.informativeText = "Side B has \(shapes) shape\(shapes == 1 ? "" : "s") and \(toolpaths) toolpath\(toolpaths == 1 ? "" : "s"). "
            + "Move them to side A as they are (not mirrored), or delete them?"
        ask.addButton(withTitle: "Move to Side A")
        ask.addButton(withTitle: "Delete Side B")
        ask.addButton(withTitle: "Cancel")
        switch ask.runModal() {
        case .alertFirstButtonReturn: project = moved
        case .alertSecondButtonReturn: project = deleted
        default: break
        }
    }

    /// The bits the job's enabled toolpaths use, once each, and the one chosen.
    private var jobTools: [Tool] {
        var out: [Tool] = []
        for op in project.operations where op.enabled {
            for t in op.toolsInCutOrder where !out.contains(where: { $0.isSameBit(as: t) && $0.number == t.number }) {
                out.append(t)
            }
        }
        if let chosen = project.flip?.dowels.tool, !out.contains(where: { $0.id == chosen.id }) { out.append(chosen) }
        return out
    }

    private func summary(_ flip: FlipSetup) -> String {
        "Side A is cut first and bores 4 dowel holes through the board into the spoilboard. Then the board is turned over "
            + "\(flip.axis.turn) onto dowels in the holes, and side B is cut. Show a side on the canvas with 1 and 2: the "
            + "other side's outlines show through. Export saves a file for each side and a setup sheet with the turn."
    }
}

/// The board and how it turns over: side A up on the left, an arrow over the turn line, side B up on the right.
struct TurnOverDiagram: View {
    let axis: FlipSetup.Axis

    var body: some View {
        Canvas { ctx, size in
            let w: CGFloat = 70, h: CGFloat = 46
            let gap = (size.width - 2 * w) / 3
            let a = CGRect(x: gap, y: 26, width: w, height: h)
            let b = a.offsetBy(dx: w + gap, dy: 0)
            let wood = Color(red: 0.85, green: 0.72, blue: 0.53), back = Color(red: 0.74, green: 0.6, blue: 0.42)
            ctx.fill(Path(roundedRect: a, cornerRadius: 3), with: .color(wood))
            ctx.fill(Path(roundedRect: b, cornerRadius: 3), with: .color(back))
            ctx.stroke(Path(roundedRect: a, cornerRadius: 3), with: .color(.secondary))
            ctx.stroke(Path(roundedRect: b, cornerRadius: 3), with: .color(.secondary))
            // The turn line through the middle of each board, dashed.
            for r in [a, b] {
                var line = Path()
                if axis == .aboutX {
                    line.move(to: CGPoint(x: r.minX - 4, y: r.midY)); line.addLine(to: CGPoint(x: r.maxX + 4, y: r.midY))
                } else {
                    line.move(to: CGPoint(x: r.midX, y: r.minY - 4)); line.addLine(to: CGPoint(x: r.midX, y: r.maxY + 4))
                }
                ctx.stroke(line, with: .color(.blue.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
            // The face up on each.
            ctx.draw(Text("A").font(.system(size: 18, weight: .bold)), at: CGPoint(x: a.midX, y: a.midY))
            ctx.draw(Text("B").font(.system(size: 18, weight: .bold)), at: CGPoint(x: b.midX, y: b.midY))
            ctx.draw(Text("side A up").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: a.midX, y: a.maxY + 9))
            ctx.draw(Text("turned over, side B up").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: b.midX, y: b.maxY + 9))
            // The arrow from A to B, curling over the turn.
            var arrow = Path()
            let start = CGPoint(x: a.maxX - 10, y: a.minY - 2), end = CGPoint(x: b.minX + 10, y: b.minY - 2)
            arrow.move(to: start)
            arrow.addQuadCurve(to: end, control: CGPoint(x: (start.x + end.x) / 2, y: a.minY - 22))
            ctx.stroke(arrow, with: .color(.accentColor), lineWidth: 2)
            var head = Path()
            head.move(to: end)
            head.addLine(to: CGPoint(x: end.x - 8, y: end.y - 6))
            head.move(to: end)
            head.addLine(to: CGPoint(x: end.x - 2, y: end.y - 10))
            ctx.stroke(head, with: .color(.accentColor), lineWidth: 2)
            ctx.draw(Text(axis == .aboutX ? "top to bottom" : "left to right").font(.caption2).foregroundStyle(.secondary),
                     at: CGPoint(x: size.width / 2, y: a.midY + 6))
        }
    }
}
