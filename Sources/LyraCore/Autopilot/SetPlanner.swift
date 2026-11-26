import Foundation

/// Orders a set so neighbouring tracks mix well: greedy nearest-neighbour construction
/// followed by time-capped 2-opt / swap improvement over the directed pair-score matrix.
public enum SetPlanner {
    /// Reorders `tracks` for the best average transition score.
    ///
    /// - Parameters:
    ///   - pins: indices (into `tracks`) of tracks that must keep their position.
    ///   - arc: the energy arc the order should follow.
    ///   - start: optional id of the track that must open the set (ignored when slot 0 is
    ///     pinned to another track, or when `start` itself is pinned elsewhere).
    ///   - timeBudget: wall-clock cap in seconds for the whole call (default 50 ms). The
    ///     improvement phase stops when it runs out; construction always completes.
    public static func smartOrder(tracks: [PlannerTrack], pins: Set<Int> = [], arc: EnergyArc = .steady,
                                  start: PlannerTrack.ID? = nil, timeBudget: TimeInterval = 0.05) -> [PlannerTrack] {
        let n = tracks.count
        guard n > 1 else { return tracks }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, timeBudget) * 1_000_000_000)

        // Slots that never move: pins, plus the requested opener.
        var order = [Int](repeating: -1, count: n)
        var locked = [Bool](repeating: false, count: n)
        var used = [Bool](repeating: false, count: n)
        for p in pins where p >= 0 && p < n {
            order[p] = p
            locked[p] = true
            used[p] = true
        }
        if let start, let startIndex = tracks.firstIndex(where: { $0.id == start }),
           !locked[0], !used[startIndex] {
            order[0] = startIndex
            locked[0] = true
            used[startIndex] = true
        }
        if !order.contains(-1) { return order.map { tracks[$0] } }

        let problem = OrderingProblem(tracks: tracks, arc: arc)

        // Greedy construction.
        for slot in 0..<n where order[slot] < 0 {
            var best = -1
            var bestScore = -Double.infinity
            for c in 0..<n where !used[c] {
                var s = 0.0
                if slot > 0 { s += problem.value(pair: slot - 1, order[slot - 1], c) }
                if slot + 1 < n, order[slot + 1] >= 0 { s += 0.6 * problem.value(pair: slot, c, order[slot + 1]) }
                if slot == 0 { s += problem.openerPreference(c) }
                if s > bestScore {
                    bestScore = s
                    best = c
                }
            }
            order[slot] = best
            used[best] = true
        }

        // Improvement: reversals inside free runs, then swaps of any two free slots.
        var improved = true
        while improved, DispatchTime.now().uptimeNanoseconds < deadline {
            improved = false
            reversalPass: for i in 0..<(n - 1) where !locked[i] {
                if DispatchTime.now().uptimeNanoseconds >= deadline { break reversalPass }
                var j = i + 1
                while j < n, !locked[j] {
                    if problem.reversalDelta(order, i, j) > 1e-9 {
                        var lo = i, hi = j
                        while lo < hi { order.swapAt(lo, hi); lo += 1; hi -= 1 }
                        improved = true
                    }
                    j += 1
                }
            }
            swapPass: for a in 0..<(n - 1) where !locked[a] {
                if DispatchTime.now().uptimeNanoseconds >= deadline { break swapPass }
                for b in (a + 1)..<n where !locked[b] {
                    if problem.swapDelta(order, a, b) > 1e-9 {
                        order.swapAt(a, b)
                        improved = true
                    }
                }
            }
        }
        return order.map { tracks[$0] }
    }

    /// Mean `TransitionScorer` total over the adjacent pairs of `tracks` (position-aware for the arc).
    public static func meanPairScore(_ tracks: [PlannerTrack], arc: EnergyArc = .steady) -> Double {
        guard tracks.count > 1 else { return 0 }
        var sum = 0.0
        for k in 0..<(tracks.count - 1) {
            let progress = Double(k) / Double(max(1, tracks.count - 2))
            sum += TransitionScorer.score(from: tracks[k], to: tracks[k + 1], arc: arc, progress: progress).total
        }
        return sum / Double(tracks.count - 1)
    }

    /// Rolling mode (YouTube / live queue): picks the best next track after `current`.
    /// Tracks already in `history` are skipped, and artists heard in the last four plays are
    /// penalised. Returns nil only when there is nothing to choose from.
    public static func nextTrack(after current: PlannerTrack, candidates: [PlannerTrack], history: [PlannerTrack],
                                 arc: EnergyArc = .steady, progress: Double? = nil) -> PlannerTrack? {
        let played = Set(history.map(\.id)).union([current.id])
        var pool = candidates.filter { !played.contains($0.id) }
        if pool.isEmpty { pool = candidates.filter { $0.id != current.id } }
        guard !pool.isEmpty else { return nil }

        let position = progress ?? min(1, Double(history.count + 1) / 12)
        let recentArtists = Set(history.suffix(4).map { TrackFeatures($0).artistKey }.filter { !$0.isEmpty })
        var best: PlannerTrack?
        var bestScore = -Double.infinity
        for candidate in pool {
            var s = TransitionScorer.score(from: current, to: candidate, arc: arc, progress: position).total
            if recentArtists.contains(TrackFeatures(candidate).artistKey) { s *= 0.7 }
            if s > bestScore {
                bestScore = s
                best = candidate
            }
        }
        return best
    }
}

// MARK: - Ordering problem

/// Directed pair-score matrices (one per arc phase) plus incremental move evaluation.
struct OrderingProblem {
    let n: Int
    let matrices: [[Double]]
    let phaseOfPair: [Int]
    let energy: [Double]
    let arc: EnergyArc

    init(tracks: [PlannerTrack], arc: EnergyArc) {
        n = tracks.count
        self.arc = arc
        let features = tracks.map { TrackFeatures($0) }
        energy = features.map { $0.hasEnergy ? $0.energy : 5.5 }

        var artistIDs = [Int](repeating: -1, count: n)
        var seen: [String: Int] = [:]
        for (i, f) in features.enumerated() where !f.artistKey.isEmpty {
            if let id = seen[f.artistKey] { artistIDs[i] = id } else {
                seen[f.artistKey] = seen.count
                artistIDs[i] = seen.count - 1
            }
        }

        let targets: [Double]
        if arc == .peakThenCool {
            targets = [TransitionScorer.targetEnergyStep(arc: arc, progress: 0),
                       TransitionScorer.targetEnergyStep(arc: arc, progress: 1)]
        } else {
            targets = [TransitionScorer.targetEnergyStep(arc: arc, progress: 0.5)]
        }
        let weights = TransitionScorer.Weights()
        var built: [[Double]] = []
        for target in targets {
            var m = [Double](repeating: 0, count: n * n)
            for i in 0..<n {
                for j in 0..<n where i != j {
                    let same = artistIDs[i] >= 0 && artistIDs[i] == artistIDs[j]
                    m[i * n + j] = TransitionScorer.components(features[i], features[j], energyTarget: target,
                                                               sameArtist: same, weights: weights).total
                }
            }
            built.append(m)
        }
        matrices = built
        let count = tracks.count
        phaseOfPair = (0..<max(0, count - 1)).map { k in
            if arc == .peakThenCool {
                let progress = Double(k) / Double(max(1, count - 2))
                return progress < 0.6 ? 0 : 1
            }
            return 0
        }
    }

    @inline(__always)
    func value(pair k: Int, _ a: Int, _ b: Int) -> Double {
        matrices[phaseOfPair[k]][a * n + b]
    }

    /// Bias for the first slot: build-style arcs open on the calmest track.
    func openerPreference(_ track: Int) -> Double {
        switch arc {
        case .steady: return 0
        case .build, .peakThenCool: return (10 - energy[track]) * 0.02
        }
    }

    /// Score change if the order[i...j] segment were reversed (positive = better).
    func reversalDelta(_ order: [Int], _ i: Int, _ j: Int) -> Double {
        let lo = max(0, i - 1)
        let hi = min(j, n - 2)
        guard lo <= hi else { return 0 }
        var old = 0.0
        var new = 0.0
        for k in lo...hi {
            old += value(pair: k, order[k], order[k + 1])
            let na = (k >= i && k <= j) ? order[i + j - k] : order[k]
            let nb = (k + 1 >= i && k + 1 <= j) ? order[i + j - (k + 1)] : order[k + 1]
            new += value(pair: k, na, nb)
        }
        return new - old
    }

    /// Score change if slots a and b (a < b) were swapped (positive = better).
    func swapDelta(_ order: [Int], _ a: Int, _ b: Int) -> Double {
        var old = 0.0
        var new = 0.0
        var last = -1
        // Affected pair slots, ascending; `b - 1 == a` when adjacent, so skip repeats.
        for k in [a - 1, a, b - 1, b] where k >= 0 && k <= n - 2 && k > last {
            old += value(pair: k, order[k], order[k + 1])
            let sa = k == a ? order[b] : (k == b ? order[a] : order[k])
            let sb = (k + 1) == a ? order[b] : ((k + 1) == b ? order[a] : order[k + 1])
            new += value(pair: k, sa, sb)
            last = k
        }
        return new - old
    }
}
