import SwiftUI
import CAMCore

/// Machine ▸ Spindle and holder (#169): the spindle assembly the collision checks drop beside the bit (a preset or the
/// user's measurements), the clearances they keep, and the heights that place the work under the gantry. Nothing here
/// changes G-code: it only decides what the checks call a collision.
struct SpindleHolderRows: View {
    @Binding var machine: MachineProfile
    let units: LengthUnit

    private var layout: Binding<MachineLayout> {
        Binding(get: { machine.layout ?? MachineLayout() }, set: { machine.layout = $0.isEmpty ? nil : $0 })
    }

    private var stack: Binding<HolderStack> {
        Binding(get: { machine.spindleStack }, set: { layout.wrappedValue.spindle = $0 })
    }

    var body: some View {
        Picker("Spindle and nut", selection: Binding(get: { presetIndex }, set: { i in
            if i < 0 { layout.wrappedValue.spindle = nil } else { layout.wrappedValue.spindle = HolderStack.presets[i] }
        })) {
            Text("Default (\(MachineLayout.defaultSpindle(for: machine.spindle).name))").tag(-1)
            ForEach(Array(HolderStack.presets.enumerated()), id: \.offset) { i, p in Text(p.name).tag(i) }
            if presetIndex == -2 { Text(machine.spindleStack.name).tag(-2) }
        }
        .help("The collet nut, the spindle's nose and its body, which the checks keep clear of the model, the material, clamps and the rotary. Presets are read off Avid's drawings and rounded up; measure yours.")
        HolderDrawing(stack: machine.spindleStack, units: units)
            .frame(height: 120)
        ForEach(Array(machine.spindleStack.parts.enumerated()), id: \.offset) { i, part in
            DisclosureGroup(part.kind.label) {
                LengthField(title: "Diameter", mm: Binding(get: { part.diameter }, set: { stack.wrappedValue.parts[i].diameter = max(0, $0) }),
                            units: units, help: part.box == nil ? nil : "A box is checked as the cylinder round it")
                LengthField(title: "Bottom above the nut's face", mm: Binding(get: { part.bottom }, set: { stack.wrappedValue.parts[i].bottom = $0 }),
                            units: units)
                OptionalLengthField(title: "Height", mm: Binding(get: { part.height }, set: { stack.wrappedValue.parts[i].height = $0 }),
                                    units: units, prompt: "Up out of reach")
                Button("Remove \(part.kind.label.lowercased())", role: .destructive) { stack.wrappedValue.parts.remove(at: i) }
            }
        }
        Menu("Add a part") {
            ForEach(SpindlePart.Kind.allCases) { kind in
                Button(kind.label) {
                    let top = machine.spindleStack.parts.map { $0.bottom + ($0.height ?? 0) }.max() ?? 0
                    stack.wrappedValue.parts.append(SpindlePart(kind: kind, diameter: kind == .dustBoot ? 100 : 80,
                                                                bottom: kind == .dustBoot ? -10 : top, height: kind == .dustBoot ? 40 : nil))
                }
            }
        }
        Toggle("Measured on my machine", isOn: Binding(get: { machine.spindleStack.isMeasured }, set: { stack.wrappedValue.measured = $0 ? true : nil }))
            .help("Until it is, every collision message and the setup sheet say the spindle is NativeCAM's default")
        LengthField(title: "Clearance", mm: Binding(get: { machine.collisionClearance }, set: { layout.wrappedValue.clearance = max(0, $0) }),
                    units: units, help: "How close the nut, the spindle and the rotary's parts may come to anything. Closer is a warning, touching an error.")
        LengthField(title: "Shank clearance", mm: Binding(get: { machine.shankClearance }, set: { layout.wrappedValue.shankClearance = max(0, $0) }),
                    units: units)
        OptionalLengthField(title: "Gantry underside", mm: layout.gantryClearance, units: units, prompt: "Not measured",
                            help: "Height of the gantry beam's underside above the spoilboard: the material, its clamps and the rotary have to pass under it")
        OptionalLengthField(title: "Nut height at Z top", mm: layout.nutHeightAtZTop, units: units, prompt: "Not measured",
                            help: "Height of the collet nut's face above the spoilboard with Z at the top of its travel: with a bit's stickout it says how high the tip can rise")
        Text(machine.spindleStack.isMeasured
             ? "Collision checks use these parts. They never change the G-code: a collision is an error to fix with a longer stickout, a slimmer nut or roughing first."
             : "Collision checks use NativeCAM's default for this spindle until you measure yours: the nut's diameter and height, its face to the spindle's nose, and the nose's diameter and length.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// The preset the stack is, -1 for the default, -2 for the user's own.
    private var presetIndex: Int {
        guard let s = machine.layout?.spindle else { return -1 }
        return HolderStack.presets.firstIndex(of: s) ?? -2
    }
}

/// The spindle assembly from the side, to scale: each part's outline above the nut's face.
struct HolderDrawing: View {
    let stack: HolderStack
    let units: LengthUnit

    var body: some View {
        Canvas { context, size in
            let parts = stack.parts
            let top = max(60, parts.map { $0.bottom + ($0.height ?? 30) }.max() ?? 60)
            let low = min(0, parts.map(\.bottom).min() ?? 0)
            let wide = max(40, parts.map(\.diameter).max() ?? 40)
            let scale = min(size.width / (wide + 10), size.height / (top - low + 10))
            let cx = size.width / 2
            func y(_ h: Double) -> Double { size.height - 4 - (h - low) * scale }
            for part in parts {
                let w = part.diameter * scale
                let rect = CGRect(x: cx - w / 2, y: y(part.bottom + (part.height ?? 30)), width: w, height: (part.height ?? 30) * scale)
                let path = Path(rect)
                context.fill(path, with: .color(part.flexible ? .orange.opacity(0.15) : .gray.opacity(0.25)))
                context.stroke(path, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: part.height == nil ? [4, 3] : []))
            }
            // The nut's face, where a bit's stickout is measured from.
            var face = Path()
            face.move(to: CGPoint(x: 0, y: y(0)))
            face.addLine(to: CGPoint(x: size.width, y: y(0)))
            context.stroke(face, with: .color(.accentColor.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        }
        .accessibilityLabel("Spindle assembly drawn to scale")
    }
}

/// The rotary's chuck, headstock and tailstock past the blank's ends (#169), for the collision checks. Each stays
/// "Not measured" until it's measured, and isn't checked until then.
struct RotaryFixtureRows: View {
    @Binding var machine: MachineProfile
    let units: LengthUnit

    private var fixtures: Binding<RotaryFixtures> {
        Binding(get: { machine.rotary?.fixtures ?? RotaryFixtures() }, set: { machine.rotary?.fixtures = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        DisclosureGroup("Chuck, headstock and tailstock") {
            OptionalLengthField(title: "Chuck diameter", mm: fixtures.chuckDiameter, units: units, prompt: "Not measured",
                                help: "Across the jaws at their widest")
            OptionalLengthField(title: "Chuck length", mm: fixtures.chuckLength, units: units, prompt: "Not measured",
                                help: "From the jaws' face to the headstock")
            OptionalLengthField(title: "Headstock top", mm: fixtures.headstockTop, units: units, prompt: "Not measured",
                                help: "Height of the headstock body's top above the rotation axis")
            OptionalLengthField(title: "Headstock length", mm: fixtures.headstockLength, units: units, prompt: "Not measured")
            Toggle("No tailstock", isOn: Binding(get: { fixtures.wrappedValue.noTailstock == true },
                                                 set: { fixtures.wrappedValue.noTailstock = $0 ? true : nil }))
            if fixtures.wrappedValue.noTailstock != true {
                OptionalLengthField(title: "Centre diameter", mm: fixtures.centreDiameter, units: units, prompt: "Not measured",
                                    help: "The live centre's or quill's diameter")
                OptionalLengthField(title: "Centre length", mm: fixtures.centreLength, units: units, prompt: "Not measured",
                                    help: "How far the centre reaches from the tailstock body to the blank")
                OptionalLengthField(title: "Tailstock top", mm: fixtures.tailstockTop, units: units, prompt: "Not measured",
                                    help: "Height of the tailstock body's top above the rotation axis")
                OptionalLengthField(title: "Tailstock length", mm: fixtures.tailstockLength, units: units, prompt: "Not measured")
            }
            Text("The collision checks keep the bit, the nut and the spindle clear of whichever of these are measured.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Tool Library ▸ a bit's holder and length (#169): its own spindle assembly when it isn't in the machine's, and its
/// length and grip, which cap the stickout a collision check may suggest.
struct ToolHolderRows: View {
    @Binding var tool: Tool
    let units: LengthUnit

    var body: some View {
        Picker("Holder", selection: Binding(get: { tool.holder.flatMap { HolderStack.presets.firstIndex(of: $0) } ?? (tool.holder == nil ? -1 : -2) },
                                            set: { i in tool.holder = i < 0 ? (i == -1 ? nil : tool.holder) : HolderStack.presets[i] })) {
            Text("The machine's").tag(-1)
            ForEach(Array(HolderStack.presets.enumerated()), id: \.offset) { i, p in Text(p.name).tag(i) }
            if let h = tool.holder, !HolderStack.presets.contains(h) { Text(h.name).tag(-2) }
        }
        .help("A bit in a different nut or holder (a mini nut, an extension) from the machine's spindle")
        OptionalLengthField(title: "Overall length", mm: $tool.overallLength, units: units, prompt: "Not set",
                            help: "Tip to the end of the shank")
        OptionalLengthField(title: "Least in the collet", mm: $tool.minimumGrip, units: units, prompt: "Not set",
                            help: "The shank this bit has to keep in the collet: with its length, the most it can stick out")
        if let most = tool.longestStickout {
            LabeledContent("Longest stickout", value: "\(units.format(most)) \(units.symbol)")
        }
    }
}
