#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import LyraCore

// Phrase structure for a beat-gridded track (WP1).
//
// Per-bar features (level in dB, low/high band levels, thresholded low/high flux)
// feed a novelty curve: the distance between the mean features of the four bars
// after a bar and the four bars before it. Phrase starts are downbeats on an
// 8-bar (32-beat) lattice whose phase is voted by the novelty peaks (anchored on
// the first bar with real content). A strong novelty peak sitting 3+ bars off the
// lattice re-anchors it from that bar on, so an odd-length break doesn't push every
// later phrase start off by a few bars. Intro end and outro start come from a
// per-bar energy proxy; both are heuristics.

public enum PhraseDetector {
    public static func detect(mono: [Float], sampleRate: Double, grid: BeatGrid) -> PhraseMap {
        let beatsPerBar = grid.beatsPerBar
        guard grid.bpm > 0, beatsPerBar > 0, sampleRate >= 8_000, !mono.isEmpty,
              let env = HopEnergies(mono: mono, sampleRate: sampleRate) else {
            return PhraseMap(phraseStartBeats: [])
        }
        let duration = Double(mono.count) / sampleRate
        var beatCount = 0
        while beatCount < 200_000 && grid.time(ofBeat: Double(beatCount)) < duration { beatCount += 1 }

        let firstBar = grid.downbeatPhase
        let barCount = (beatCount - firstBar) / beatsPerBar
        guard barCount >= 1 else { return PhraseMap(phraseStartBeats: []) }
        guard barCount >= 4 else { return PhraseMap(phraseStartBeats: [firstBar]) }

        let features = barFeatures(env: env, grid: grid, firstBar: firstBar, barCount: barCount)
        let novelty = noveltyCurve(features.vectors, window: 4)
        let startBar = features.contentStartBar

        let starts = phraseStartBars(novelty: novelty, startBar: startBar, barCount: barCount)
        func beat(ofBar bar: Int) -> Int { firstBar + bar * beatsPerBar }

        // Snap a heuristic bar to the nearest phrase start within 2 bars (ties go earlier).
        func snapped(_ bar: Int) -> Int {
            var best = bar
            var bestDistance = 3
            for candidate in starts where abs(candidate - bar) < bestDistance {
                best = candidate
                bestDistance = abs(candidate - bar)
            }
            return best
        }

        let (introBar, outroBar) = introOutro(intensity: features.intensity, startBar: startBar)
        return PhraseMap(phraseStartBeats: starts.map(beat(ofBar:)),
                         introEndBeat: introBar.map { beat(ofBar: snapped($0)) },
                         outroStartBeat: outroBar.map { beat(ofBar: snapped($0)) })
    }

    // MARK: - Per-bar features

    struct BarFeatures {
        var vectors: [[Float]]        // barCount x 5, comparable units (6 dB = 1)
        var intensity: [Float]        // loudness proxy x (1 + low-band ratio), normalized so P90 = 1
        var contentStartBar: Int
    }

    static func barFeatures(env: HopEnergies, grid: BeatGrid, firstBar: Int, barCount: Int) -> BarFeatures {
        let beatsPerBar = grid.beatsPerBar
        let hopsPerSecond = env.sampleRate / Double(HopEnergies.hop)
        let n = env.count

        func mean(_ a: [Float]) -> Float {
            var m: Float = 0
            vDSP_meanv(a, 1, &m, vDSP_Length(max(1, a.count)))
            return max(m, 1e-12)
        }
        let meanLow = mean(env.low), meanHigh = mean(env.high), meanFull = mean(env.full)
        func dB(_ power: Float, _ reference: Float) -> Float { 10 * log10f(max(power / reference, 1e-4)) }

        // Hop-level dB series for the flux terms.
        var lowDB = [Float](repeating: 0, count: n)
        var highDB = [Float](repeating: 0, count: n)
        for h in 0..<n {
            lowDB[h] = dB(env.low[h], meanLow)
            highDB[h] = dB(env.high[h], meanHigh)
        }

        var vectors = [[Float]](repeating: [0, 0, 0, 0, 0], count: barCount)
        var power = [Float](repeating: 0, count: barCount)
        var rawIntensity = [Float](repeating: 0, count: barCount)
        for b in 0..<barCount {
            let t0 = grid.time(ofBeat: Double(firstBar + b * beatsPerBar))
            let t1 = grid.time(ofBeat: Double(firstBar + (b + 1) * beatsPerBar))
            let h0 = max(0, min(n - 1, Int(t0 * hopsPerSecond)))
            let h1 = max(h0 + 1, min(n, Int(t1 * hopsPerSecond)))
            let len = Float(h1 - h0)
            var low: Float = 0, high: Float = 0, full: Float = 0
            var fluxLow: Float = 0, fluxHigh: Float = 0
            for h in h0..<h1 {
                low += env.low[h]; high += env.high[h]; full += env.full[h]
                if h > 0 {
                    fluxLow += max(0, lowDB[h] - lowDB[h - 1] - 3)
                    fluxHigh += max(0, highDB[h] - highDB[h - 1] - 3)
                }
            }
            low /= len; high /= len; full /= len
            power[b] = full
            let lowRatio = full > 0 ? min(1, low / full) : 0
            rawIntensity[b] = sqrt(full) * (1 + lowRatio)
            let perBeat = 6 * Float(beatsPerBar)
            vectors[b] = [dB(full, meanFull) / 6, dB(low, meanLow) / 6, dB(high, meanHigh) / 6,
                          0.5 * fluxLow / perBeat, 0.5 * fluxHigh / perBeat]
        }

        // Content starts at the first bar with at least 1% of the loud-bar power.
        let sortedPower = power.sorted()
        let p90 = sortedPower[min(barCount - 1, Int(Double(barCount) * 0.9))]
        var contentStart = 0
        while contentStart < barCount - 1 && power[contentStart] < 0.01 * p90 { contentStart += 1 }

        let sortedIntensity = rawIntensity.sorted()
        let intensityP90 = max(sortedIntensity[min(barCount - 1, Int(Double(barCount) * 0.9))], 1e-12)
        let intensity = rawIntensity.map { $0 / intensityP90 }
        return BarFeatures(vectors: vectors, intensity: intensity, contentStartBar: contentStart)
    }

    // MARK: - Novelty

    /// Distance between the mean feature vectors of the `window` bars after and before each bar.
    /// Needs at least two bars on each side, otherwise 0.
    static func noveltyCurve(_ vectors: [[Float]], window: Int) -> [Float] {
        let bars = vectors.count
        let dims = vectors.first?.count ?? 0
        var novelty = [Float](repeating: 0, count: bars)
        guard bars >= 4, dims > 0 else { return novelty }
        // Prefix sums per dimension for O(1) window means.
        var prefix = [[Float]](repeating: [Float](repeating: 0, count: bars + 1), count: dims)
        for d in 0..<dims {
            for b in 0..<bars { prefix[d][b + 1] = prefix[d][b] + vectors[b][d] }
        }
        for b in 2..<(bars - 1) {
            let leftStart = max(0, b - window), rightEnd = min(bars, b + window)
            let leftCount = b - leftStart, rightCount = rightEnd - b
            guard leftCount >= 2, rightCount >= 2 else { continue }
            var sumSquares: Float = 0
            for d in 0..<dims {
                let left = (prefix[d][b] - prefix[d][leftStart]) / Float(leftCount)
                let right = (prefix[d][rightEnd] - prefix[d][b]) / Float(rightCount)
                sumSquares += (right - left) * (right - left)
            }
            novelty[b] = sqrt(sumSquares)
        }
        return novelty
    }

    // MARK: - Phrase lattice

    static let phraseBars = 8

    /// Bar indices where phrases start, ascending.
    static func phraseStartBars(novelty: [Float], startBar: Int, barCount: Int) -> [Int] {
        let maxNovelty = novelty.max() ?? 0
        var anchor = startBar

        if maxNovelty >= 0.4 {
            // Vote for the lattice phase with the largest novelty support. A small prior
            // favours phrases that start where the music starts.
            var bestOffset = 0
            var bestScore: Float = -1
            for offset in 0..<phraseBars {
                var score = latticeSupport(novelty, anchor: startBar + offset, from: startBar)
                if offset == 0 { score *= 1.25 }
                if score > bestScore { bestScore = score; bestOffset = offset }
            }
            anchor = startBar + bestOffset
        }

        // Re-anchor on dominant peaks that sit 3+ bars off the current lattice, but only
        // if the shifted lattice explains the following phrases clearly better.
        var anchors = [anchor]
        if maxNovelty >= 0.4 {
            let strong = max(0.8 * maxNovelty, 0.5)
            for p in 2..<max(2, barCount - 1) where novelty[p] >= strong
                && novelty[p] >= novelty[p - 1] && novelty[p] > novelty[p + 1] && p > anchors[anchors.count - 1] {
                let current = anchors[anchors.count - 1]
                var offset = (p - current) % phraseBars
                if offset > phraseBars / 2 { offset -= phraseBars }
                guard abs(offset) >= 3 else { continue }
                let oldSupport = latticeSupport(novelty, anchor: current, from: p, count: 4)
                let newSupport = latticeSupport(novelty, anchor: p, from: p, count: 4)
                if newSupport > 1.5 * oldSupport { anchors.append(p) }
            }
        }

        var starts = Set<Int>([startBar])
        for (i, a) in anchors.enumerated() {
            let end = i + 1 < anchors.count ? anchors[i + 1] : barCount
            var bar = a
            while bar < end && bar < barCount {
                if bar >= startBar { starts.insert(bar) }
                bar += phraseBars
            }
        }
        return starts.sorted()
    }

    /// Sum of novelty at `anchor + 8m` for bars >= `from` (at most `count` lattice points when given).
    static func latticeSupport(_ novelty: [Float], anchor: Int, from: Int, count: Int = .max) -> Float {
        var support: Float = 0
        var bar = anchor
        while bar < from { bar += phraseBars }
        var used = 0
        while bar < novelty.count && used < count {
            support += novelty[bar]
            bar += phraseBars
            used += 1
        }
        return support
    }

    // MARK: - Intro / outro

    /// First sustained rise out of the opening level and the start of the trailing
    /// low-energy section, in bars. Both are nil when the track has no such section.
    static func introOutro(intensity: [Float], startBar: Int) -> (intro: Int?, outro: Int?) {
        let bars = intensity.count
        guard bars - startBar >= 8 else { return (nil, nil) }
        let body = Array(intensity[startBar...]).sorted()
        let level = body[min(body.count - 1, Int(Double(body.count) * 0.75))]
        guard level > 0 else { return (nil, nil) }
        let low = 0.75 * level

        // Intro: leading run below `low`, then a rise that stays up for at least 4 bars.
        var intro: Int?
        var lead = startBar
        while lead < bars && intensity[lead] < low { lead += 1 }
        if lead - startBar >= 2 && lead < bars {
            let end = min(bars, lead + 4)
            var sum: Float = 0
            for b in lead..<end { sum += intensity[b] }
            if sum / Float(end - lead) >= low { intro = lead }
        }

        // Outro: trailing run below `low` of at least 4 bars that begins after the intro.
        var outro: Int?
        var tail = bars
        while tail > startBar && intensity[tail - 1] < low { tail -= 1 }
        if bars - tail >= 4 && tail > startBar + 4 && tail > (intro ?? startBar) { outro = tail }
        return (intro, outro)
    }
}
