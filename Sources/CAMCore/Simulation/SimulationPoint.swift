import Foundation

public extension SimulationTimeline {
    /// A place part way through a simulation (#363), for snapshot mode's `-NativeCAMSnapshotSimProgress`: a fraction of
    /// the run time, on the same scale as the simulation bar's scrubber, or the end of one of the job's moves.
    enum Point: Equatable, Sendable {
        /// That fraction of the run time, 0 to 1.
        case fraction(Double)
        /// Just after the job's move with this number (`Step.move`, from 1).
        case move(Int)

        /// `0.4` or `40%`: that fraction of the run time; `move:120` (or `move 120`): just after the job's 120th move.
        /// nil for anything else, a fraction outside 0…1 included.
        public init?(_ text: String) {
            let t = text.trimmingCharacters(in: .whitespaces).lowercased()
            if t.hasPrefix("move") {
                let n = t.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: ": ="))
                guard let k = Int(n) else { return nil }
                self = .move(k)
                return
            }
            let percent = t.hasSuffix("%")
            guard let v = Double(percent ? String(t.dropLast()) : t), v.isFinite else { return nil }
            let f = percent ? v / 100 : v
            guard f >= 0, f <= 1 else { return nil }
            self = .fraction(f)
        }
    }

    /// Why a `Point` isn't in this simulation.
    struct PointRefusal: Error, Hashable, Sendable, LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// How many moves the job has: the last `Step.move`.
    var moveCount: Int { steps.last(where: { $0.move != nil })?.move ?? 0 }

    /// The time `point` is at: for a fraction, that fraction of the run time; for a move, the time it ends.
    /// Throws when the move isn't one of the job's.
    func time(at point: Point) throws -> Double {
        switch point {
        case let .fraction(f):
            return duration * max(0, min(1, f))
        case let .move(n):
            let count = moveCount
            guard n >= 1, n <= count else {
                throw PointRefusal(message: "The job has \(count) moves; there's no move \(n)")
            }
            let s = steps.first { $0.move == n }!
            return s.startTime + s.duration
        }
    }
}
