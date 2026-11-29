// Accelerate / vDSP stand-in for platforms without Accelerate (Windows).
//
// On macOS this whole file compiles to nothing: the DSP and analysis code uses the real
// Accelerate framework there. Everywhere else it provides the subset of vDSP / vForce that
// LyraDSP and its tests call, with the same signatures, strides and scaling as Apple's
// documentation:
//   - vDSP_vsub computes C = A - B where the FIRST pointer argument is B (C[n] = A[n] - B[n]).
//   - vDSP_fft_zrip is the in-place real FFT on split-complex packed data: forward output is
//     2x the mathematical DFT (DC in realp[0], Nyquist in imagp[0]); inverse is unscaled, so a
//     forward + inverse round trip multiplies the input by 2N.
//   - vDSP_hann_window: C[n] = W * (1 - cos(2 pi n / N)), W = 0.5 (DENORM) or 0.8165 (NORM);
//     vDSP_HALF_WINDOW produces only the first (N + 1) / 2 points.
// Accumulation is Float, as in Accelerate; results differ from Apple only by rounding order.
//
// Performance: the strided loops cannot be vectorised (the stride is a runtime value), so the hot
// functions have a stride-1 fast path: plain contiguous loops for the element-wise operations (the
// optimiser vectorises them) and eight-lane SIMD accumulation for the reductions (TimeStretch runs
// dotpr / svesq on the audio thread). The reductions sum in a different order than the scalar loop, so
// they agree with it to float rounding, like Accelerate agrees with its own scalar reference.

#if !canImport(Accelerate)

import Foundation

// MARK: - Types and constants

public typealias vDSP_Length = UInt
public typealias vDSP_Stride = Int
public typealias FFTSetup = OpaquePointer
public typealias FFTRadix = Int32
public typealias FFTDirection = Int32

public let kFFTRadix2: Int = 0
public let kFFTRadix3: Int = 1
public let kFFTRadix5: Int = 2

public let kFFTDirection_Forward: Int = 1
public let kFFTDirection_Inverse: Int = -1
public let FFT_FORWARD: Int = 1
public let FFT_INVERSE: Int = -1

public let vDSP_HALF_WINDOW: Int = 1
public let vDSP_HANN_DENORM: Int = 0
public let vDSP_HANN_NORM: Int = 2

public struct DSPComplex {
    public var real: Float
    public var imag: Float

    public init() {
        real = 0
        imag = 0
    }

    public init(real: Float, imag: Float) {
        self.real = real
        self.imag = imag
    }
}

public struct DSPSplitComplex {
    public var realp: UnsafeMutablePointer<Float>
    public var imagp: UnsafeMutablePointer<Float>

    public init(realp: UnsafeMutablePointer<Float>, imagp: UnsafeMutablePointer<Float>) {
        self.realp = realp
        self.imagp = imagp
    }
}

// MARK: - Stride-1 helpers

private typealias Lane = SIMD8<Float>

@inline(__always)
private func loadLane(_ p: UnsafePointer<Float>, _ i: Int) -> Lane {
    UnsafeRawPointer(p + i).loadUnaligned(as: Lane.self)
}

/// sum of f(A[i]) over a contiguous run, with eight independent accumulators.
@inline(__always)
private func contiguousSum(_ A: UnsafePointer<Float>, _ count: Int, square: Bool) -> Float {
    var acc = Lane(repeating: 0)
    var i = 0
    let end = count & ~7
    if square {
        while i < end {
            let a = loadLane(A, i)
            acc += a * a
            i += 8
        }
    } else {
        while i < end {
            acc += loadLane(A, i)
            i += 8
        }
    }
    var total = acc.sum()
    if square {
        while i < count { total += A[i] * A[i]; i += 1 }
    } else {
        while i < count { total += A[i]; i += 1 }
    }
    return total
}

// MARK: - Element-wise arithmetic

/// C[n] = A[n] * B[n]
public func vDSP_vmul(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                      _ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
                      _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
                      _ N: vDSP_Length) {
    let count = Int(N)
    if count == 0 { return }
    if IA == 1 && IB == 1 && IC == 1 {
        for n in 0..<count { C[n] = A[n] * B[n] }
        return
    }
    for n in 0..<count {
        C[n * IC] = A[n * IA] * B[n * IB]
    }
}

/// C[n] = A[n] + B[n]
public func vDSP_vadd(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                      _ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
                      _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
                      _ N: vDSP_Length) {
    let count = Int(N)
    if count == 0 { return }
    if IA == 1 && IB == 1 && IC == 1 {
        for n in 0..<count { C[n] = A[n] + B[n] }
        return
    }
    for n in 0..<count {
        C[n * IC] = A[n * IA] + B[n * IB]
    }
}

/// Apple's parameter order is (B, IB, A, IA, ...): C[n] = A[n] - B[n], i.e. the SECOND
/// pointer argument minus the first.
public func vDSP_vsub(_ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
                      _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                      _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
                      _ N: vDSP_Length) {
    let count = Int(N)
    if count == 0 { return }
    if IA == 1 && IB == 1 && IC == 1 {
        for n in 0..<count { C[n] = A[n] - B[n] }
        return
    }
    for n in 0..<count {
        C[n * IC] = A[n * IA] - B[n * IB]
    }
}

/// C[n] = A[n] * B (B is a scalar passed by pointer)
public func vDSP_vsmul(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                       _ B: UnsafePointer<Float>,
                       _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
                       _ N: vDSP_Length) {
    let count = Int(N)
    if count == 0 { return }
    let s = B.pointee
    if IA == 1 && IC == 1 {
        for n in 0..<count { C[n] = A[n] * s }
        return
    }
    for n in 0..<count {
        C[n * IC] = A[n * IA] * s
    }
}

/// C[n] = A[n] >= B ? A[n] : 0
public func vDSP_vthres(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                        _ B: UnsafePointer<Float>,
                        _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
                        _ N: vDSP_Length) {
    let count = Int(N)
    if count == 0 { return }
    let threshold = B.pointee
    for n in 0..<count {
        let a = A[n * IA]
        C[n * IC] = a >= threshold ? a : 0
    }
}

// MARK: - Reductions

/// C = sum of squares of A
public func vDSP_svesq(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                       _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length) {
    let count = Int(N)
    if IA == 1 { C.pointee = count > 0 ? contiguousSum(A, count, square: true) : 0; return }
    var acc: Float = 0
    if count > 0 {
        for n in 0..<count {
            let a = A[n * IA]
            acc += a * a
        }
    }
    C.pointee = acc
}

/// C = sum of A
public func vDSP_sve(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                     _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length) {
    let count = Int(N)
    if IA == 1 { C.pointee = count > 0 ? contiguousSum(A, count, square: false) : 0; return }
    var acc: Float = 0
    if count > 0 {
        for n in 0..<count { acc += A[n * IA] }
    }
    C.pointee = acc
}

/// C = sum of A[n] * B[n]
public func vDSP_dotpr(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                       _ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
                       _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length) {
    let count = Int(N)
    if IA == 1 && IB == 1 {
        var acc = Lane(repeating: 0)
        var i = 0
        let end = count & ~7
        while i < end {
            acc += loadLane(A, i) * loadLane(B, i)
            i += 8
        }
        var total = acc.sum()
        while i < count { total += A[i] * B[i]; i += 1 }
        C.pointee = count > 0 ? total : 0
        return
    }
    var acc: Float = 0
    if count > 0 {
        for n in 0..<count { acc += A[n * IA] * B[n * IB] }
    }
    C.pointee = acc
}

/// C = mean of A
public func vDSP_meanv(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                       _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length) {
    let count = Int(N)
    if IA == 1 { C.pointee = count > 0 ? contiguousSum(A, count, square: false) / Float(count) : 0; return }
    var acc: Float = 0
    if count > 0 {
        for n in 0..<count { acc += A[n * IA] }
        acc /= Float(count)
    }
    C.pointee = acc
}

/// C = mean of squares of A
public func vDSP_measqv(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                        _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length) {
    let count = Int(N)
    if IA == 1 { C.pointee = count > 0 ? contiguousSum(A, count, square: true) / Float(count) : 0; return }
    var acc: Float = 0
    if count > 0 {
        for n in 0..<count {
            let a = A[n * IA]
            acc += a * a
        }
        acc /= Float(count)
    }
    C.pointee = acc
}

/// C = sqrt(mean of squares of A)
public func vDSP_rmsqv(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                       _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length) {
    let count = Int(N)
    if IA == 1 { C.pointee = count > 0 ? (contiguousSum(A, count, square: true) / Float(count)).squareRoot() : 0; return }
    var acc: Float = 0
    if count > 0 {
        for n in 0..<count {
            let a = A[n * IA]
            acc += a * a
        }
        acc = (acc / Float(count)).squareRoot()
    }
    C.pointee = acc
}

/// C = max of |A[n]|
public func vDSP_maxmgv(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                        _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length) {
    let count = Int(N)
    var best: Float = 0
    if IA == 1 && count >= 8 {
        var acc = Lane(repeating: 0)
        var i = 0
        let end = count & ~7
        while i < end {
            let a = loadLane(A, i)
            acc = pointwiseMax(acc, a.replacing(with: 0 - a, where: a .< 0))
            i += 8
        }
        best = acc.max()
        while i < count {
            let a = abs(A[i])
            if a > best { best = a }
            i += 1
        }
        C.pointee = best
        return
    }
    if count > 0 {
        best = abs(A[0])
        for n in 1..<max(count, 1) {
            let a = abs(A[n * IA])
            if a > best { best = a }
        }
    }
    C.pointee = best
}

// MARK: - Decimation

/// FIR decimation: C[n] = sum over p < P of A[n * DF + p] * F[p], for n in 0..<N.
public func vDSP_desamp(_ A: UnsafePointer<Float>, _ DF: vDSP_Stride,
                        _ F: UnsafePointer<Float>,
                        _ C: UnsafeMutablePointer<Float>,
                        _ N: vDSP_Length, _ P: vDSP_Length) {
    let outCount = Int(N)
    let taps = Int(P)
    if outCount == 0 { return }
    for n in 0..<outCount {
        let base = A + n * DF
        var acc: Float = 0
        if taps > 0 {
            for p in 0..<taps { acc += base[p] * F[p] }
        }
        C[n] = acc
    }
}

// MARK: - Split-complex helpers

/// Converts interleaved complex to split complex. `IC` is the stride in floats between
/// consecutive complex input elements (2 means contiguous); `IZ` is the stride in the split arrays.
public func vDSP_ctoz(_ C: UnsafePointer<DSPComplex>, _ IC: vDSP_Stride,
                      _ Z: UnsafePointer<DSPSplitComplex>, _ IZ: vDSP_Stride,
                      _ N: vDSP_Length) {
    let count = Int(N)
    if count == 0 { return }
    let src = UnsafeRawPointer(C).assumingMemoryBound(to: Float.self)
    let re = Z.pointee.realp
    let im = Z.pointee.imagp
    for n in 0..<count {
        re[n * IZ] = src[n * IC]
        im[n * IZ] = src[n * IC + 1]
    }
}

/// C[n] = sqrt(re^2 + im^2)
public func vDSP_zvabs(_ A: UnsafePointer<DSPSplitComplex>, _ IA: vDSP_Stride,
                       _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
                       _ N: vDSP_Length) {
    let count = Int(N)
    if count == 0 { return }
    let re = A.pointee.realp
    let im = A.pointee.imagp
    for n in 0..<count {
        let r = re[n * IA]
        let i = im[n * IA]
        C[n * IC] = (r * r + i * i).squareRoot()
    }
}

/// C[n] = re^2 + im^2
public func vDSP_zvmags(_ A: UnsafePointer<DSPSplitComplex>, _ IA: vDSP_Stride,
                        _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
                        _ N: vDSP_Length) {
    let count = Int(N)
    if count == 0 { return }
    let re = A.pointee.realp
    let im = A.pointee.imagp
    for n in 0..<count {
        let r = re[n * IA]
        let i = im[n * IA]
        C[n * IC] = r * r + i * i
    }
}

// MARK: - Window

/// Hann window: C[n] = W * (1 - cos(2 pi n / N)); W = 0.8165 with vDSP_HANN_NORM else 0.5.
/// With vDSP_HALF_WINDOW only the first (N + 1) / 2 points are written.
public func vDSP_hann_window(_ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length, _ Flag: Int32) {
    let total = Int(N)
    let length = (Flag & Int32(vDSP_HALF_WINDOW)) != 0 ? (total + 1) / 2 : total
    let w: Double = (Flag & Int32(vDSP_HANN_NORM)) != 0 ? 0.8165 : 0.5
    if length == 0 { return }
    let step = 2.0 * Double.pi / Double(total)
    for n in 0..<length {
        C[n] = Float(w * (1.0 - cos(step * Double(n))))
    }
}

// MARK: - FFT

/// FFT setup: twiddles and a bit-reversal table sized for the largest log2n requested at
/// creation. Everything is allocated here, so transforms never allocate.
final class VDSPFFTSetupStorage {
    let maxLog2n: Int
    /// cos(2 pi k / Nmax), k < Nmax / 2
    let twRe: UnsafeMutablePointer<Float>
    /// -sin(2 pi k / Nmax), k < Nmax / 2  (so (twRe, twIm) = e^{-2 pi i k / Nmax})
    let twIm: UnsafeMutablePointer<Float>
    /// Bit reversal for the largest half-size complex transform (maxLog2n - 1 bits).
    let rev: UnsafeMutablePointer<UInt32>
    let revCount: Int

    init(maxLog2n: Int) {
        self.maxLog2n = maxLog2n
        let nMax = 1 << maxLog2n
        let twCount = max(1, nMax / 2)
        twRe = .allocate(capacity: twCount)
        twIm = .allocate(capacity: twCount)
        for k in 0..<twCount {
            let a = 2.0 * Double.pi * Double(k) / Double(nMax)
            twRe[k] = Float(cos(a))
            twIm[k] = Float(-sin(a))
        }
        let bits = max(0, maxLog2n - 1)
        revCount = 1 << bits
        rev = .allocate(capacity: revCount)
        for i in 0..<revCount {
            var r = 0
            var x = i
            for _ in 0..<bits {
                r = (r << 1) | (x & 1)
                x >>= 1
            }
            rev[i] = UInt32(r)
        }
    }

    deinit {
        twRe.deallocate()
        twIm.deallocate()
        rev.deallocate()
    }

    /// In-place radix-2 complex FFT of `1 << bits` points on split data with stride `s`.
    /// Forward uses e^{-i...}; inverse uses e^{+i...} and is unscaled.
    func complexFFT(_ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>,
                    stride s: Int, bits: Int, inverse: Bool) {
        let m = 1 << bits
        if m < 2 { return }
        let shift = UInt32((maxLog2n - 1) - bits)
        for i in 0..<m {
            let j = Int(rev[i] >> shift)
            if j > i {
                let a = i * s
                let b = j * s
                let tr = re[a]; re[a] = re[b]; re[b] = tr
                let ti = im[a]; im[a] = im[b]; im[b] = ti
            }
        }
        let nMax = 1 << maxLog2n
        let sign: Float = inverse ? -1 : 1
        var len = 2
        while len <= m {
            let half = len >> 1
            let step = nMax / len
            var start = 0
            while start < m {
                for j in 0..<half {
                    let wr = twRe[j * step]
                    let wi = sign * twIm[j * step]
                    let p = (start + j) * s
                    let q = (start + j + half) * s
                    let xr = re[q] * wr - im[q] * wi
                    let xi = re[q] * wi + im[q] * wr
                    re[q] = re[p] - xr
                    im[q] = im[p] - xi
                    re[p] += xr
                    im[p] += xi
                }
                start += len
            }
            len <<= 1
        }
    }
}

/// Creates an FFT setup supporting transforms up to 2^Log2N points. Returns nil for an
/// unsupported size. Release with `vDSP_destroy_fftsetup`.
public func vDSP_create_fftsetup(_ Log2N: vDSP_Length, _ Radix: FFTRadix) -> FFTSetup? {
    guard Log2N >= 1, Log2N <= 30 else { return nil }
    let storage = VDSPFFTSetupStorage(maxLog2n: Int(Log2N))
    return OpaquePointer(Unmanaged.passRetained(storage).toOpaque())
}

public func vDSP_destroy_fftsetup(_ Setup: FFTSetup?) {
    guard let Setup else { return }
    Unmanaged<VDSPFFTSetupStorage>.fromOpaque(UnsafeRawPointer(Setup)).release()
}

/// In-place real FFT on packed split-complex data of 2^Log2N real samples (N/2 complex pairs:
/// even samples in realp, odd in imagp, as produced by `vDSP_ctoz`).
/// Forward: output is 2x the DFT, DC in realp[0], Nyquist in imagp[0].
/// Inverse: unscaled; forward + inverse multiplies the original data by 2N.
/// Does not allocate.
public func vDSP_fft_zrip(_ Setup: FFTSetup,
                          _ C: UnsafePointer<DSPSplitComplex>,
                          _ IC: vDSP_Stride,
                          _ Log2N: vDSP_Length,
                          _ Direction: FFTDirection) {
    Unmanaged<VDSPFFTSetupStorage>.fromOpaque(UnsafeRawPointer(Setup))._withUnsafeGuaranteedRef { setup in
        let log2n = Int(Log2N)
        precondition(log2n >= 1 && log2n <= setup.maxLog2n, "vDSP_fft_zrip: Log2N exceeds the setup")
        let s = IC
        let re = C.pointee.realp
        let im = C.pointee.imagp
        let n = 1 << log2n
        let m = n >> 1
        let nMax = 1 << setup.maxLog2n
        let twStep = nMax / n

        if Direction == Int32(kFFTDirection_Forward) {
            setup.complexFFT(re, im, stride: s, bits: log2n - 1, inverse: false)
            let dcR = re[0]
            let dcI = im[0]
            var k = 1
            while k <= m / 2 {
                let kk = m - k
                let ar = re[k * s], ai = im[k * s]
                let br = re[kk * s], bi = -im[kk * s]       // conj(Z[M-k])
                let er = ar + br, ei = ai + bi
                let or = ar - br, oi = ai - bi
                let wr = setup.twRe[k * twStep]
                let wi = setup.twIm[k * twStep]
                let pr = wr * or - wi * oi                  // w * O
                let pi = wr * oi + wi * or
                re[k * s] = er + pi
                im[k * s] = ei - pr
                if kk != k {
                    re[kk * s] = er - pi
                    im[kk * s] = -ei - pr
                }
                k += 1
            }
            re[0] = 2 * (dcR + dcI)
            im[0] = 2 * (dcR - dcI)
        } else {
            let s0 = re[0]            // DC
            let sM = im[0]            // Nyquist
            var k = 1
            while k <= m / 2 {
                let kk = m - k
                let ar = re[k * s], ai = im[k * s]
                let br = re[kk * s], bi = -im[kk * s]       // conj(S[M-k])
                let er = ar + br, ei = ai + bi
                let or = ar - br, oi = ai - bi
                let wr = setup.twRe[k * twStep]
                let wi = setup.twIm[k * twStep]
                let qr = wr * or + wi * oi                  // conj(w) * O
                let qi = wr * oi - wi * or
                re[k * s] = er - qi
                im[k * s] = ei + qr
                if kk != k {
                    re[kk * s] = er + qi
                    im[kk * s] = -ei + qr
                }
                k += 1
            }
            re[0] = s0 + sM
            im[0] = s0 - sM
            setup.complexFFT(re, im, stride: s, bits: log2n - 1, inverse: true)
        }
    }
}

// MARK: - vForce

/// y[i] = sqrt(x[i]) for i in 0..<*n
public func vvsqrtf(_ y: UnsafeMutablePointer<Float>, _ x: UnsafePointer<Float>, _ n: UnsafePointer<Int32>) {
    let count = Int(n.pointee)
    if count <= 0 { return }
    for i in 0..<count { y[i] = x[i].squareRoot() }
}

/// y[i] = log(x[i])
public func vvlogf(_ y: UnsafeMutablePointer<Float>, _ x: UnsafePointer<Float>, _ n: UnsafePointer<Int32>) {
    let count = Int(n.pointee)
    if count <= 0 { return }
    for i in 0..<count { y[i] = Foundation.log(x[i]) }
}

/// y[i] = log(1 + x[i])
public func vvlog1pf(_ y: UnsafeMutablePointer<Float>, _ x: UnsafePointer<Float>, _ n: UnsafePointer<Int32>) {
    let count = Int(n.pointee)
    if count <= 0 { return }
    for i in 0..<count { y[i] = Float(Foundation.log1p(Double(x[i]))) }
}

// MARK: - Swift overlay (the pieces the tests use)

public enum vDSP {
    /// result[i] = initialValue + Float(i) * increment
    public static func ramp(withInitialValue initialValue: Float, increment: Float, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: max(0, count))
        for i in 0..<out.count {
            out[i] = initialValue + Float(i) * increment
        }
        return out
    }

    /// Element-wise product of two vectors (count is the shorter of the two).
    public static func multiply(_ a: [Float], _ b: [Float]) -> [Float] {
        let count = min(a.count, b.count)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count { out[i] = a[i] * b[i] }
        return out
    }

    /// Scalar times vector.
    public static func multiply(_ a: Float, _ b: [Float]) -> [Float] {
        var out = b
        for i in 0..<out.count { out[i] *= a }
        return out
    }
}

public enum vForce {
    public static func sin(_ x: [Float]) -> [Float] {
        var out = x
        for i in 0..<out.count { out[i] = Foundation.sin(x[i]) }
        return out
    }

    public static func cos(_ x: [Float]) -> [Float] {
        var out = x
        for i in 0..<out.count { out[i] = Foundation.cos(x[i]) }
        return out
    }
}

// MARK: - Double precision (the waveform column engine)

public typealias vDSP_biquad_SetupD = OpaquePointer

/// Coefficients of a biquad cascade, boxed behind the opaque setup handle.
private final class BiquadCascadeD {
    let sections: Int
    let coefficients: [Double]   // b0 b1 b2 a1 a2 per section (Apple's order; a0 is 1)

    init(coefficients: [Double], sections: Int) {
        self.coefficients = coefficients
        self.sections = sections
    }
}

public func vDSP_biquad_CreateSetupD(_ coeffs: UnsafePointer<Double>, _ M: vDSP_Length) -> vDSP_biquad_SetupD? {
    guard M > 0 else { return nil }
    let box = BiquadCascadeD(coefficients: Array(UnsafeBufferPointer(start: coeffs, count: Int(M) * 5)), sections: Int(M))
    return OpaquePointer(Unmanaged.passRetained(box).toOpaque())
}

public func vDSP_biquad_DestroySetupD(_ setup: vDSP_biquad_SetupD) {
    Unmanaged<BiquadCascadeD>.fromOpaque(UnsafeRawPointer(setup)).release()
}

/// Cascaded direct-form-I biquads in Double. `Delay` holds 2 * M + 2 values like Apple's: the first section's
/// two previous inputs, then each section's two previous outputs; it carries the state between calls.
public func vDSP_biquadD(_ Setup: vDSP_biquad_SetupD,
                         _ Delay: UnsafeMutablePointer<Double>,
                         _ X: UnsafePointer<Double>, _ IX: vDSP_Stride,
                         _ Y: UnsafeMutablePointer<Double>, _ IY: vDSP_Stride,
                         _ N: vDSP_Length) {
    let box = Unmanaged<BiquadCascadeD>.fromOpaque(UnsafeRawPointer(Setup)).takeUnretainedValue()
    let sections = box.sections
    box.coefficients.withUnsafeBufferPointer { c in
        for n in 0..<Int(N) {
            var v = X[n * IX]
            // Input history of the current section before this sample: the first section's own
            // (Delay[0], Delay[1]); a later section's is the previous section's old output history.
            var x1 = Delay[0]
            var x2 = Delay[1]
            Delay[1] = Delay[0]
            Delay[0] = v
            for s in 0..<sections {
                let k = s * 5
                let y1 = Delay[2 + 2 * s]
                let y2 = Delay[3 + 2 * s]
                let y = c[k] * v + c[k + 1] * x1 + c[k + 2] * x2 - c[k + 3] * y1 - c[k + 4] * y2
                Delay[3 + 2 * s] = y1
                Delay[2 + 2 * s] = y
                x1 = y1
                x2 = y2
                v = y
            }
            Y[n * IY] = v
        }
    }
}

public func vDSP_vspdp(_ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
                       _ C: UnsafeMutablePointer<Double>, _ IC: vDSP_Stride,
                       _ N: vDSP_Length) {
    for n in 0..<Int(N) { C[n * IC] = Double(A[n * IA]) }
}

public func vDSP_svesqD(_ A: UnsafePointer<Double>, _ IA: vDSP_Stride,
                        _ C: UnsafeMutablePointer<Double>, _ N: vDSP_Length) {
    var sum = 0.0
    for n in 0..<Int(N) { let v = A[n * IA]; sum += v * v }
    C.pointee = sum
}

public func vDSP_maxmgvD(_ A: UnsafePointer<Double>, _ IA: vDSP_Stride,
                         _ C: UnsafeMutablePointer<Double>, _ N: vDSP_Length) {
    var best = 0.0
    for n in 0..<Int(N) { best = max(best, abs(A[n * IA])) }
    C.pointee = best
}

#endif
