import Foundation

public extension Project {
    /// Why `operationIndex(matching:)` found no toolpath.
    struct OperationLookupRefusal: Error, Hashable, Sendable, LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// The index in `operations` of the toolpath `item` names, the way a person names one (`post --toolpaths`, snapshot
    /// mode's `-NativeCAMSnapshotSelect`, #384): its number in the run order, from 1; its id; or its name, which must be
    /// one toolpath's only. Throws, saying why, when none or several match.
    func operationIndex(matching item: String) throws -> Int {
        if let n = Int(item) {
            guard n >= 1, n <= operations.count else {
                throw OperationLookupRefusal(message: "The project has \(operations.count) toolpaths; there's no \(n)")
            }
            return n - 1
        }
        if let i = operations.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(item) == .orderedSame }) { return i }
        let named = operations.indices.filter { operations[$0].name == item }
        guard named.count == 1 else {
            throw OperationLookupRefusal(message: named.isEmpty
                ? "No toolpath “\(item)”" : "\(named.count) toolpaths are called “\(item)”: give its number")
        }
        return named[0]
    }

    /// The job turned into each state that turns Toolpaths ▸ 2.5D from 3D Model… off (#370), for snapshot mode's
    /// drawings of the menu item with its help: `no-model`, every 3D model and the shapes derived from them taken away;
    /// `rotary`, every model put on a rotary blank; `several`, the first flat model doubled, with nothing selected. A
    /// state the job can't be turned into (a job with no model has no rotary or doubled one) is left out.
    func fromModelUnavailableCases() -> [(name: String, project: Project)] {
        var cases: [(String, Project)] = []
        var none = self
        none.shapes.removeAll { $0.modelSpec != nil || $0.derived != nil }
        cases.append(("no-model", none))
        if shapes.contains(where: { $0.modelSpec != nil }) {
            var onBlank = self
            for i in onBlank.shapes.indices {
                if case var .model(spec) = onBlank.shapes[i].kind {
                    spec.rotary = spec.rotary ?? RotaryPlacement()
                    onBlank.shapes[i].kind = .model(spec)
                }
            }
            cases.append(("rotary", onBlank))
        }
        if let flat = shapes.first(where: { $0.modelSpec.map { $0.rotary == nil } ?? false }) {
            var two = self
            var copy = flat
            copy.id = UUID()
            copy.name = flat.name + " copy"
            two.shapes.append(copy)
            cases.append(("several", two))
        }
        return cases
    }
}
