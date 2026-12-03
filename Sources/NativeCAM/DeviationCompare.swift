import CAMCore
import Foundation
import SwiftUI
import simd

/// The deviation map in the app (#172): **Compare** in the simulation bar colours the simulated stock by how far each
/// cell is from the model, or from the 2.5D design where no 3D toolpath reaches (gouges only), live at the play head (the shader does that from the target, `DeviationOverlay`), with a
/// legend over the viewport and a summary of the finished job. The summary runs on a copy of the simulation taken to
/// the end, in the background, so it doesn't follow the play head. Nothing here changes what's cut.
struct DeviationState {
    var overlay: DeviationOverlay
    /// What the stock is compared with, as the legend says it.
    var against: DeviationTarget.Against
    /// The job has a 3D model to compare with; false when only its 2.5D design is compared.
    var hasModel: Bool
    /// Some cells are compared with the 2.5D design.
    var hasDesign: Bool
    var cellSize: Double
    /// The finest tolerance the cells can show for these bits, mm.
    var floor: Double
    /// The tolerance in use, mm.
    var tolerance: Double
    /// The finished job's summary; nil while it's being worked out.
    var report: DeviationReport?
}

/// What a tolerance change needs to redo the summary without simulating again.
struct DeviationCache: Sendable {
    var target: DeviationTarget
    var end: HeightGrid
    var toolpaths: [Toolpath]
    /// Which move cut deepest where, for the probe.
    var attribution: CutAttribution
}

/// The probe (#172): a point on the carved stock, under the pointer or pinned by a click. Its reading is taken at the
/// play head each time it's shown (`Workspace.deviationReading(at:)`); the move that cut deepest there is the whole job's.
struct DeviationProbe: Equatable {
    var point: Vec2
    /// Nil until it's been looked up (debounced while the pointer moves).
    var hit: CutAttribution.Hit?
    var looked = false
}

/// Move the camera to `point`, framing about `radius` round it.
struct FocusRequest: Equatable {
    var point: SIMD3<Float>
    var radius: Float
    var id: Int
}

extension Workspace {
    static let deviationToleranceKey = "NativeCAMDeviationToleranceMM"

    /// The tolerance for `units` and the cells' floor: the one asked for, or the default, never below the floor.
    func deviationTolerance(units: LengthUnit, floor: Double) -> Double {
        max(deviationTolerance ?? DeviationMap.defaultTolerance(units), floor)
    }

    /// Turns Compare on or off.
    func setDeviation(_ on: Bool, project: Project) {
        showDeviation = on
        if on { refreshDeviation(project) } else { clearDeviation() }
    }

    func clearDeviation() {
        deviationTask?.cancel()
        deviationTask = nil
        deviationCache = nil
        deviation = nil
        deviationProblem = nil
        clearProbes()
    }

    func clearProbes() {
        probeTask?.cancel()
        hoveredProbe = nil
        pinnedProbe = nil
    }

    /// The comparison at `p` at the play head; nil where nothing is compared or before the target is built.
    func deviationReading(at p: Vec2) -> DeviationTarget.Reading? {
        guard let cache = deviationCache, let session, rotaryAxis == nil else { return nil }
        return cache.target.reading(at: p, grid: session.grid)
    }

    /// The pointer moved over the stock (nil: off it). The move that cut deepest is looked up once it rests a moment.
    func hoverProbe(at p: Vec2?) {
        probeTask?.cancel()
        guard showDeviation, let p, deviationCache != nil else { hoveredProbe = nil; return }
        hoveredProbe = DeviationProbe(point: p)
        probeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, var probe = self.hoveredProbe, probe.point == p else { return }
            probe.hit = self.deepestCut(at: p)
            probe.looked = true
            self.hoveredProbe = probe
        }
    }

    /// A click on the stock pins the probe there; a click on the same cell again unpins it.
    func pinProbe(at p: Vec2) {
        guard showDeviation, let cache = deviationCache else { return }
        if let pinned = pinnedProbe, let a = deviationReading(at: pinned.point), let b = deviationReading(at: p),
           a.column == b.column, a.row == b.row {
            pinnedProbe = nil
            return
        }
        guard cache.target.reading(at: p, grid: cache.end) != nil else { pinnedProbe = nil; return }
        pinnedProbe = DeviationProbe(point: p, hit: deepestCut(at: p), looked: true)
    }

    /// The move that cut deepest at `p`'s cell centre in the whole job.
    private func deepestCut(at p: Vec2) -> CutAttribution.Hit? {
        guard let cache = deviationCache, let r = cache.target.reading(at: p, grid: cache.end) else { return nil }
        return cache.attribution.deepest(at: cache.target.center(r.column, r.row))
    }

    /// The toolpath a probe's hit names.
    func toolpathName(_ hit: CutAttribution.Hit) -> String? {
        guard let cache = deviationCache, cache.toolpaths.indices.contains(hit.toolpath) else { return nil }
        return cache.toolpaths[hit.toolpath].name
    }

    /// Builds the target for the simulation running now, then the finished job's summary, in the background.
    func refreshDeviation(_ project: Project) {
        deviationTask?.cancel()
        deviationCache = nil
        deviation = nil
        deviationProblem = nil
        clearProbes()
        guard showDeviation, let session else { return }
        if let refusal = DeviationTarget.appRefusal(for: project) {
            deviationProblem = Self.problem(refusal)
            return
        }
        guard let job = shownJob else { return }
        var against = DeviationTarget.Against.model
        if deviationAgainstAllowance, let a = DeviationTarget.roughingAllowance(project) { against = .allowance(a) }
        let units = project.displayUnits
        let asked = deviationTolerance
        deviationTask = Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) { () -> Result<(DeviationCache, Double), Error> in
                do {
                    let target = try DeviationTarget.build(project: project, job: job, grid: session.grid, against: against)
                    let toolpaths = session.timeline.toolpaths
                    let floor = DeviationMap.toleranceFloor(target: target, toolpaths: toolpaths, cellSize: session.grid.cellSize)
                    var end = session
                    end.runToEnd()
                    return .success((DeviationCache(target: target, end: end.grid, toolpaths: toolpaths,
                                                    attribution: CutAttribution(toolpaths: toolpaths)), floor))
                } catch {
                    return .failure(error)
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            switch built {
            case let .failure(error):
                self.deviationProblem = (error as? DeviationTarget.Refusal).map(Self.problem) ?? "Can't compare: \(error.localizedDescription)"
            case let .success((cache, floor)):
                self.deviationCache = cache
                self.deviationVersion += 1
                let tolerance = max(asked ?? DeviationMap.defaultTolerance(units), floor)
                let overlay = DeviationOverlay(columns: cache.target.columns, rows: cache.target.rows, target: cache.target.packed(),
                                               version: self.deviationVersion, tolerance: Float(tolerance),
                                               steepCosine: Float(cos(DeviationMap.steepAngle * .pi / 180)))
                self.deviation = DeviationState(overlay: overlay, against: against, hasModel: cache.target.hasModel,
                                                hasDesign: cache.target.designCells > 0, cellSize: cache.end.cellSize, floor: floor,
                                                tolerance: tolerance, report: nil)
                await self.summarizeDeviation()
            }
        }
    }

    /// Sets the tolerance (mm, never below the floor): the colours change at once, the summary once it's redone.
    func setDeviationTolerance(_ mm: Double) {
        guard var state = deviation else { deviationTolerance = mm; return }
        let t = max(mm, state.floor)
        deviationTolerance = t
        guard abs(t - state.tolerance) > 1e-9 else { return }
        state.tolerance = t
        state.overlay.tolerance = Float(t)
        state.report = nil
        deviation = state
        deviationTask?.cancel()
        deviationTask = Task { [weak self] in await self?.summarizeDeviation() }
    }

    /// Works out the finished job's summary at the tolerance in use.
    private func summarizeDeviation() async {
        guard let cache = deviationCache, let state = deviation else { return }
        let tolerance = state.tolerance, floor = state.floor
        let report = await Task.detached(priority: .userInitiated) {
            let map = DeviationMap(grid: cache.end, target: cache.target, tolerance: tolerance)
            return DeviationReport(map: map, target: cache.target, toleranceFloor: floor, toolpaths: cache.toolpaths)
        }.value
        guard !Task.isCancelled, var now = deviation, abs(now.tolerance - tolerance) < 1e-12 else { return }
        now.report = report
        deviation = now
    }

    /// Moves the camera to a spot of the summary, at the finished job's height there.
    func focus(on spot: DeviationReport.Spot) {
        var z: Float = 0
        if let cache = deviationCache {
            let g = cache.end
            let c = Int(((spot.x - g.origin.x) / g.cellSize).rounded()), r = Int(((spot.y - g.origin.y) / g.cellSize).rounded())
            if c >= 0, r >= 0, c < g.columns, r < g.rows { z = g.heights[g.index(c, r)] }
        }
        let radius = Float(max(15, 4 * spot.area.squareRoot()))
        focusRequest = FocusRequest(point: SIMD3(Float(spot.x), Float(spot.y), z), radius: radius, id: (focusRequest?.id ?? 0) + 1)
    }

    static func problem(_ refusal: DeviationTarget.Refusal) -> String {
        switch refusal {
        case .rotary: "Not available in the app on rotary jobs yet: nativecam-cli sim --deviation compares 3D rotary toolpaths, Turned Profiles, Rounding, wrapped profiles, pockets, holes and flutes, and indexed faces"
        case .sheets: "Not available on jobs nested onto several sheets yet"
        case .nothing: "Nothing to compare: the job has no 3D toolpath with a model, and no 2.5D toolpath it can judge (rounding and mouldings aren't)"
        }
    }
}

/// Over the viewport while Compare is on: the bands in the project's units, what's compared, the tolerance and the
/// cells' limit.
struct DeviationLegend: View {
    @Bindable var workspace: Workspace
    let project: Project

    var body: some View {
        let u = project.displayUnits
        VStack(alignment: .leading, spacing: 6) {
            if let problem = workspace.deviationProblem {
                Label(problem, systemImage: "info.circle").foregroundStyle(.secondary)
            } else if let state = workspace.deviation {
                header(state, u)
                bands(state.tolerance, u)
                Text("+ material left, − gouge").foregroundStyle(.secondary)
                Text(limit(state, u)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let probe = workspace.pinnedProbe ?? workspace.hoveredProbe {
                    Divider()
                    DeviationProbeView(workspace: workspace, project: project, probe: probe, pinned: workspace.pinnedProbe != nil)
                } else {
                    Text("Point at the stock to read it; click to pin.").foregroundStyle(.secondary)
                }
                if state.report == nil {
                    HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Summing up the finished job…") }
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Building the comparison…") }
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .frame(width: 300, alignment: .leading)
        .padding(10)
        .nativeGlass(cornerRadius: 10)
    }

    @ViewBuilder private func header(_ state: DeviationState, _ u: LengthUnit) -> some View {
        HStack {
            if let a = DeviationTarget.roughingAllowance(project) {
                Picker("Compared against", selection: Binding(get: { workspace.deviationAgainstAllowance }, set: { on in
                    workspace.deviationAgainstAllowance = on
                    workspace.refreshDeviation(project)
                })) {
                    Text("Model").tag(false)
                    Text("Model + \(u.format(a, decimals: u == .inch ? 3 : 2)) \(u.symbol) allowance").tag(true)
                }
                .fixedSize()
                .help("Compare a roughing pass with what it should leave: the model grown by the roughing allowance all round")
            } else {
                Text(verbatim: "Compared against: \(!state.hasModel ? "2.5D design (gouges only)" : state.hasDesign ? "Model and 2.5D design" : "Model")")
                    .bold()
                    .help("Where no 3D toolpath reaches, the job's profiles, pockets, holes, V-carves, prisms, chamfers, edge profiles and flutes: "
                          + "their parts and the material beside them stay at the top, nothing goes deeper than its cut depth, and "
                          + "a sloped surface nowhere below its slope. Only gouges count there.")
            }
            Spacer(minLength: 0)
        }
        HStack(spacing: 2) {
            Text("Tolerance ±")
            Text("\(u.format(state.tolerance, decimals: u == .inch ? 4 : 3)) \(u.symbol)").monospacedDigit()
            Stepper("Tolerance", value: Binding(get: { state.tolerance }, set: { workspace.setDeviationTolerance($0) }),
                    in: max(state.floor, step(u))...max(state.floor, 25), step: step(u))
                .labelsHidden()
                .help("The grey band. It can't go below \(u.format(state.floor, decimals: u == .inch ? 4 : 3)) \(u.symbol): "
                      + "finer than the simulation's cells can show for these bits")
        }
    }

    /// The stepper's step, mm: 0.001 in or 0.02 mm, which is also the finest tolerance it goes to.
    private func step(_ u: LengthUnit) -> Double { u == .inch ? 0.001.inch : 0.02 }

    private func bands(_ t: Double, _ u: LengthUnit) -> some View {
        let d = u == .inch ? 3 : 2
        func f(_ mm: Double) -> String { u.format(mm, decimals: d) }
        let labels = ["< −\(f(4 * t))", "< −\(f(2 * t))", "< −\(f(t))", "±\(f(t))", "> \(f(t))", "> \(f(2 * t))", "> \(f(4 * t))"]
        return HStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { k in
                let c = DeviationImage.colors[k]
                VStack(spacing: 2) {
                    Rectangle().fill(Color(red: c.r / 255, green: c.g / 255, blue: c.b / 255)).frame(height: 10)
                    Text(labels[k]).font(.system(size: 8)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
    }

    private func limit(_ state: DeviationState, _ u: LengthUnit) -> String {
        String(format: "Cells %.2f mm. Gouges narrower than about %@ %@ may not show, and show no deeper than they are. "
               + "Striped cells are steep: estimated across the surface.", state.cellSize, u.format(2 * state.cellSize), u.symbol)
    }
}

/// The finished job's summary, from the badge on Compare: the worst places, each one a button that moves the camera there.
struct DeviationSummary: View {
    @Bindable var workspace: Workspace
    let project: Project

    var body: some View {
        let u = project.displayUnits
        VStack(alignment: .leading, spacing: 8) {
            if let report = workspace.deviation?.report {
                Text("The finished job").font(.headline)
                ForEach(report.lines(units: u).dropFirst(), id: \.self) {
                    Text($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "[warning] ", with: ""))
                }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                if !report.gouges.isEmpty || !report.leftovers.isEmpty {
                    Divider()
                    ForEach(Array((report.gouges + report.leftovers).enumerated()), id: \.offset) { _, spot in
                        Button { workspace.focus(on: spot) } label: { row(spot, u) }
                            .buttonStyle(.borderless)
                    }
                }
            } else if let problem = workspace.deviationProblem {
                Text(problem)
            } else {
                HStack { ProgressView().controlSize(.small); Text("Summing up the finished job…") }
            }
        }
        .padding(12)
        .frame(width: 420, alignment: .leading)
    }

    private func row(_ s: DeviationReport.Spot, _ u: LengthUnit) -> some View {
        let gouge = s.deviation < 0
        let d = u == .inch ? 4 : 3
        return HStack(spacing: 6) {
            Image(systemName: gouge ? "exclamationmark.triangle.fill" : "circle.fill")
                .foregroundStyle(gouge ? Color.red : Color.blue)
            Text("\(gouge ? "Gouge at least" : "Left") \(u.format(abs(s.deviation), decimals: d)) \(u.symbol)").monospacedDigit()
            Text("X \(u.format(s.x, decimals: d)) Y \(u.format(s.y, decimals: d))").monospacedDigit().foregroundStyle(.secondary)
            if let t = s.toolpath { Text(t).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .contentShape(Rectangle())
        .help(s.steep ? "Steep: estimated across the surface. Click to look at it." : "Click to look at it")
    }
}

/// The probe's readout in the legend: the deviation at the play head, the target and stock heights, and the move that
/// cut deepest there.
struct DeviationProbeView: View {
    @Bindable var workspace: Workspace
    let project: Project
    let probe: DeviationProbe
    let pinned: Bool

    private var u: LengthUnit { project.displayUnits }
    private var d: Int { u == .inch ? 4 : 3 }
    private func len(_ mm: Float) -> String { "\(u.format(Double(mm), decimals: d)) \(u.symbol)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(pinned ? "Pinned" : "Under the pointer").bold()
                Text(verbatim: "X \(u.format(probe.point.x, decimals: d)) Y \(u.format(probe.point.y, decimals: d))")
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if pinned {
                    Button { workspace.pinnedProbe = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help("Unpin")
                }
            }
            if let r = workspace.deviationReading(at: probe.point) {
                let tol = Float(workspace.deviation?.tolerance ?? 0)
                Text(verbatim: verdict(r, tol)).monospacedDigit()
                if r.steep {
                    Text(verbatim: "Steep: estimated across the surface; \(len(r.vertical)) straight down").foregroundStyle(.secondary)
                }
                Text(verbatim: "\(r.kind == .part ? "Design" : "Model") \(len(r.target)), stock \(len(r.height))"
                     + (r.kind == .surround ? " (outside the model: gouges only)" : r.kind == .part ? " (2.5D design: gouges only)"
                        : r.kind == .derived ? " (model under 2.5D toolpaths: gouges only)" : ""))
                    .monospacedDigit().foregroundStyle(.secondary)
                if let hit = probe.hit, let name = workspace.toolpathName(hit) {
                    Text(verbatim: "Cut deepest in the job by \"\(name)\" move \(hit.move)").foregroundStyle(.secondary).lineLimit(2)
                } else if !probe.looked {
                    Text("Finding the move that cut it…").foregroundStyle(.tertiary)
                }
            } else {
                Text("Not compared here").foregroundStyle(.secondary)
            }
        }
    }

    private func verdict(_ r: DeviationTarget.Reading, _ tol: Float) -> String {
        if abs(r.value) <= tol { return "Within tolerance (\(r.value < 0 ? "−" : "+")\(len(abs(r.value))))" }
        return r.value < 0 ? "Gouge: at least \(len(-r.value))" : "Left: \(len(r.value))"
    }
}

extension DeviationTarget {
    /// `refusal(for:)` as the app's Compare sees it: the rotary map (#250) is the command line's until the app draws it
    /// on the blank.
    static func appRefusal(for project: Project) -> Refusal? {
        project.stock.rotary != nil ? .rotary : refusal(for: project)
    }
}
