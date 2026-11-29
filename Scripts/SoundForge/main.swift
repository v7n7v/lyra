// SoundForge: Lyra's offline sound-pad synthesizer.
//
// Every sound in Assets/Sounds is generated here from scratch (oscillators, FM, filtered noise, envelopes,
// small reverbs and echoes), so the set is ours outright: no downloads, no licences. Output is
// deterministic: every random choice comes from a seeded generator (seeded by the sound id), no clocks,
// no hash-ordered containers, so two runs write identical bytes.
//
//   SoundForge [--out DIR] [--check] [--probe FILE.wav]   (Scripts/generate_sounds.sh compiles and runs it)
//
// Without --check it renders every sound, writes 48 kHz stereo 16-bit WAVs (TPDF dithered) plus catalog.json and
// CREDITS.md, then runs the analysis pass over the files it just wrote. With --check it only analyses.
//
// Part of Lyra, GPL-3.0.

import Foundation

// MARK: - Basics

let SR: Double = 48_000
let SRI: Int = 48_000
let TWO_PI = 2.0 * Double.pi

@inline(__always) func ns(_ seconds: Double) -> Int { Int((seconds * SR).rounded()) }
@inline(__always) func clampD(_ x: Double, _ a: Double, _ b: Double) -> Double { min(max(x, a), b) }
@inline(__always) func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
@inline(__always) func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = clampD((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}
@inline(__always) func dbToLin(_ db: Double) -> Double { pow(10.0, db / 20.0) }
@inline(__always) func linToDb(_ x: Double) -> Double { 20.0 * log10(max(x, 1e-12)) }

/// splitmix64: tiny, fast, fully deterministic.
struct RNG {
    var state: UInt64
    init(_ seed: UInt64) {
        state = seed &+ 0x9E37_79B9_7F4A_7C15
        for _ in 0..<8 { _ = next() }
    }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// [0, 1)
    mutating func uni() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
    /// [-1, 1)
    mutating func bi() -> Double { uni() * 2 - 1 }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * uni() }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

func hashSeed(_ s: String) -> UInt64 {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
    return h
}

func whiteNoise(_ n: Int, _ rng: inout RNG) -> [Double] {
    var a = [Double](repeating: 0, count: n)
    for i in 0..<n { a[i] = rng.bi() }
    return a
}

// MARK: - Stereo buffer

struct Stereo {
    var l: [Double]
    var r: [Double]
    init(_ n: Int) {
        l = [Double](repeating: 0, count: n)
        r = [Double](repeating: 0, count: n)
    }
    init(l: [Double], r: [Double]) { self.l = l; self.r = r }
    init(mono m: [Double]) { l = m; r = m }
    var count: Int { l.count }

    /// Adds a mono signal with equal-power panning (pan -1 left ... +1 right, centre = unity per side).
    mutating func mix(_ m: [Double], at off: Int = 0, pan: Double = 0, gain: Double = 1) {
        let a = (pan + 1) * Double.pi / 4
        let gl = cos(a) * 2.0.squareRoot() * gain
        let gr = sin(a) * 2.0.squareRoot() * gain
        for i in 0..<m.count {
            let j = i + off
            if j < 0 || j >= l.count { continue }
            l[j] += m[i] * gl
            r[j] += m[i] * gr
        }
    }
    mutating func add(_ o: Stereo, at off: Int = 0, gain: Double = 1) {
        for i in 0..<o.count {
            let j = i + off
            if j < 0 || j >= l.count { continue }
            l[j] += o.l[i] * gain
            r[j] += o.r[i] * gain
        }
    }
    func resized(_ n: Int) -> Stereo {
        var o = Stereo(n)
        let m = min(n, count)
        for i in 0..<m { o.l[i] = l[i]; o.r[i] = r[i] }
        return o
    }
    mutating func scale(_ g: Double) {
        for i in 0..<count { l[i] *= g; r[i] *= g }
    }
    func reversed() -> Stereo { Stereo(l: l.reversed(), r: r.reversed()) }
    func map(_ f: ([Double]) -> [Double]) -> Stereo { Stereo(l: f(l), r: f(r)) }
}

// MARK: - Filters

enum FMode { case lp, bp, hp }

/// Topology-preserving-transform state variable filter: stable under fast cutoff modulation.
/// The band-pass output has unity gain at the centre frequency.
struct SVF {
    var ic1 = 0.0
    var ic2 = 0.0
    @inline(__always)
    mutating func tick(_ x: Double, _ fc: Double, _ q: Double, _ mode: FMode) -> Double {
        let f = min(max(fc, 5.0), 0.45 * SR)
        let g = tan(Double.pi * f / SR)
        let k = 1.0 / q
        let a1 = 1.0 / (1.0 + g * (g + k))
        let a2 = g * a1
        let a3 = g * a2
        let v3 = x - ic2
        let v1 = a1 * ic1 + a2 * v3
        let v2 = ic2 + a2 * ic1 + a3 * v3
        ic1 = 2 * v1 - ic1
        ic2 = 2 * v2 - ic2
        switch mode {
        case .lp: return v2
        case .bp: return k * v1
        case .hp: return x - k * v1 - v2
        }
    }
}

func svf(_ x: [Double], _ mode: FMode, _ fc: (Int) -> Double, _ q: (Int) -> Double) -> [Double] {
    var f = SVF()
    var y = [Double](repeating: 0, count: x.count)
    for i in 0..<x.count { y[i] = f.tick(x[i], fc(i), q(i), mode) }
    return y
}

func svfC(_ x: [Double], _ mode: FMode, _ fc: Double, _ q: Double = 0.7071, order: Int = 1) -> [Double] {
    var y = x
    for _ in 0..<order {
        var f = SVF()
        for i in 0..<y.count { y[i] = f.tick(y[i], fc, q, mode) }
    }
    return y
}

func onePoleLP(_ x: [Double], _ fc: Double) -> [Double] {
    let a = exp(-TWO_PI * fc / SR)
    var y = [Double](repeating: 0, count: x.count)
    var s = 0.0
    for i in 0..<x.count { s = (1 - a) * x[i] + a * s; y[i] = s }
    return y
}

struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1 = 0.0, z2 = 0.0
    @inline(__always)
    mutating func tick(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

func kWeight(_ x: [Double]) -> [Double] {
    // ITU-R BS.1770 K-weighting at 48 kHz: shelving pre-filter, then the RLB high-pass.
    var s1 = Biquad(b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285,
                    a1: -1.69065929318241, a2: 0.73248077421585)
    var s2 = Biquad(b0: 1.0, b1: -2.0, b2: 1.0, a1: -1.99004745483398, a2: 0.99007225036621)
    var y = [Double](repeating: 0, count: x.count)
    for i in 0..<x.count { y[i] = s2.tick(s1.tick(x[i])) }
    return y
}

/// First-order DC blocker (about 8 Hz).
func dcBlock(_ x: [Double]) -> [Double] {
    let R = 1.0 - TWO_PI * 8.0 / SR
    var y = [Double](repeating: 0, count: x.count)
    var xp = 0.0, yp = 0.0
    for i in 0..<x.count {
        let v = x[i] - xp + R * yp
        xp = x[i]; yp = v; y[i] = v
    }
    return y
}

// MARK: - Oscillators, shaping, envelopes

@inline(__always) func polyBLEP(_ t: Double, _ dt: Double) -> Double {
    if t < dt { let x = t / dt; return x + x - x * x - 1 }
    if t > 1 - dt { let x = (t - 1) / dt; return x * x + x + x + 1 }
    return 0
}
@inline(__always) func sawBL(_ p: Double, _ dt: Double) -> Double { 2 * p - 1 - polyBLEP(p, dt) }
@inline(__always) func squareBL(_ p: Double, _ dt: Double, _ pw: Double = 0.5) -> Double {
    var v: Double = p < pw ? 1 : -1
    v += polyBLEP(p, dt)
    var q = p - pw
    if q < 0 { q += 1 }
    v -= polyBLEP(q, dt)
    return v
}
@inline(__always) func tri(_ p: Double) -> Double { 2 * abs(2 * p - 1) - 1 }
@inline(__always) func softSat(_ x: Double, _ drive: Double) -> Double { tanh(x * drive) }

func pan2(_ p: Double) -> (Double, Double) {
    let a = (p + 1) * Double.pi / 4
    return (cos(a) * 2.0.squareRoot(), sin(a) * 2.0.squareRoot())
}

/// Hann-shaped fade to silence between two times (used to let tails die away naturally).
func taper(_ s: inout Stereo, from: Double, to: Double) {
    let a = ns(from), b = min(ns(to), s.count)
    if b <= a { return }
    for i in a..<s.count {
        let g: Double = i >= b ? 0 : 0.5 * (1 + cos(Double.pi * Double(i - a) / Double(b - a)))
        s.l[i] *= g; s.r[i] *= g
    }
}

/// A buffer of white noise that is filtered circularly, so it tiles seamlessly with period `len`.
func loopNoise(_ len: Int, _ rng: inout RNG, _ f: ([Double]) -> [Double]) -> [Double] {
    let w = whiteNoise(len, &rng)
    let y = f(w + w + w)
    return Array(y[len..<(2 * len)])
}

// MARK: - Effects

/// Freeverb-shaped reverb (parallel damped combs into series all-passes) with the decay time set by
/// `rt60`. `wet` is the wet level relative to unity-RMS input; `dry` mixes the unprocessed signal.
func reverb(_ x: Stereo, rt60: Double, damp: Double = 0.35, wet: Double, dry: Double = 1.0,
            predelay: Double = 0) -> Stereo {
    let n = x.count
    let sc = SR / 44100.0
    let combBase = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
    let apBase = [556, 441, 341, 225]
    let spread = Int((23 * sc).rounded())
    var gs = [Double]()
    var energy = 0.0
    for b in combBase {
        let len = Int((Double(b) * sc).rounded())
        let g = pow(10.0, -3.0 * Double(len) / (rt60 * SR))
        gs.append(g)
        energy += 1.0 / (1.0 - g * g)
    }
    let norm = 1.0 / energy.squareRoot()
    let pre = ns(predelay)
    var mid = [Double](repeating: 0, count: n)
    for i in 0..<n { mid[i] = (x.l[i] + x.r[i]) * 0.5 }
    var out = Stereo(n)
    for ch in 0..<2 {
        let own = ch == 0 ? x.l : x.r
        var combBuf: [[Double]] = combBase.map {
            [Double](repeating: 0, count: Int((Double($0) * sc).rounded()) + (ch == 1 ? spread : 0))
        }
        var combIdx = [Int](repeating: 0, count: 8)
        var combLP = [Double](repeating: 0, count: 8)
        var apBuf: [[Double]] = apBase.map {
            [Double](repeating: 0, count: Int((Double($0) * sc).rounded()) + (ch == 1 ? spread : 0))
        }
        var apIdx = [Int](repeating: 0, count: 4)
        var res = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let j = i - pre
            let inp: Double = j >= 0 ? (0.4 * own[j] + 0.6 * mid[j]) : 0.0
            var acc = 0.0
            for c in 0..<8 {
                let idx = combIdx[c]
                let o = combBuf[c][idx]
                combLP[c] = o * (1 - damp) + combLP[c] * damp
                combBuf[c][idx] = inp + combLP[c] * gs[c]
                combIdx[c] = idx + 1 == combBuf[c].count ? 0 : idx + 1
                acc += o
            }
            var v = acc * norm
            for a in 0..<4 {
                let idx = apIdx[a]
                let bo = apBuf[a][idx]
                let y = bo - v
                apBuf[a][idx] = v + bo * 0.5
                apIdx[a] = idx + 1 == apBuf[a].count ? 0 : idx + 1
                v = y
            }
            res[i] = v
        }
        let src = ch == 0 ? x.l : x.r
        var o = [Double](repeating: 0, count: n)
        for i in 0..<n { o[i] = dry * src[i] + wet * res[i] }
        if ch == 0 { out.l = o } else { out.r = o }
    }
    return out
}

/// Feedback echo with a high/low-passed feedback path. Ping-pong swaps the channels each repeat.
func echo(_ x: Stereo, time: Double, feedback: Double, lp: Double = 4000, hp: Double = 150,
          mix: Double, pingPong: Bool = true) -> Stereo {
    let n = x.count
    let d = max(1, ns(time))
    var bufL = [Double](repeating: 0, count: d)
    var bufR = [Double](repeating: 0, count: d)
    var idx = 0
    var out = Stereo(n)
    let aLP = exp(-TWO_PI * lp / SR)
    let aHP = exp(-TWO_PI * hp / SR)
    var lpL = 0.0, lpR = 0.0, hpL = 0.0, hpR = 0.0
    for i in 0..<n {
        let eL = bufL[idx], eR = bufR[idx]
        let fL = pingPong ? eR : eL
        let fR = pingPong ? eL : eR
        lpL = (1 - aLP) * fL + aLP * lpL
        lpR = (1 - aLP) * fR + aLP * lpR
        hpL = (1 - aHP) * lpL + aHP * hpL
        hpR = (1 - aHP) * lpR + aHP * hpR
        let cL = lpL - hpL, cR = lpR - hpR
        bufL[idx] = x.l[i] + feedback * cL
        bufR[idx] = x.r[i] + feedback * cR
        idx += 1
        if idx == d { idx = 0 }
        out.l[i] = x.l[i] + mix * eL
        out.r[i] = x.r[i] + mix * eR
    }
    return out
}

// MARK: - Loudness, limiting, normalisation

func peakOf(_ s: Stereo) -> Double {
    var p = 0.0
    for i in 0..<s.count { p = max(p, abs(s.l[i]), abs(s.r[i])) }
    return p
}

/// Maximum 400 ms momentary loudness (K-weighted mean square, BS.1770 style, no gating), in LUFS.
func momentaryLUFS(_ s: Stereo) -> Double {
    let n = s.count
    let kl = kWeight(s.l), kr = kWeight(s.r)
    var cum = [Double](repeating: 0, count: n + 1)
    for i in 0..<n { cum[i + 1] = cum[i] + kl[i] * kl[i] + kr[i] * kr[i] }
    let w = 19_200, hop = 2_400
    var best = 0.0
    if n <= w {
        best = cum[n] / Double(w)
    } else {
        var st = 0
        while st + w <= n {
            best = max(best, (cum[st + w] - cum[st]) / Double(w))
            st += hop
        }
        best = max(best, (cum[n] - cum[n - w]) / Double(w))
    }
    return -0.691 + 10 * log10(max(best, 1e-12))
}

/// Memoryless soft ceiling: identity below `thr`, a tanh knee up to (but never reaching) `ceil`.
@inline(__always) func softCeil(_ x: Double, _ thr: Double, _ ceil: Double) -> Double {
    let a = abs(x)
    if a <= thr { return x }
    let y = thr + (ceil - thr) * tanh((a - thr) / (ceil - thr))
    return x < 0 ? -y : y
}

struct NormResult { var stereo: Stereo; var gainDb: Double; var overdriveDb: Double }

/// Finds the gain that brings the loudest 400 ms to `target` LUFS, with a soft ceiling just under
/// -1 dBFS. The gain is capped so the ceiling never works harder than about 8 dB.
func normalizeLoudness(_ s: Stereo, target: Double) -> NormResult {
    let ceil = dbToLin(-1.05)
    let thr = 0.5
    let pk = max(peakOf(s), 1e-9)
    func apply(_ g: Double) -> Stereo {
        var o = s
        for i in 0..<o.count {
            o.l[i] = softCeil(o.l[i] * g, thr, ceil)
            o.r[i] = softCeil(o.r[i] * g, thr, ceil)
        }
        return o
    }
    var lo = log(0.0005 / pk)
    var hi = log(ceil * 2.5 / pk)
    if momentaryLUFS(apply(exp(hi))) <= target {
        let g = exp(hi)
        return NormResult(stereo: apply(g), gainDb: linToDb(g), overdriveDb: linToDb(g * pk / ceil))
    }
    for _ in 0..<28 {
        let mid = 0.5 * (lo + hi)
        if momentaryLUFS(apply(exp(mid))) > target { hi = mid } else { lo = mid }
    }
    let g = exp(0.5 * (lo + hi))
    return NormResult(stereo: apply(g), gainDb: linToDb(g), overdriveDb: max(0, linToDb(g * pk / ceil)))
}

func applyFades(_ s: inout Stereo, seconds: Double) {
    let nf = ns(seconds)
    let n = s.count
    for i in 0..<min(nf, n) {
        let g = 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(nf))
        s.l[i] *= g; s.r[i] *= g
        let j = n - 1 - i
        s.l[j] *= g; s.r[j] *= g
    }
}

// MARK: - Loop handling for holdable sounds

/// Sample in [from, to) with a rising slope (on L+R) that is closest to zero in both channels. Only multiples of
/// 3 are considered, so index / 48000 is an exact decimal with at most 7 places and the loop points written to
/// catalog.json convert back to the very same sample however a reader rounds them.
func findLoopStart(_ s: Stereo, from: Int, to: Int) -> Int {
    var best = (from + 2) / 3 * 3
    var bestCost = Double.infinity
    var j = (max(from, 3) + 2) / 3 * 3
    while j < min(to, s.count - 1) {
        let rising = (s.l[j + 1] + s.r[j + 1]) > (s.l[j - 1] + s.r[j - 1])
        if rising {
            let cost = max(abs(s.l[j]), abs(s.r[j]))
            if cost < bestCost { bestCost = cost; best = j }
        }
        j += 3
    }
    return best
}

/// Bakes a seamless loop: the last `xf` samples before `le` fade into the samples just before `ls`, so the
/// wrap `x[le-1] -> x[ls]` is continuous; and the first `xf` samples after `le` fade from the loop start's
/// continuation into the original tail, so playing on past `le` (pad released) is continuous too.
func bakeLoop(_ s: inout Stereo, ls: Int, le: Int, xf: Int) {
    precondition(ls >= xf && le + xf <= s.count && le - ls > 2 * xf, "loop does not fit")
    let orig = s
    // Correlation of the material on either side of the seam decides the crossfade law.
    var ab = 0.0, aa = 0.0, bb = 0.0
    for i in 0..<xf {
        let a1 = orig.l[le - xf + i], b1 = orig.l[ls - xf + i]
        let a2 = orig.r[le - xf + i], b2 = orig.r[ls - xf + i]
        ab += a1 * b1 + a2 * b2; aa += a1 * a1 + a2 * a2; bb += b1 * b1 + b2 * b2
    }
    let rho = ab / max((aa * bb).squareRoot(), 1e-12)
    func weights(_ w: Double) -> (Double, Double) {
        if rho > 0.7 { return (1 - w, w) }
        return (cos(w * Double.pi / 2), sin(w * Double.pi / 2))
    }
    for i in 0..<xf {
        let w = Double(i) / Double(xf)
        let (ga, gb) = weights(w)
        let idx = le - xf + i
        s.l[idx] = ga * orig.l[idx] + gb * orig.l[ls - xf + i]
        s.r[idx] = ga * orig.r[idx] + gb * orig.r[ls - xf + i]
    }
    for j in 0..<xf {
        let v = Double(j) / Double(xf)
        let (ga, gb) = weights(v)
        s.l[le + j] = ga * orig.l[ls + j] + gb * orig.l[le + j]
        s.r[le + j] = ga * orig.r[ls + j] + gb * orig.r[le + j]
    }
}

// MARK: - WAV I/O

/// 16-bit PCM with TPDF dither (two uniform draws from a seeded generator, so the bytes stay reproducible).
func wavBytes(_ s: Stereo, dither rng: inout RNG) -> [UInt8] {
    let n = s.count
    let dataBytes = n * 4
    var b = [UInt8]()
    b.reserveCapacity(44 + dataBytes)
    func u32(_ v: UInt32) { for k in 0..<4 { b.append(UInt8((v >> (8 * UInt32(k))) & 0xFF)) } }
    func u16(_ v: UInt16) { b.append(UInt8(v & 0xFF)); b.append(UInt8(v >> 8)) }
    b.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + dataBytes))
    b.append(contentsOf: Array("WAVE".utf8))
    b.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(2); u32(UInt32(SRI)); u32(UInt32(SRI * 4)); u16(4); u16(16)
    b.append(contentsOf: Array("data".utf8)); u32(UInt32(dataBytes))
    func put(_ x: Double) {
        let tpdf = rng.uni() - rng.uni()   // triangular, +-1 LSB
        let v = Int16(max(-32_768, min(32_767, (x * 32_767.0 + tpdf).rounded())))
        let u = UInt16(bitPattern: v)
        b.append(UInt8(u & 0xFF)); b.append(UInt8(u >> 8))
    }
    for i in 0..<n { put(s.l[i]); put(s.r[i]) }
    return b
}

struct WavFile { var stereo: Stereo; var rate: Int; var channels: Int; var bits: Int }

func readWav(_ path: String) -> WavFile? {
    guard let d = FileManager.default.contents(atPath: path) else { return nil }
    let b = [UInt8](d)
    func u32(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
    func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
    guard b.count > 44, String(decoding: b[0..<4], as: UTF8.self) == "RIFF" else { return nil }
    var pos = 12
    var rate = 0, ch = 0, bits = 0
    while pos + 8 <= b.count {
        let id = String(decoding: b[pos..<(pos + 4)], as: UTF8.self)
        let size = u32(pos + 4)
        if id == "fmt " {
            ch = u16(pos + 10); rate = u32(pos + 12); bits = u16(pos + 22)
        } else if id == "data" {
            guard ch == 2, bits == 16 else { return nil }
            let n = size / 4
            var st = Stereo(n)
            var o = pos + 8
            for i in 0..<n {
                st.l[i] = Double(Int16(bitPattern: UInt16(b[o]) | UInt16(b[o + 1]) << 8)) / 32_767.0
                st.r[i] = Double(Int16(bitPattern: UInt16(b[o + 2]) | UInt16(b[o + 3]) << 8)) / 32_767.0
                o += 4
            }
            return WavFile(stereo: st, rate: rate, channels: ch, bits: bits)
        }
        pos += 8 + size + (size & 1)
    }
    return nil
}

// MARK: - Sound specs

struct SoundSpec {
    let id: String
    let name: String
    let category: String
    let duration: Double
    var holdable = false
    var loopTarget = 0.0     // seconds: start of the window searched for a zero crossing
    var loopSearch = 0.05    // seconds: width of that window
    var loopLen = 0          // samples: loopEnd - loopStart
    let render: (inout RNG) -> Stereo
}

// MARK: - Sound: horns

/// Dancehall air horn engine: detuned saw/square voices around two pitches, onset pitch dip, nasal
/// formants, saturation. Everything in the steady part is periodic with `loopLen` samples (voice
/// pitches sit on a 1/loopLen grid, modulations use whole cycles per loop), so a held horn loops cleanly.
func hornEngine(n: Int, gates: [(Double, Double)], loopLen: Int, rng: inout RNG) -> Stereo {
    let Lsec = Double(loopLen) / SR
    func q(_ f: Double) -> Double { (f * Lsec).rounded() / Lsec }
    let table: [(f: Double, shape: Int, pan: Double, g: Double)] = [
        (q(210.0), 0, 0.0, 0.30),
        (q(412.5), 0, -0.65, 0.90), (q(420.0), 1, -0.10, 0.50), (q(427.5), 0, 0.50, 0.90),
        (q(498.75), 0, 0.65, 0.80), (q(505.0), 1, 0.10, 0.45), (q(511.25), 0, -0.50, 0.80),
    ]
    let pans = table.map { pan2($0.pan) }
    var ph = table.map { _ in rng.uni() }
    let jp = (0..<3).map { _ in rng.uni() * TWO_PI }
    let rp = (0..<2).map { _ in rng.uni() * TWO_PI }
    var rawL = [Double](repeating: 0, count: n)
    var rawR = [Double](repeating: 0, count: n)
    var env = [Double](repeating: 0, count: n)
    var e = 0.0
    let ca = 1 - exp(-1 / (0.006 * SR))
    let cr = 1 - exp(-1 / (0.045 * SR))
    var chiffEnv = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / SR
        var gate = 0.0
        var lastStart = -10.0
        for g in gates where t >= g.0 {
            lastStart = g.0
            if t < g.1 { gate = 1 }
        }
        e += (gate - e) * (gate > e ? ca : cr)
        let dt = t - lastStart
        let dip = 0.045 * exp(-dt / 0.03)
        let tl = Double(i % loopLen) / Double(loopLen)
        let jit = 1 + 0.0020 * sin(TWO_PI * 7 * tl + jp[0]) + 0.0015 * sin(TWO_PI * 11 * tl + jp[1])
            + 0.0010 * sin(TWO_PI * 19 * tl + jp[2])
        let ripple = 1 + 0.030 * sin(TWO_PI * 5 * tl + rp[0]) + 0.020 * sin(TWO_PI * 13 * tl + rp[1])
        env[i] = e * (1 + 0.28 * exp(-dt / 0.04)) * ripple
        chiffEnv[i] = exp(-dt / 0.012) * (dt >= 0 ? 1 : 0)
        var sl = 0.0, sr = 0.0
        for v in 0..<table.count {
            let f = table[v].f * (1 - dip) * jit
            let dtp = min(f / SR, 0.45)
            ph[v] += f / SR
            ph[v] -= floor(ph[v])
            let s = table[v].shape == 0 ? sawBL(ph[v], dtp) : squareBL(ph[v], dtp)
            sl += s * pans[v].0 * table[v].g
            sr += s * pans[v].1 * table[v].g
        }
        rawL[i] = sl * 0.22
        rawR[i] = sr * 0.22
    }
    // Breath/rasp: loop-periodic noise through a 2.4 kHz band, plus an onset chiff.
    let breath = loopNoise(loopLen, &rng) { svfC($0, .bp, 2400, 1.1) }
    let breath2 = loopNoise(loopLen, &rng) { svfC($0, .bp, 2400, 1.1) }
    let chiffN = svfC(whiteNoise(n, &rng), .bp, 1800, 0.9)
    var out = Stereo(n)
    for ch in 0..<2 {
        var x = ch == 0 ? rawL : rawR
        for i in 0..<n { x[i] = tanh(2.4 * x[i]) }
        // Nasal formants: parallel band-passes around 1.25 and 2.3 kHz.
        let f1 = svfC(x, .bp, 1250, 1.6)
        let f2 = svfC(x, .bp, 2300, 2.2)
        var y = [Double](repeating: 0, count: n)
        let bn = ch == 0 ? breath : breath2
        for i in 0..<n {
            let v = x[i] + 1.5 * f1[i] + 1.1 * f2[i]
            y[i] = v * env[i] + (bn[i % loopLen] * 0.55 * env[i] + chiffN[i] * 0.9 * chiffEnv[i]) * 0.35
        }
        for i in 0..<n { y[i] = tanh(1.25 * y[i]) }
        y = svfC(y, .lp, 7000, 0.7071, order: 2)
        y = svfC(y, .hp, 160, 0.7071)
        if ch == 0 { out.l = y } else { out.r = y }
    }
    return reverb(out, rt60: 0.30, damp: 0.5, wet: 0.14, dry: 1.0)
}

func renderHornClassic(_ rng: inout RNG) -> Stereo {
    var s = hornEngine(n: ns(1.6), gates: [(0.0, 1.32)], loopLen: 38_400, rng: &rng)
    taper(&s, from: 1.47, to: 1.6)
    return s
}

func renderHornTriple(_ rng: inout RNG) -> Stereo {
    var s = hornEngine(n: ns(1.7), gates: [(0.0, 0.20), (0.30, 0.50), (0.62, 1.12)], loopLen: 38_400, rng: &rng)
    taper(&s, from: 1.5, to: 1.7)
    return s
}

// MARK: - Sound: sirens

/// Integer-cycle correction so a pitch trajectory that repeats every `period` samples also repeats in phase.
func periodicScale(period: Int, _ freq: (Int) -> Double) -> Double {
    var c = 0.0
    for i in 0..<period { c += freq(i) / SR }
    return c.rounded() / c
}

func renderSirenDub(_ rng: inout RNG) -> Stereo {
    let n = ns(3.0)
    let np = ns(0.5)
    func shape(_ i: Int) -> Double {
        let p = Double(i % np) / Double(np)
        return 330.0 * pow(2.0, 2.2 * pow(1 - p, 1.4))
    }
    let scale = periodicScale(period: np) { shape($0) }
    // Two renders of the same siren: "natural" (starts from silence, so the echo builds up) and "steady"
    // (a pre-rolled copy whose echo is already in its periodic steady state). The file crossfades from
    // natural to steady early on, so the loop region is exactly periodic and loops without a bump.
    let pre = ns(3.0)
    func render(preroll: Bool) -> Stereo {
        let m = preroll ? n + pre : n
        var ph = 0.0
        var e = preroll ? 1.0 : 0.0
        let ca = 1 - exp(-1 / (0.003 * SR)), cr = 1 - exp(-1 / (0.04 * SR))
        var y = [Double](repeating: 0, count: m)
        let off = preroll ? pre : 0
        for i in 0..<m {
            let t = Double(i - off) / SR
            let gate: Double = t < 2.25 ? 1 : 0
            e += (gate - e) * (gate > e ? ca : cr)
            ph += scale * shape(i) / SR
            ph -= floor(ph)
            let s = 0.7 * sin(TWO_PI * ph) + 0.45 * tri(ph) + 0.12 * sin(3 * TWO_PI * ph)
            y[i] = tanh(1.6 * s) * e * 0.8
        }
        y = svfC(y, .lp, 5500)
        y = svfC(y, .hp, 120)
        let ec = echo(Stereo(mono: y), time: 0.375, feedback: 0.46, lp: 2600, hp: 220, mix: 0.75, pingPong: true)
        return preroll ? Stereo(l: Array(ec.l[pre...]), r: Array(ec.r[pre...])) : ec
    }
    let natural = render(preroll: false)
    let steady = render(preroll: true)
    var s = Stereo(n)
    for i in 0..<n {
        let w = smoothstep(0.55, 0.75, Double(i) / SR)
        s.l[i] = (1 - w) * natural.l[i] + w * steady.l[i]
        s.r[i] = (1 - w) * natural.r[i] + w * steady.r[i]
    }
    s = reverb(s, rt60: 0.7, damp: 0.5, wet: 0.10, dry: 1.0)
    taper(&s, from: 2.25, to: 3.0)
    return s
}

func renderSirenPolice(_ rng: inout RNG) -> Stereo {
    let n = ns(3.0)
    let np = ns(1.5)
    func shape(_ i: Int) -> Double {
        let p = Double(i % np) / Double(np)
        return 600.0 + 700.0 * (0.5 - 0.5 * cos(TWO_PI * p))
    }
    let scale = periodicScale(period: np) { shape($0) }
    var ph = 0.0
    var e = 0.0
    let ca = 1 - exp(-1 / (0.012 * SR)), cr = 1 - exp(-1 / (0.08 * SR))
    var y = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / SR
        let gate: Double = t < 2.35 ? 1 : 0
        e += (gate - e) * (gate > e ? ca : cr)
        let f = scale * shape(i)
        ph += f / SR
        ph -= floor(ph)
        let dt = min(f / SR, 0.45)
        let s = 0.55 * sawBL(ph, dt) + 0.5 * squareBL(ph, dt, 0.5) + 0.25 * sin(TWO_PI * ph)
        y[i] = tanh(1.4 * s) * e * 0.8
    }
    y = svfC(y, .lp, 3600, 0.8, order: 2)
    y = svfC(y, .hp, 300)
    var s = reverb(Stereo(mono: y), rt60: 0.55, damp: 0.5, wet: 0.14, dry: 1.0)
    taper(&s, from: 2.5, to: 3.0)
    return s
}

// MARK: - Sound: risers, downlifter, whoosh

func renderRiserWhite(_ rng: inout RNG) -> Stereo {
    let n = ns(4.0)
    var out = Stereo(n)
    for ch in 0..<2 {
        let noise = whiteNoise(n, &rng)
        var hp = SVF(), bp = SVF()
        var lfo = 0.0
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let u = Double(i) / Double(n)
            let fc = 180.0 * pow(70.0, pow(u, 1.15))
            let q = 0.8 + 1.4 * u
            let h = hp.tick(noise[i], fc, q, .hp)
            let b = bp.tick(noise[i], fc * 1.5, 1.2, .bp)
            lfo += (3.0 + 13.0 * u * u) / SR
            let pulse = 1.0 - 0.22 * (0.5 + 0.5 * sin(TWO_PI * lfo + Double(ch) * 0.8))
            let level = 0.035 + 0.965 * pow(u, 1.9)
            y[i] = (h + 0.35 * b) * level * pulse
        }
        if ch == 0 { out.l = y } else { out.r = y }
    }
    return out
}

func renderRiserTonal(_ rng: inout RNG) -> Stereo {
    let n = ns(4.0)
    let voices = 7
    let det: [Double] = [-1, -0.62, -0.28, 0, 0.3, 0.64, 1.0]
    var ph = (0..<(voices * 2)).map { _ in rng.uni() }
    var rawL = [Double](repeating: 0, count: n)
    var rawR = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let u = Double(i) / Double(n)
        let base = 130.81 * pow(2.0, 2.0 * pow(u, 1.2))
        let spread = 0.002 + 0.012 * u
        var sl = 0.0, sr = 0.0
        for v in 0..<voices {
            for layer in 0..<2 {
                let k = v + layer * voices
                let mult = layer == 0 ? 1.0 : 1.5
                let g = layer == 0 ? 1.0 : 0.5
                let f = base * mult * (1 + det[v] * spread)
                ph[k] += f / SR
                ph[k] -= floor(ph[k])
                let s = sawBL(ph[k], min(f / SR, 0.45)) * g
                let pan = det[v] * 0.8 * (layer == 0 ? 1.0 : -1.0)
                sl += s * (0.5 - 0.5 * pan)
                sr += s * (0.5 + 0.5 * pan)
            }
        }
        rawL[i] = sl
        rawR[i] = sr
    }
    var out = Stereo(n)
    for ch in 0..<2 {
        let x = ch == 0 ? rawL : rawR
        let noise = svfC(whiteNoise(n, &rng), .hp, 2500)
        var lp = SVF()
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let u = Double(i) / Double(n)
            let cutoff = 500.0 * pow(18.0, pow(u, 1.1))
            let level = 0.10 + 0.90 * pow(u, 1.5)
            let s = tanh(0.35 * x[i])
            y[i] = (lp.tick(s, cutoff, 1.1, .lp) + 0.10 * noise[i] * u * u) * level
        }
        if ch == 0 { out.l = y } else { out.r = y }
    }
    return reverb(out, rt60: 0.7, damp: 0.5, wet: 0.08, dry: 1.0)
}

func renderDownlifter(_ rng: inout RNG) -> Stereo {
    // A riser rendered forwards (noise sweep plus a climbing saw), then reversed.
    let n = ns(2.5)
    var out = Stereo(n)
    var ph = rng.uni()
    var tone = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let u = Double(i) / Double(n)
        let f = 110.0 * pow(9.0, pow(u, 1.1))
        ph += f / SR
        ph -= floor(ph)
        tone[i] = sawBL(ph, min(f / SR, 0.45))
    }
    for ch in 0..<2 {
        let noise = whiteNoise(n, &rng)
        var hp = SVF(), lp = SVF(), bp = SVF()
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let u = Double(i) / Double(n)
            let fc = 220.0 * pow(40.0, pow(u, 1.1))
            let h = hp.tick(noise[i], fc, 1.0 + u, .hp)
            let b = bp.tick(noise[i], fc * 1.4, 1.4, .bp)
            let t = lp.tick(tone[i], 600.0 * pow(10.0, u), 1.0, .lp)
            let level = 0.04 + 0.96 * pow(u, 1.7)
            y[i] = (h + 0.5 * b + 0.45 * tanh(t)) * level
        }
        if ch == 0 { out.l = y } else { out.r = y }
    }
    var s = out.reversed()
    s = reverb(s, rt60: 0.5, damp: 0.5, wet: 0.07, dry: 1.0)
    return s
}

func renderSweepUp(_ rng: inout RNG) -> Stereo {
    let n = ns(1.0)
    var out = Stereo(n)
    var tph = 0.0
    var tone = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let u = Double(i) / Double(n)
        tph += 350.0 * pow(7.0, u) / SR
        tph -= floor(tph)
        tone[i] = sin(TWO_PI * tph)
    }
    for ch in 0..<2 {
        let noise = whiteNoise(n, &rng)
        var bp = SVF(), bp2 = SVF()
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let u = Double(i) / Double(n)
            let fc = 260.0 * pow(26.0, pow(u, 1.05))
            let env = pow(u, 1.4) * (1 - smoothstep(0.82, 1.0, u))
            let a = bp.tick(noise[i], fc, 1.6 - 0.6 * u, .bp)
            let b = bp2.tick(noise[i], fc * 2.1, 2.0, .bp)
            y[i] = (a * 2.2 + b * 0.9 + 0.12 * tone[i]) * env
        }
        if ch == 0 { out.l = y } else { out.r = y }
    }
    return reverb(out, rt60: 0.4, damp: 0.5, wet: 0.08, dry: 1.0)
}

// MARK: - Sound: impacts

func renderImpactBoom(_ rng: inout RNG) -> Stereo {
    let n = ns(2.5)
    var sub = [Double](repeating: 0, count: n)
    var body = [Double](repeating: 0, count: n)
    var ph = 0.0, ph2 = 0.0
    for i in 0..<n {
        let t = Double(i) / SR
        let f = 35.0 + 45.0 * exp(-t / 0.25)
        ph += f / SR; ph -= floor(ph)
        let att = 1 - exp(-t / 0.004)
        sub[i] = sin(TWO_PI * ph) * att * exp(-t / 0.62)
        let f2 = 62.0 + 70.0 * exp(-t / 0.05)
        ph2 += f2 / SR; ph2 -= floor(ph2)
        body[i] = sin(TWO_PI * ph2) * att * exp(-t / 0.16)
    }
    // Saturated copy of the sub adds 2nd/3rd harmonics so the boom reads on small speakers.
    var dry = [Double](repeating: 0, count: n)
    for i in 0..<n { dry[i] = 0.9 * sub[i] + 0.45 * tanh(3.0 * sub[i]) + 0.8 * body[i] }
    let crackN = svfC(svfC(whiteNoise(n, &rng), .hp, 700), .lp, 9000)
    let rumbleN = svfC(whiteNoise(n, &rng), .lp, 350, 0.7071, order: 2)
    var wetIn = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / SR
        let crack = crackN[i] * exp(-t / 0.022) * (1 - exp(-t / 0.0004))
        wetIn[i] = crack * 1.6 + rumbleN[i] * exp(-t / 0.35) * 3.5 + body[i] * 0.4
    }
    let wet = reverb(Stereo(mono: wetIn), rt60: 2.3, damp: 0.55, wet: 1.2, dry: 0.0, predelay: 0.012)
    var out = Stereo(mono: dry)
    out.add(Stereo(mono: wetIn), gain: 0.6)
    out.add(wet, gain: 1.0)
    taper(&out, from: 1.7, to: 2.5)
    return out
}

func renderImpactSub(_ rng: inout RNG) -> Stereo {
    let n = ns(2.0)
    var y = [Double](repeating: 0, count: n)
    var ph = 0.0
    let click = svfC(whiteNoise(n, &rng), .bp, 1500, 1.0)
    for i in 0..<n {
        let t = Double(i) / SR
        let f = (38.0 + 95.0 * exp(-t / 0.06)) * (1 - 0.14 * t / 2.0)
        ph += f / SR; ph -= floor(ph)
        let env = (1 - exp(-t / 0.002)) * exp(-t / 0.6)
        let s = sin(TWO_PI * ph)
        y[i] = (0.75 * s + 0.6 * tanh(2.6 * s)) * env + click[i] * exp(-t / 0.003) * 0.35
    }
    y = svfC(y, .lp, 3500)
    var s = Stereo(mono: y)
    taper(&s, from: 1.5, to: 2.0)
    return s
}

// MARK: - Sound: rewind and vinyl stop

/// A short loop of "music" (pad, plucks, kick, hats) for the tape head to scrub through.
func rewindSource(_ rng: inout RNG) -> [Double] {
    let n = ns(3.6)
    var y = [Double](repeating: 0, count: n)
    let beat = 60.0 / 124.0
    // Pad
    var pad = [Double](repeating: 0, count: n)
    for (k, f) in [110.0, 130.81, 164.81, 220.0].enumerated() {
        var p1 = Double(k) * 0.21, p2 = Double(k) * 0.37
        for i in 0..<n {
            p1 += f * 1.003 / SR; p1 -= floor(p1)
            p2 += f * 0.997 / SR; p2 -= floor(p2)
            pad[i] += (sawBL(p1, f / SR) + sawBL(p2, f / SR)) * 0.12
        }
    }
    pad = svfC(pad, .lp, 1400, 0.9)
    for i in 0..<n { y[i] += pad[i] }
    // Plucks on 8ths
    let notes: [Double] = [220.0, 261.63, 329.63, 392.0, 329.63, 261.63, 196.0, 261.63]
    var step = 0
    var t0 = 0.0
    while t0 < 3.4 {
        let f = notes[step % notes.count]
        let o = ns(t0)
        var ph = 0.0
        let len = ns(0.3)
        var pl = [Double](repeating: 0, count: len)
        for i in 0..<len {
            let t = Double(i) / SR
            ph += f / SR; ph -= floor(ph)
            pl[i] = sawBL(ph, f / SR) * exp(-t / 0.11) * 0.5
        }
        pl = svfC(pl, .lp, 2600)
        for i in 0..<len where o + i < n { y[o + i] += pl[i] }
        step += 1
        t0 += beat / 2
    }
    // Kick on beats, hats on offbeats
    var bt = 0.0
    while bt < 3.5 {
        let o = ns(bt)
        var ph = 0.0
        for i in 0..<ns(0.25) where o + i < n {
            let t = Double(i) / SR
            ph += (45.0 + 110.0 * exp(-t / 0.035)) / SR; ph -= floor(ph)
            y[o + i] += sin(TWO_PI * ph) * exp(-t / 0.15) * 0.9
        }
        let oh = ns(bt + beat / 2)
        let hat = svfC(whiteNoise(ns(0.08), &rng), .hp, 6500)
        for i in 0..<hat.count where oh + i < n { y[oh + i] += hat[i] * exp(-Double(i) / SR / 0.025) * 0.35 }
        bt += beat
    }
    return y
}

func renderRewindTape(_ rng: inout RNG) -> Stereo {
    let n = ns(1.5)
    let src = rewindSource(&rng)
    func read(_ pos: Double, _ step: Double) -> Double {
        let m = max(1, Int(ceil(abs(step))))
        var acc = 0.0
        for k in 0..<m {
            let p = pos + Double(k) / Double(m) * step
            let i0 = Int(floor(p))
            if i0 < 0 || i0 + 1 >= src.count { continue }
            let fr = p - Double(i0)
            acc += src[i0] * (1 - fr) + src[i0 + 1] * fr
        }
        return acc / Double(m)
    }
    var out = Stereo(n)
    for ch in 0..<2 {
        var pos = Double(src.count - 1 - ns(0.3))
        var lp = SVF(), nb = SVF()
        let noise = whiteNoise(n, &rng)
        var sq = 0.0
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / SR
            let flutter = 1 + 0.03 * sin(TWO_PI * 9.0 * t + Double(ch) * 1.7)
                + 0.012 * sin(TWO_PI * 23.7 * t + 0.6 + Double(ch))
            let rate = (0.5 + 5.2 * exp(-t / 0.28)) * flutter
            let step = -rate
            let rd = read(pos, step)
            pos += step
            let fc = 700.0 + 9000.0 * exp(-t / 0.35)
            let a = lp.tick(rd, fc, 1.2, .lp)
            let nz = nb.tick(noise[i], 400.0 + 5000.0 * exp(-t / 0.4), 1.5, .bp)
            sq += (300.0 + 3700.0 * exp(-t / 0.3)) * flutter / SR
            let squeal = sin(TWO_PI * sq) * 0.09
            let env = (1 - exp(-t / 0.004))
            y[i] = (tanh(1.2 * a) * 1.1 + nz * 1.8 * exp(-t / 0.5) + squeal * exp(-t / 0.6)) * env
        }
        if ch == 0 { out.l = y } else { out.r = y }
    }
    var s = reverb(out, rt60: 0.6, damp: 0.5, wet: 0.10, dry: 1.0)
    taper(&s, from: 1.05, to: 1.5)
    return s
}

func renderVinylStop(_ rng: inout RNG) -> Stereo {
    let n = ns(1.5)
    let T = 1.40
    func speed(_ t: Double) -> Double {
        if t < 0.05 { return 1 }
        return pow(max(0, 1 - (t - 0.05) / (T - 0.05)), 1.25)
    }
    let notes: [(f: Double, pan: Double)] = [
        (110.0, 0.0), (164.81, -0.3), (196.0, 0.3), (261.63, -0.5), (329.63, 0.5), (493.88, 0.0),
    ]
    var out = Stereo(n)
    for (k, nt) in notes.enumerated() {
        var p = [Double](repeating: 0, count: 3)
        for j in 0..<3 { p[j] = rng.uni() }
        let dets = [0.9985, 1.0, 1.0015]
        var m = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let sp = speed(Double(i) / SR)
            var acc = 0.0
            for j in 0..<3 {
                let f = nt.f * dets[j] * sp
                p[j] += f / SR; p[j] -= floor(p[j])
                acc += sawBL(p[j], max(min(f / SR, 0.45), 1e-5))
            }
            m[i] = acc * (k == 0 ? 0.28 : 0.16)
        }
        out.mix(m, pan: nt.pan)
    }
    // Speed-tracking low-pass, motor rumble and crackle.
    let crackleSeed = whiteNoise(n, &rng)
    var crack = [Double](repeating: 0, count: n)
    var rum = 0.0
    for ch in 0..<2 {
        var lp = SVF()
        var y = ch == 0 ? out.l : out.r
        for i in 0..<n {
            let t = Double(i) / SR
            let sp = speed(t)
            let v = lp.tick(y[i], 350.0 + 4200.0 * sp, 0.9, .lp)
            y[i] = tanh(1.3 * v) * pow(sp, 0.45) * (1 - exp(-t / 0.002))
        }
        if ch == 0 { out.l = y } else { out.r = y }
    }
    for i in 0..<n {
        let t = Double(i) / SR
        let sp = speed(t)
        rum += 41.5 * sp / SR; rum -= floor(rum)
        let imp = abs(crackleSeed[i]) > 0.9985 ? crackleSeed[i] : 0.0
        crack[i] = imp * 6.0 * sp
        let r = sin(TWO_PI * rum) * 0.10 * sp
        out.l[i] += r + crack[i] * 0.12
        out.r[i] += r + crack[i] * 0.10
    }
    return reverb(out, rt60: 0.35, damp: 0.5, wet: 0.06, dry: 1.0)
}

// MARK: - Sound: lasers

func laserShot(dur: Double, f0: Double, f1: Double, tauF: Double, ratio: Double, idx0: Double, tauIdx: Double,
               tauA: Double, sawAmt: Double) -> [Double] {
    let n = ns(dur)
    var y = [Double](repeating: 0, count: n)
    var pc = 0.0, pm = 0.0, ps = 0.0
    for i in 0..<n {
        let t = Double(i) / SR
        let f = f1 + (f0 - f1) * exp(-t / tauF)
        pc += f / SR; pc -= floor(pc)
        pm += f * ratio / SR; pm -= floor(pm)
        ps += f * 0.5 / SR; ps -= floor(ps)
        let idx = idx0 * exp(-t / tauIdx)
        let fm = sin(TWO_PI * pc + idx * sin(TWO_PI * pm))
        let sw = sawBL(ps, min(f * 0.5 / SR, 0.45))
        let env = (1 - exp(-t / 0.0008)) * exp(-t / tauA)
        y[i] = (fm + sawAmt * sw) * env
    }
    return svfC(y, .lp, 7500)
}

func renderLaserZap(_ rng: inout RNG) -> Stereo {
    let n = ns(0.5)
    let y = laserShot(dur: 0.5, f0: 5200, f1: 180, tauF: 0.06, ratio: 1.5, idx0: 5.0, tauIdx: 0.05,
                      tauA: 0.11, sawAmt: 0.3)
    var s = echo(Stereo(mono: y).resized(n), time: 0.07, feedback: 0.3, lp: 4000, hp: 300, mix: 0.45)
    s = reverb(s, rt60: 0.3, damp: 0.5, wet: 0.08, dry: 1.0)
    taper(&s, from: 0.3, to: 0.5)
    return s
}

func renderLaserPew(_ rng: inout RNG) -> Stereo {
    let n = ns(0.6)
    let a = laserShot(dur: 0.22, f0: 3400, f1: 520, tauF: 0.075, ratio: 2.0, idx0: 1.4, tauIdx: 0.04,
                      tauA: 0.05, sawAmt: 0.12)
    let b = laserShot(dur: 0.22, f0: 3100, f1: 470, tauF: 0.07, ratio: 2.0, idx0: 1.2, tauIdx: 0.04,
                      tauA: 0.05, sawAmt: 0.12)
    var m = Stereo(n)
    m.mix(a, at: 0, pan: -0.2, gain: 1.0)
    m.mix(b, at: ns(0.19), pan: 0.2, gain: 0.8)
    var s = echo(m, time: 0.09, feedback: 0.28, lp: 4500, hp: 300, mix: 0.4)
    s = reverb(s, rt60: 0.3, damp: 0.5, wet: 0.08, dry: 1.0)
    taper(&s, from: 0.38, to: 0.6)
    return s
}

// MARK: - Sound: whistles

/// A pea whistle: sine core with trill (frequency and amplitude chopped by the pea), vibrato, harmonics and
/// breath noise. With `loopLen` set, trill/vibrato use whole cycles per loop and the breath tiles seamlessly.
func whistleEngine(n: Int, gates: [(Double, Double)], f0: Double, trillHz: Double, trillDepth: Double,
                   vibHz: Double, vibDepth: Double, breath: Double, overshoot: Double, loopLen: Int?,
                   rng: inout RNG) -> [Double] {
    var bn: [Double]
    if let L = loopLen {
        let tile = loopNoise(L, &rng) { svfC($0, .bp, 3300, 3.0, order: 2) }
        bn = [Double](repeating: 0, count: n)
        for i in 0..<n { bn[i] = tile[i % L] }
    } else {
        bn = svfC(whiteNoise(n, &rng), .bp, 3300, 3.0, order: 2)
    }
    let chiff = svfC(whiteNoise(n, &rng), .bp, 3800, 1.5)
    var ph = 0.0
    var e = 0.0
    let ca = 1 - exp(-1 / (0.012 * SR)), cr = 1 - exp(-1 / (0.025 * SR))
    var y = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / SR
        var gate = 0.0
        var lastStart = -10.0
        for g in gates where t >= g.0 {
            lastStart = g.0
            if t < g.1 { gate = 1 }
        }
        e += (gate - e) * (gate > e ? ca : cr)
        let dt = t - lastStart
        let tw = sin(TWO_PI * trillHz * t)
        let f = f0 * (1 + overshoot * exp(-dt / 0.04) + trillDepth * tw + vibDepth * sin(TWO_PI * vibHz * t))
        ph += f / SR; ph -= floor(ph)
        let am = 0.72 + 0.28 * (0.5 + 0.5 * sin(TWO_PI * trillHz * t + 0.9))
        let tone = sin(TWO_PI * ph) + 0.2 * sin(2 * TWO_PI * ph) + 0.07 * sin(3 * TWO_PI * ph)
        y[i] = tone * am * e * 0.6 + bn[i] * breath * (0.5 + 0.5 * am) * e
            + chiff[i] * 0.35 * exp(-dt / 0.02) * (dt >= 0 ? 1 : 0)
    }
    return y
}

func renderWhistleParty(_ rng: inout RNG) -> Stereo {
    let n = ns(1.5)
    let y = whistleEngine(n: n, gates: [(0.0, 1.38)], f0: 2800, trillHz: 31.25, trillDepth: 0.022,
                          vibHz: 6.25, vibDepth: 0.008, breath: 0.35, overshoot: 0.05, loopLen: 38_400, rng: &rng)
    var s = reverb(Stereo(mono: svfC(y, .hp, 500)), rt60: 0.35, damp: 0.5, wet: 0.16, dry: 1.0)
    taper(&s, from: 1.42, to: 1.5)
    return s
}

func renderWhistleReferee(_ rng: inout RNG) -> Stereo {
    let n = ns(1.3)
    let y = whistleEngine(n: n, gates: [(0.02, 0.24), (0.40, 0.98)], f0: 3250, trillHz: 41.0, trillDepth: 0.03,
                          vibHz: 7.0, vibDepth: 0.004, breath: 0.4, overshoot: 0.07, loopLen: nil, rng: &rng)
    var s = Stereo(mono: svfC(y, .hp, 600))
    s = echo(s, time: 0.16, feedback: 0.25, lp: 4500, hp: 400, mix: 0.30)
    s = reverb(s, rt60: 0.7, damp: 0.45, wet: 0.14, dry: 1.0)
    taper(&s, from: 1.1, to: 1.3)
    return s
}

// MARK: - Sound: percussion

func snareHit(vel: Double, toneHz: Double, rng: inout RNG) -> [Double] {
    let len = ns(0.28)
    let nz = svfC(svfC(whiteNoise(len, &rng), .hp, 1300), .bp, 4200, 0.7)
    let nz2 = svfC(whiteNoise(len, &rng), .hp, 6500)
    var ph = 0.0, ph2 = 0.0
    var y = [Double](repeating: 0, count: len)
    for i in 0..<len {
        let t = Double(i) / SR
        let f = toneHz * (1 + 0.6 * exp(-t / 0.012))
        ph += f / SR; ph -= floor(ph)
        ph2 += toneHz * 1.78 / SR; ph2 -= floor(ph2)
        let tone = sin(TWO_PI * ph) * exp(-t / 0.055) + 0.4 * sin(TWO_PI * ph2) * exp(-t / 0.035)
        let att = 1 - exp(-t / 0.0005)
        let noise = nz[i] * 2.0 * exp(-t / 0.085) + nz2[i] * 0.5 * exp(-t / 0.03)
        y[i] = tanh(1.5 * (0.55 * tone + 0.8 * noise) * att) * vel
    }
    return y
}

func renderSnareRoll(_ rng: inout RNG) -> Stereo {
    let n = ns(4.0)
    var s = Stereo(n)
    var t = 0.0
    var k = 0
    while t < 3.92 {
        let u = t / 4.0
        let vel = (0.38 + 0.62 * pow(u, 1.4)) * (0.92 + 0.16 * rng.uni())
        let hit = snareHit(vel: vel, toneHz: 185.0 * (1 + 0.3 * u), rng: &rng)
        s.mix(hit, at: ns(t), pan: (k % 2 == 0 ? -0.12 : 0.12), gain: 1.0)
        let interval = 0.20 * pow(0.022 / 0.20, t / 3.9)
        t += interval
        k += 1
    }
    var o = reverb(s, rt60: 0.5, damp: 0.5, wet: 0.12, dry: 1.0)
    taper(&o, from: 3.85, to: 4.0)
    return o
}

func clapLayer(n: Int, center: Double, q: Double, offsets: [Double], tailTau: Double, rng: inout RNG) -> [Double] {
    let noise = whiteNoise(n, &rng)
    let band = svfC(noise, .bp, center, q)
    let air = svfC(noise, .hp, center * 3.0)
    var y = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / SR
        var env = 0.0
        for (k, o) in offsets.enumerated() where t >= o {
            let last = k == offsets.count - 1
            let d = t - o
            let v = (1 - exp(-d / 0.0004)) * exp(-d / (last ? tailTau : 0.006))
            env = max(env, v)
        }
        y[i] = (band[i] * 3.0 + air[i] * 0.5) * env
    }
    return y
}

func renderClapStack(_ rng: inout RNG) -> Stereo {
    let n = ns(1.1)
    var dry = Stereo(n)
    let layers: [(c: Double, q: Double, tail: Double, shift: Double, pan: Double)] = [
        (1000, 1.5, 0.09, 0.000, -0.5), (1500, 1.4, 0.12, 0.004, 0.0), (2100, 1.3, 0.15, -0.003, 0.5),
    ]
    for L in layers {
        let off = [0.0, 0.009, 0.018, 0.027].map { $0 + 0.01 + L.shift + rng.range(-0.0015, 0.0015) }
        let m = clapLayer(n: n, center: L.c, q: L.q, offsets: off, tailTau: L.tail, rng: &rng)
        dry.mix(m, pan: L.pan, gain: 1.0)
    }
    var body = [Double](repeating: 0, count: n)
    var ph = 0.0
    for i in 0..<n {
        let t = Double(i) / SR - 0.01
        if t < 0 { continue }
        ph += (190.0 + 60.0 * exp(-t / 0.01)) / SR; ph -= floor(ph)
        body[i] = sin(TWO_PI * ph) * exp(-t / 0.03) * 0.5
    }
    dry.mix(body, pan: 0, gain: 1.0)
    for i in 0..<n { dry.l[i] = tanh(0.8 * dry.l[i]); dry.r[i] = tanh(0.8 * dry.r[i]) }
    var o = reverb(dry, rt60: 1.0, damp: 0.4, wet: 0.45, dry: 1.0, predelay: 0.008)
    taper(&o, from: 0.7, to: 1.1)
    return o
}

func renderShotBullet(_ rng: inout RNG) -> Stereo {
    let n = ns(1.5)
    let crackN = svfC(whiteNoise(n, &rng), .hp, 300)
    let blastN = svfC(whiteNoise(n, &rng), .lp, 2500, 0.7071, order: 2)
    var thump = [Double](repeating: 0, count: n)
    var sweep = [Double](repeating: 0, count: n)
    var ph = 0.0, ps = 0.0
    var y = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / SR
        ph += (45.0 + 115.0 * exp(-t / 0.05)) / SR; ph -= floor(ph)
        thump[i] = sin(TWO_PI * ph) * (1 - exp(-t / 0.001)) * exp(-t / 0.12)
        ps += (120.0 + 1100.0 * exp(-t / 0.03)) / SR; ps -= floor(ps)
        sweep[i] = sin(TWO_PI * ps) * exp(-t / 0.05)
        let crack = crackN[i] * exp(-t / 0.006)
        let blast = blastN[i] * exp(-t / 0.07) * 2.0
        y[i] = tanh(1.8 * (crack * 1.2 + blast + thump[i] * 1.4 + sweep[i] * 0.25))
    }
    var s = Stereo(mono: y)
    s = echo(s, time: 0.21, feedback: 0.3, lp: 2200, hp: 120, mix: 0.30, pingPong: true)
    s = reverb(s, rt60: 1.3, damp: 0.5, wet: 0.55, dry: 1.0, predelay: 0.02)
    taper(&s, from: 0.9, to: 1.5)
    return s
}

// MARK: - Sound: crowd

let vowelTable: [[Double]] = [
    [730, 1090, 2440], // a
    [570, 840, 2410],  // o
    [530, 1840, 2480], // e
    [300, 870, 2240],  // u
    [270, 2290, 3010], // i
]

func renderCrowdCheer(_ rng: inout RNG) -> Stereo {
    let n = ns(3.0)
    func cheer(_ t: Double) -> Double { smoothstep(0, 0.6, t) * (1 - 0.85 * smoothstep(1.7, 2.9, t)) }
    var voices = Stereo(n)
    for _ in 0..<90 {
        var t0 = 0.0
        while true {
            t0 = rng.range(0, 2.2)
            if rng.uni() < cheer(t0 + 0.2) + 0.05 { break }
        }
        let dur = rng.range(0.45, 1.3)
        let female = rng.uni() < 0.45
        let f0s = female ? rng.range(190, 360) : rng.range(95, 190)
        let f0e = f0s * rng.range(0.92, 1.45)
        let fm = female ? 1.15 : 1.0
        let va = vowelTable[[0, 1, 2][rng.int(3)]]
        let vb = vowelTable[[0, 1, 4, 3][rng.int(4)]]
        let gain = rng.range(0.4, 1.0) * (0.3 + 0.7 * cheer(t0 + 0.3))
        let pan = rng.range(-0.9, 0.9)
        let len = min(ns(dur), n - ns(t0) - 1)
        if len <= 100 { continue }
        let att = rng.range(0.06, 0.18)
        let rel = dur * rng.range(0.25, 0.45)
        var ph = rng.uni()
        let vibPh = rng.uni() * TWO_PI
        let vibHz = rng.range(4.8, 6.2)
        var s1 = SVF(), s2 = SVF(), s3 = SVF()
        var wob = 0.0
        var m = [Double](repeating: 0, count: len)
        for i in 0..<len {
            let tt = Double(i) / SR
            let u = Double(i) / Double(len)
            wob = 0.995 * wob + 0.005 * rng.bi()
            let f0 = lerp(f0s, f0e, pow(u, 0.7)) * (1 + 0.012 * sin(TWO_PI * vibHz * tt + vibPh) + 0.4 * wob)
            ph += f0 / SR; ph -= floor(ph)
            let src = 0.8 * sawBL(ph, min(f0 / SR, 0.45)) + 0.28 * rng.bi()
            let mixU = smoothstep(0, 1, u)
            let F1 = lerp(va[0], vb[0], mixU) * fm
            let F2 = lerp(va[1], vb[1], mixU) * fm
            let F3 = lerp(va[2], vb[2], mixU) * fm
            let y = s1.tick(src, F1, 7, .bp) + 0.55 * s2.tick(src, F2, 9, .bp) + 0.3 * s3.tick(src, F3, 12, .bp)
            let env = smoothstep(0, att, tt) * (1 - smoothstep(dur - rel, dur, tt))
            m[i] = y * env * gain
        }
        voices.mix(m, at: ns(t0), pan: pan, gain: 1.0)
    }
    // Crowd bed: band-limited noise swelling with the cheer, flickering like many overlapping voices.
    var bed = Stereo(n)
    for ch in 0..<2 {
        let nz = whiteNoise(n, &rng)
        let b1 = svfC(nz, .bp, 1100, 0.6)
        let b2 = svfC(nz, .bp, 3000, 0.8)
        let flick = onePoleLP(whiteNoise(n, &rng), 9)
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / SR
            let m = max(0.2, 0.6 + 14.0 * flick[i])
            y[i] = (b1[i] + 0.5 * b2[i]) * cheer(t) * m
        }
        if ch == 0 { bed.l = y } else { bed.r = y }
    }
    // Whistles over the top.
    var whistles = Stereo(n)
    for _ in 0..<4 {
        let t0 = rng.range(0.5, 2.0)
        let dur = rng.range(0.25, 0.6)
        let f0 = rng.range(2600, 3600)
        let glide = rng.range(-0.08, 0.12)
        let len = min(ns(dur), n - ns(t0) - 1)
        var ph = 0.0
        var m = [Double](repeating: 0, count: len)
        for i in 0..<len {
            let tt = Double(i) / SR
            let u = Double(i) / Double(len)
            let f = f0 * (1 + glide * u + 0.015 * sin(TWO_PI * 8.0 * tt))
            ph += f / SR; ph -= floor(ph)
            let env = smoothstep(0, 0.015, tt) * (1 - smoothstep(dur - 0.08, dur, tt))
            m[i] = (sin(TWO_PI * ph) + 0.15 * sin(2 * TWO_PI * ph)) * env
        }
        whistles.mix(m, at: ns(t0), pan: rng.range(-0.7, 0.7), gain: 1.0)
    }
    func rms(_ s: Stereo, _ a: Int, _ b: Int) -> Double {
        var acc = 0.0
        for i in a..<b { acc += s.l[i] * s.l[i] + s.r[i] * s.r[i] }
        return (acc / Double(2 * (b - a))).squareRoot()
    }
    let a = ns(0.6), b = ns(2.0)
    let rv = rms(voices, a, b)
    let rb = rms(bed, a, b)
    let rw = rms(whistles, 0, n)
    var mix = voices
    mix.add(bed, gain: rb > 0 ? 0.55 * rv / rb : 0)
    mix.add(whistles, gain: rw > 0 ? 0.30 * rv / rw : 0)
    mix = mix.map { svfC($0, .hp, 120) }
    var o = reverb(mix, rt60: 1.1, damp: 0.4, wet: 0.30, dry: 1.0, predelay: 0.015)
    taper(&o, from: 2.4, to: 3.0)
    return o
}

// MARK: - Extras

func renderReverseCymbal(_ rng: inout RNG) -> Stereo {
    // A crash (inharmonic square stack plus noise, bright and long-ish), reversed so it swells into the hit.
    let n = ns(1.8)
    let ratios = [2.0, 3.0, 4.16, 5.43, 6.79, 8.21]
    var phs = ratios.map { _ in rng.uni() }
    var metal = [Double](repeating: 0, count: n)
    for i in 0..<n {
        var acc = 0.0
        for (k, r) in ratios.enumerated() {
            let f = 205.3 * r * 1.9
            phs[k] += f / SR; phs[k] -= floor(phs[k])
            acc += squareBL(phs[k], min(f / SR, 0.45))
        }
        metal[i] = acc * 0.12
    }
    var out = Stereo(n)
    for ch in 0..<2 {
        var y = whiteNoise(n, &rng)
        for i in 0..<n { y[i] = (metal[i] * (ch == 0 ? 1.0 : -1.0) + y[i] * 0.9) * exp(-Double(i) / SR / 0.55) }
        y = svfC(svfC(y, .hp, 3500, 0.8), .bp, 9000, 0.35)
        if ch == 0 { out.l = y } else { out.r = y }
    }
    var s = out.reversed()
    for i in 0..<n {
        let u = Double(i) / Double(n)
        let g = 0.04 + 0.96 * pow(u, 1.3)
        s.l[i] *= g; s.r[i] *= g
    }
    return s
}

func renderTomFill(_ rng: inout RNG) -> Stereo {
    let n = ns(1.2)
    var s = Stereo(n)
    let hits: [(t: Double, f: Double, v: Double, pan: Double)] = [
        (0.00, 260, 0.75, -0.5), (0.14, 215, 0.8, -0.2), (0.28, 175, 0.85, 0.2), (0.42, 140, 0.9, 0.5),
        (0.60, 100, 1.0, 0.0),
    ]
    for h in hits {
        let len = ns(0.5)
        let click = svfC(whiteNoise(len, &rng), .bp, 2500, 1.0)
        var ph = 0.0
        var m = [Double](repeating: 0, count: len)
        for i in 0..<len {
            let t = Double(i) / SR
            ph += h.f * (1 + 0.9 * exp(-t / 0.02)) / SR; ph -= floor(ph)
            m[i] = tanh(1.6 * (sin(TWO_PI * ph) * exp(-t / 0.17) + click[i] * 0.35 * exp(-t / 0.008))) * h.v
        }
        s.mix(m, at: ns(h.t), pan: h.pan)
    }
    var o = reverb(s, rt60: 0.7, damp: 0.5, wet: 0.2, dry: 1.0)
    taper(&o, from: 0.9, to: 1.2)
    return o
}

// MARK: - Catalog

let specs: [SoundSpec] = [
    SoundSpec(id: "horn-classic", name: "Air horn", category: "horns", duration: 1.6, holdable: true,
              loopTarget: 0.35, loopSearch: 0.10, loopLen: 38_400, render: renderHornClassic),
    SoundSpec(id: "horn-triple", name: "Triple horn", category: "horns", duration: 1.7, render: renderHornTriple),
    SoundSpec(id: "siren-dub", name: "Dub siren", category: "sirens", duration: 3.0, holdable: true,
              loopTarget: 1.05, loopSearch: 0.10, loopLen: 48_000, render: renderSirenDub),
    SoundSpec(id: "siren-police", name: "Police siren", category: "sirens", duration: 3.0, holdable: true,
              loopTarget: 0.55, loopSearch: 0.10, loopLen: 72_000, render: renderSirenPolice),
    SoundSpec(id: "riser-white", name: "Noise riser", category: "risers", duration: 4.0, render: renderRiserWhite),
    SoundSpec(id: "riser-tonal", name: "Synth riser", category: "risers", duration: 4.0, render: renderRiserTonal),
    SoundSpec(id: "downlifter", name: "Downlifter", category: "risers", duration: 2.5, render: renderDownlifter),
    SoundSpec(id: "sweep-up", name: "Whoosh", category: "risers", duration: 1.0, render: renderSweepUp),
    SoundSpec(id: "impact-boom", name: "Boom", category: "impacts", duration: 2.5, render: renderImpactBoom),
    SoundSpec(id: "impact-sub", name: "Sub drop", category: "impacts", duration: 2.0, render: renderImpactSub),
    SoundSpec(id: "rewind-tape", name: "Rewind", category: "rewinds", duration: 1.5, render: renderRewindTape),
    SoundSpec(id: "vinyl-stop", name: "Vinyl stop", category: "rewinds", duration: 1.5, render: renderVinylStop),
    SoundSpec(id: "laser-zap", name: "Laser", category: "lasers", duration: 0.5, render: renderLaserZap),
    SoundSpec(id: "laser-pew", name: "Pew pew", category: "lasers", duration: 0.6, render: renderLaserPew),
    SoundSpec(id: "whistle-party", name: "Whistle", category: "whistles", duration: 1.5, holdable: true,
              loopTarget: 0.40, loopSearch: 0.10, loopLen: 38_400, render: renderWhistleParty),
    SoundSpec(id: "whistle-referee", name: "Referee", category: "whistles", duration: 1.3,
              render: renderWhistleReferee),
    SoundSpec(id: "snare-roll", name: "Snare roll", category: "percussion", duration: 4.0, render: renderSnareRoll),
    SoundSpec(id: "clap-stack", name: "Big clap", category: "percussion", duration: 1.1, render: renderClapStack),
    SoundSpec(id: "shot-bullet", name: "Shot", category: "impacts", duration: 1.5, render: renderShotBullet),
    SoundSpec(id: "crowd-cheer", name: "Crowd cheer", category: "crowd", duration: 3.0, render: renderCrowdCheer),
    // Extras
    SoundSpec(id: "impacts-reverse-cymbal", name: "Rev cymbal", category: "impacts", duration: 1.8,
              render: renderReverseCymbal),
    SoundSpec(id: "percussion-tom-fill", name: "Tom fill", category: "percussion", duration: 1.2,
              render: renderTomFill),
]

let targetLUFS = -12.0

// MARK: - Generation

struct Produced {
    var stereo: Stereo
    var loop: (Int, Int)?
    var gainDb: Double
    var overdriveDb: Double
    var loopMismatchDb: Double   // RMS of x[ls+k] - x[le+k] against the loop's own RMS, before the crossfade is baked
}

func produce(_ spec: SoundSpec) -> Produced {
    var rng = RNG(hashSeed(spec.id))
    var s = spec.render(&rng).resized(ns(spec.duration))
    s.l = dcBlock(s.l)
    s.r = dcBlock(s.r)
    var loop: (Int, Int)? = nil
    var mismatch = -Double.infinity
    if spec.holdable {
        let from = ns(spec.loopTarget)
        let ls = findLoopStart(s, from: from, to: from + ns(spec.loopSearch))
        let le = ls + spec.loopLen
        var dd = 0.0, ee = 0.0
        for k in 0..<ns(0.04) {
            let a = s.l[ls + k] - s.l[le + k], b = s.r[ls + k] - s.r[le + k]
            dd += a * a + b * b
            ee += s.l[ls + k] * s.l[ls + k] + s.r[ls + k] * s.r[ls + k]
        }
        mismatch = 10 * log10(max(dd, 1e-20) / max(ee, 1e-20))
        bakeLoop(&s, ls: ls, le: le, xf: ns(0.04))
        loop = (ls, le)
    }
    let r = normalizeLoudness(s, target: targetLUFS)
    var out = r.stereo
    applyFades(&out, seconds: 0.002)
    return Produced(stereo: out, loop: loop, gainDb: r.gainDb, overdriveDb: r.overdriveDb, loopMismatchDb: mismatch)
}

func fmt(_ v: Double) -> String {
    var s = String(format: "%.7f", v)
    while s.hasSuffix("0") { s.removeLast() }
    if s.hasSuffix(".") { s += "0" }
    return s
}

func catalogJSON(_ items: [(SoundSpec, (Int, Int)?)]) -> String {
    var lines = [String]()
    for (spec, loop) in items {
        var f = "{\"id\":\"\(spec.id)\",\"name\":\"\(spec.name)\",\"category\":\"\(spec.category)\","
        f += "\"file\":\"\(spec.id).wav\",\"durationSeconds\":\(fmt(Double(ns(spec.duration)) / SR)),"
        f += "\"holdable\":\(spec.holdable ? "true" : "false")"
        if let l = loop {
            f += ",\"loopStart\":\(fmt(Double(l.0) / SR)),\"loopEnd\":\(fmt(Double(l.1) / SR))"
        }
        f += "}"
        lines.append("  " + f)
    }
    return "{\"version\":1,\"sounds\":[\n" + lines.joined(separator: ",\n") + "\n]}\n"
}

let creditsText = """
# Sound pad sounds

Every sound in this folder was **synthesized by Scripts/SoundForge, part of Lyra, GPL-3.0**. They are generated
offline from oscillators, FM, filtered noise, envelopes and small reverbs/echoes with a seeded random
generator, so nothing here is sampled, downloaded or derived from anyone else's recordings, and the files are
reproducible byte for byte.

Re-create them with `Scripts/generate_sounds.sh` (writes this folder, `catalog.json` and this file, then
runs the analysis pass: peak, loudness, DC offset, duration and loop-point checks).

Format: 48 kHz, stereo, 16-bit PCM WAV (TPDF dither at the final quantisation). Peaks at most -1 dBFS, about -12 LUFS (loudest 400 ms), 2 ms fades.
Holdable sounds carry `loopStart` / `loopEnd` in `catalog.json`: zero crossings over a steady section, with a
short crossfade baked in so looping while a pad is held is seamless.

"""

// MARK: - Analysis

func pad(_ s: String, _ w: Int) -> String { s.count >= w ? s : s + String(repeating: " ", count: w - s.count) }

func analyse(dir: String) -> Bool {
    guard let cdata = FileManager.default.contents(atPath: dir + "/catalog.json"),
          let root = try? JSONSerialization.jsonObject(with: cdata) as? [String: Any],
          let sounds = root["sounds"] as? [[String: Any]] else {
        print("check: cannot read \(dir)/catalog.json")
        return false
    }
    var allOK = true
    print("")
    print(pad("id", 24) + " " + pad("dur", 6) + " " + pad("peak", 9) + " " + pad("LUFS", 7) + " " + pad("DC", 8) + " checks")
    var totalBytes = 0
    for e in sounds {
        let id = e["id"] as? String ?? "?"
        let file = e["file"] as? String ?? ""
        let path = dir + "/" + file
        guard let w = readWav(path) else { print("\(id): cannot read \(file)"); allOK = false; continue }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path), let sz = attrs[.size] as? Int {
            totalBytes += sz
        }
        let s = w.stereo
        var notes = [String]()
        var ok = true
        func fail(_ m: String) { ok = false; notes.append("FAIL " + m) }
        if w.rate != SRI || w.channels != 2 || w.bits != 16 { fail("format \(w.rate)/\(w.channels)/\(w.bits)") }
        let pk = linToDb(peakOf(s))
        if pk > -1.0 { fail("peak \(String(format: "%.2f", pk)) dBFS above -1") }
        let lufs = momentaryLUFS(s)
        if abs(lufs - targetLUFS) > 2.5 { fail("loudness \(String(format: "%.1f", lufs)) not within 2.5 LU of \(targetLUFS)") }
        var dcL = 0.0, dcR = 0.0
        for i in 0..<s.count { dcL += s.l[i]; dcR += s.r[i] }
        dcL /= Double(s.count); dcR /= Double(s.count)
        let dc = max(abs(dcL), abs(dcR))
        if dc > 0.0005 { fail("DC offset \(dc)") }
        let dur = Double(s.count) / SR
        let want = e["durationSeconds"] as? Double ?? -1
        if abs(dur - want) > 1.0 / SR { fail("duration \(dur) vs catalog \(want)") }
        if abs(s.l[0]) > 1e-4 || abs(s.r[0]) > 1e-4 || abs(s.l[s.count - 1]) > 1e-4 || abs(s.r[s.count - 1]) > 1e-4 {
            fail("file edges not faded")
        }
        if s.count < ns(0.01) { fail("too short") }
        if e["holdable"] as? Bool == true {
            if let a = e["loopStart"] as? Double, let b = e["loopEnd"] as? Double {
                let ls = Int((a * SR).rounded()), le = Int((b * SR).rounded())
                if !(ls > 0 && le > ls && le < s.count) {
                    fail("loop points out of range")
                } else {
                    let zc = max(abs(s.l[ls]), abs(s.r[ls]), abs(s.l[le]), abs(s.r[le]))
                    let pkLin = peakOf(s)
                    // Seam: the wrap sample-to-sample jump against typical sample-to-sample movement.
                    var acc = 0.0
                    for i in ls..<le { let d = s.l[i] - s.l[i - 1]; acc += d * d }
                    let rmsStep = (acc / Double(le - ls)).squareRoot()
                    let jump = max(abs(s.l[ls] - s.l[le - 1]), abs(s.r[ls] - s.r[le - 1]))
                    let rising = (s.l[ls] + s.r[ls]) >= (s.l[ls - 1] + s.r[ls - 1])
                    if zc > 0.03 * pkLin { fail("loop point not near zero (\(String(format: "%.4f", zc)))") }
                    if !rising { fail("loop start not rising") }
                    if jump > 3.0 * rmsStep + 0.002 { fail("loop seam jump \(String(format: "%.4f", jump)) vs step \(String(format: "%.4f", rmsStep))") }
                    notes.append(String(format: "loop %.4f-%.4f s, zc %.1e of peak, seam %.2fx step", a, b,
                                        zc / pkLin, jump / max(rmsStep, 1e-9)))
                }
            } else {
                fail("holdable without loop points")
            }
        } else if e["loopStart"] != nil || e["loopEnd"] != nil {
            fail("loop points on a non-holdable sound")
        }
        if !ok { allOK = false }
        print(pad(id, 24) + " " + pad(String(format: "%.2fs", dur), 6) + " " + pad(String(format: "%.2fdB", pk), 9) + " "
              + pad(String(format: "%.2f", lufs), 7) + " " + pad(String(format: "%.1e", dc), 8) + " "
              + (ok ? "PASS" : "FAIL") + "  " + notes.joined(separator: "; "))
    }
    print(String(format: "\ntotal wav size: %.2f MB (%d files)", Double(totalBytes) / 1_048_576.0, sounds.count))
    print(allOK ? "ALL CHECKS PASSED" : "SOME CHECKS FAILED")
    return allOK
}


// MARK: - Probe (coarse text spectrogram, for eyeballing a file without playing it)

func fft(_ re: inout [Double], _ im: inout [Double]) {
    let n = re.count
    var j = 0
    for i in 1..<n {
        var bit = n >> 1
        while j & bit != 0 { j ^= bit; bit >>= 1 }
        j ^= bit
        if i < j { re.swapAt(i, j); im.swapAt(i, j) }
    }
    var len = 2
    while len <= n {
        let ang = -2 * Double.pi / Double(len)
        for i in stride(from: 0, to: n, by: len) {
            for k in 0..<(len / 2) {
                let wr = cos(ang * Double(k)), wi = sin(ang * Double(k))
                let ur = re[i + k], ui = im[i + k]
                let vr = re[i + k + len / 2] * wr - im[i + k + len / 2] * wi
                let vi = re[i + k + len / 2] * wi + im[i + k + len / 2] * wr
                re[i + k] = ur + vr; im[i + k] = ui + vi
                re[i + k + len / 2] = ur - vr; im[i + k + len / 2] = ui - vi
            }
        }
        len <<= 1
    }
}

func probe(path: String) {
    guard let w = readWav(path) else { print("cannot read \(path)"); return }
    let s = w.stereo
    let n = s.count
    let N = 4096
    let cols = 64
    let edges: [Double] = (0...20).map { 50.0 * pow(16000.0 / 50.0, Double($0) / 20.0) }
    var grid = [[Double]](repeating: [Double](repeating: -120, count: 20), count: cols)
    var domF = [Double](repeating: 0, count: cols)
    var level = [Double](repeating: -120, count: cols)
    var maxDb = -200.0
    for c in 0..<cols {
        let center = Int(Double(c) / Double(cols - 1) * Double(max(0, n - N)))
        var re = [Double](repeating: 0, count: N), im = [Double](repeating: 0, count: N)
        var rms = 0.0
        for i in 0..<N where center + i < n {
            let h = 0.5 - 0.5 * cos(TWO_PI * Double(i) / Double(N))
            let v = 0.5 * (s.l[center + i] + s.r[center + i])
            re[i] = v * h; rms += v * v
        }
        level[c] = 10 * log10(max(rms / Double(N), 1e-12))
        fft(&re, &im)
        var bestMag = 0.0
        for k in 1..<(N / 2) {
            let f = Double(k) * SR / Double(N)
            let mag = re[k] * re[k] + im[k] * im[k]
            if mag > bestMag { bestMag = mag; domF[c] = f }
            for b in 0..<20 where f >= edges[b] && f < edges[b + 1] {
                grid[c][b] = 10 * log10(max(pow(10, grid[c][b] / 10) + mag, 1e-12))
            }
        }
        for b in 0..<20 { maxDb = max(maxDb, grid[c][b]) }
    }
    let ramp = Array(" .:-=+*#%@")
    print("spectrogram \(path): \(String(format: "%.2f", Double(n) / SR)) s, columns left to right, bands 50 Hz (bottom) to 16 kHz (top)")
    for b in stride(from: 19, through: 0, by: -1) {
        var line = String(format: "%6.0f |", edges[b])
        for c in 0..<cols {
            let rel = grid[c][b] - maxDb
            let idx = Int(clampD((rel + 60) / 60 * 9.99, 0, 9))
            line.append(ramp[idx])
        }
        print(line)
    }
    var l1 = "  dom Hz|"
    var l2 = "level dB|"
    for c in stride(from: 0, to: cols, by: 8) {
        l1 += pad(String(Int(domF[c])), 8)
        l2 += pad(String(Int(level[c])), 8)
    }
    print(l1); print(l2)
}

// MARK: - Main

var outDir = "Assets/Sounds"
var checkOnly = false
var probePaths = [String]()
var argv = Array(CommandLine.arguments.dropFirst())
while !argv.isEmpty {
    let a = argv.removeFirst()
    if a == "--check" { checkOnly = true }
    else if a == "--out", !argv.isEmpty { outDir = argv.removeFirst() }
    else if a == "--probe", !argv.isEmpty { probePaths.append(argv.removeFirst()) }
    else { print("usage: SoundForge [--out DIR] [--check] [--probe FILE.wav]"); exit(2) }
}

if !probePaths.isEmpty {
    for p in probePaths { probe(path: p) }
    exit(0)
}

if !checkOnly {
    try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    var items = [(SoundSpec, (Int, Int)?)]()
    for spec in specs {
        let p = produce(spec)
        var ditherRNG = RNG(hashSeed(spec.id + "/dither"))
        let data = Data(wavBytes(p.stereo, dither: &ditherRNG))
        do { try data.write(to: URL(fileURLWithPath: outDir + "/" + spec.id + ".wav")) }
        catch { print("write failed: \(error)"); exit(1) }
        items.append((spec, p.loop))
        print("rendered " + pad(spec.id, 24) + String(format: " gain %+6.1f dB (limiter %+.1f dB over)", p.gainDb, p.overdriveDb)
              + (p.loop != nil ? String(format: ", loop mismatch before crossfade %.1f dB", p.loopMismatchDb) : ""))
    }
    do {
        try catalogJSON(items).write(toFile: outDir + "/catalog.json", atomically: true, encoding: .utf8)
        try creditsText.write(toFile: outDir + "/CREDITS.md", atomically: true, encoding: .utf8)
    } catch { print("write failed: \(error)"); exit(1) }
}

exit(analyse(dir: outDir) ? 0 : 1)
