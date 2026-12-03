import CAMCore
import SwiftUI

/// A Turned Profile's inspector (#176): its profile, where it cuts and the stubs it leaves, the clearances, then the
/// roughing (its own end mill) and the finish (the operation's bit).
struct TurningSection: View {
    let params: TurningParams
    @Binding var op: CAMOperation
    let project: Project
    let units: LengthUnit
    @Environment(ToolLibraryStore.self) private var library

    private func len(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
    private func set(_ p: TurningParams) { op.kind = .turning(p) }
    /// A stretch along the blank, as the G-code gives it: "X 3.5500 in to 8.2500 in".
    private func range(_ r: ClosedRange<Double>) -> String {
        "\(RotaryFrame(project).alignment.axisName) \(len(project.stock.workAlong(r.lowerBound))) to \(len(project.stock.workAlong(r.upperBound)))"
    }

    var body: some View {
        let p = params
        let made = TurningGenerator.surface(op: op, params: p, shapes: project.shapes(for: op), stock: project.stock,
                                            machine: project.machine, units: units)
        Section("Turned Profile") {
            let choices = TurningProfiles.candidates(project)
            Picker("Profile", selection: Binding(get: { p.profileID }, set: { id in
                var q = p
                q.profileID = id
                op.shapeIDs = [id]
                op.kind = .turning(q)
            })) {
                if !choices.contains(where: { $0.id == p.profileID }) { Text("None").tag(p.profileID) }
                ForEach(choices) { s in Text(s.name.isEmpty ? "Vector" : s.name).tag(s.id) }
            }
            .help("The open vector drawn along the blank as the part's half-profile: its height above the blank's centreline is the radius")
            switch made {
            case let .success(s):
                let r = op.tool.radius
                let lo = max(s.profile.minX, s.envelope.lowerBound + r), hi = min(s.profile.maxX, s.envelope.upperBound - r)
                LabeledContent("Part", value: "\(len(s.profile.maxX - s.profile.minX)) long, Ø\(len(2 * s.profile.maxRadius)) at most")
                // Where the part is turned, and apart from that where it's left uncut (a square pommel), so a pass over the
                // pommel isn't read as the part starting there (#329).
                let turned = s.profile.turnedStretches
                if let first = turned.first, let last = turned.last {
                    LabeledContent("Turned", value: range(first.lowerBound...last.upperBound))
                        .help("Where the profile is turned along the blank, as the G-code gives it")
                }
                if !s.profile.surfaceSpans.isEmpty {
                    LabeledContent("Left uncut", value: s.profile.surfaceSpans.map(range).joined(separator: "; "))
                        .help("Where the profile is drawn on the blank's surface\(project.stock.rotary?.shape == .squareBar ? ", so the bar stays square there" : "")")
                }
                LabeledContent("Finish passes", value: range(lo...hi))
                    .help("Where the finishing bit's centre runs along the blank, as the G-code gives it. Over a stretch left uncut it passes clear of the blank without cutting")
                if let blank = project.stock.rotary {
                    LabeledContent("Chuck stub", value: "\(len(s.profile.minX)) (\(len(blank.grip)) in the jaws)")
                    LabeledContent("Tailstock stub", value: len(blank.length - s.profile.maxX))
                }
                ForEach(s.warnings, id: \.self) { SectionNote(text: $0, warning: true) }
                ForEach(s.notes, id: \.self) { SectionNote(text: $0) }
            case let .failure(refusal):
                SectionNote(text: refusal.message, warning: true)
            }
            LengthField(title: "Chuck clearance", mm: Binding(get: { p.chuckGap }, set: { var q = p; q.chuckClearance = max(0, $0); set(q) }),
                        units: units, help: "Gap between the chuck's jaw face and the nearest edge of the cutter")
            LengthField(title: "Tailstock clearance", mm: Binding(get: { p.tailstockGap }, set: { var q = p; q.tailstockClearance = max(0, $0); set(q) }),
                        units: units, help: "Gap between the blank's tailstock end and the nearest edge of the cutter; 0 only with No tailstock (Machine ▸ Rotary axis)")
        }
        Section("Roughing") {
            let bits = library.tools.filter(TurningProfiles.roughsWith)
            Toggle("Rough first", isOn: Binding(get: { p.roughing != nil }, set: { on in
                var q = p
                q.roughing = on ? TurningRoughing(tool: TurningProfiles.roughingBit(library.tools)) : nil
                set(q)
            }))
            .help("Clear most of the stock with an end mill before the finish, leaving its allowance")
            if let rough = p.roughing {
                Picker("Roughing bit", selection: Binding(get: { rough.tool.id }, set: { id in
                    guard let t = library.tool(id: id) else { return }
                    var q = p
                    q.roughing?.tool = t
                    set(q)
                })) {
                    if !bits.contains(where: { $0.id == rough.tool.id }) { Text("T\(rough.tool.number) \(rough.tool.name)").tag(rough.tool.id) }
                    ForEach(bits) { t in Text("T\(t.number) \(t.name)").tag(t.id) }
                }
                .help("A flat or bull-nose end mill from the library; its feeds come with it")
                LabeledContent("Feed", value: "\(units.format(rough.tool.cutting.feedRate, decimals: 1)) \(units.symbol)/min at "
                    + "\(Int(rough.tool.cutting.spindleRPM)) rpm")
            }
        }
        let profile: TurnedProfile? = if case let .success(s) = made { s.profile } else { nil }
        if let rough = p.roughing {
            let narrowest = profile?.minRadius
            RotaryRoughSection(params: rough.params, op: op, project: project, units: units, turning: (rough.tool, narrowest)) { r in
                var q = p
                q.roughing?.params = r
                set(q)
            }
        }
        RotaryFinishSection(params: p.finish, op: op, project: project, units: units, turning: true, turnedRadius: profile?.maxRadius) { f in var q = p; q.finish = f; set(q) }
    }
}

/// What Add Toolpath ▸ Turned Profile and the inspector share: which vectors can be a profile, and the roughing bit.
enum TurningProfiles {
    /// The vectors a turning can take as its profile: each one open line, not a model or a keep-out.
    static func candidates(_ project: Project) -> [DesignShape] {
        project.shapes.filter(isProfile)
    }

    static func isProfile(_ s: DesignShape) -> Bool {
        guard s.modelSpec == nil, !s.isKeepOut else { return false }
        let lines = s.polylines(tolerance: 0.05)
        return lines.count == 1 && !lines[0].isClosed
    }

    /// The bits a turning roughs with: flat and bull-nose end mills.
    static func roughsWith(_ t: Tool) -> Bool { t.shape == .flatEndMill || t.shape == .bullNose }

    /// A new turning's roughing bit: the library's 1/4" end mill, as the engine's fixtures rough with, or its first end mill.
    static func roughingBit(_ library: [Tool]) -> Tool {
        let bits = library.filter(roughsWith)
        return bits.first { $0.shape == .flatEndMill && abs($0.diameter - 0.25.inch) < 0.01 } ?? bits.first
            ?? ToolLibrary.starter.tool(number: 1)!
    }
}
