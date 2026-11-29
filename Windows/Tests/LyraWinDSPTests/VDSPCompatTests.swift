#if os(Windows)
import XCTest
@testable import LyraWinAudio

// Regression tests for the Accelerate stand-in (Sources/LyraDSP/Windows/VDSPCompat.swift): every function is
// checked against a naive Double reference that spells out Apple's documented semantics, including the
// argument-order and scaling traps (vsub, the 2x real FFT, the Hann normalisations).

private struct Rng {
    var state: UInt64
    mutating func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Int64(bitPattern: state >> 11) % 2_000_001) / 1_000_000 - 1 // [-1, 1]
    }
    mutating func array(_ n: Int) -> [Float] { (0..<n).map { _ in next() } }
}

final class VDSPFFTTests: XCTestCase {

    /// X[k] = sum x[n] e^{-2 pi i k n / N}
    private func naiveDFT(_ x: [Float]) -> (re: [Double], im: [Double]) {
        let n = x.count
        var re = [Double](repeating: 0, count: n / 2 + 1)
        var im = re
        for k in 0...(n / 2) {
            var sr = 0.0, si = 0.0
            for j in 0..<n {
                let angle = -2.0 * Double.pi * Double(k) * Double(j) / Double(n)
                sr += Double(x[j]) * cos(angle)
                si += Double(x[j]) * sin(angle)
            }
            re[k] = sr
            im[k] = si
        }
        return (re, im)
    }

    /// Packs 2^log2n real samples into split-complex storage with the given element stride (even samples
    /// to realp, odd to imagp), runs `body`, and unpacks.
    private func withSplit(_ x: [Float], stride s: Int, _ body: (inout DSPSplitComplex) -> Void) -> (re: [Float], im: [Float]) {
        let m = x.count / 2
        var re = [Float](repeating: -7, count: m * s)
        var im = [Float](repeating: -7, count: m * s)
        for k in 0..<m { re[k * s] = x[2 * k]; im[k * s] = x[2 * k + 1] }
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                body(&split)
            }
        }
        return ((0..<m).map { re[$0 * s] }, (0..<m).map { im[$0 * s] })
    }

    func testForwardMatchesNaiveDFTTimesTwoForAllSizes() throws {
        let setup = try XCTUnwrap(vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)))
        defer { vDSP_destroy_fftsetup(setup) }
        var rng = Rng(state: 42)
        for log2n in 1...12 {
            let n = 1 << log2n
            let x = rng.array(n)
            let reference = naiveDFT(x)
            let packed = withSplit(x, stride: 1) { split in
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(kFFTDirection_Forward))
            }
            let scale = max(1.0, reference.re.map(abs).max()!, reference.im.map(abs).max()!)
            let tolerance = 3e-5 * scale
            // DC in realp[0], Nyquist in imagp[0]; both doubled.
            XCTAssertEqual(Double(packed.re[0]), 2 * reference.re[0], accuracy: tolerance, "DC, log2n \(log2n)")
            XCTAssertEqual(Double(packed.im[0]), 2 * reference.re[n / 2], accuracy: tolerance, "Nyquist, log2n \(log2n)")
            for k in 1..<(n / 2) {
                XCTAssertEqual(Double(packed.re[k]), 2 * reference.re[k], accuracy: tolerance, "re[\(k)], log2n \(log2n)")
                XCTAssertEqual(Double(packed.im[k]), 2 * reference.im[k], accuracy: tolerance, "im[\(k)], log2n \(log2n)")
            }
        }
    }

    func testForwardInverseRoundTripScalesByTwoN() throws {
        let setup = try XCTUnwrap(vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)))
        defer { vDSP_destroy_fftsetup(setup) }
        var rng = Rng(state: 7)
        for log2n in 1...12 {
            let n = 1 << log2n
            let x = rng.array(n)
            let out = withSplit(x, stride: 1) { split in
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(kFFTDirection_Forward))
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(kFFTDirection_Inverse))
            }
            let scale = Float(2 * n)
            for k in 0..<(n / 2) {
                XCTAssertEqual(out.re[k] / scale, x[2 * k], accuracy: 2e-5, "even sample \(k), log2n \(log2n)")
                XCTAssertEqual(out.im[k] / scale, x[2 * k + 1], accuracy: 2e-5, "odd sample \(k), log2n \(log2n)")
            }
        }
    }

    func testNonUnitStrideMatchesUnitStrideAndLeavesGapsAlone() throws {
        let setup = try XCTUnwrap(vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2)))
        defer { vDSP_destroy_fftsetup(setup) }
        var rng = Rng(state: 99)
        for log2n in [1, 2, 5, 8, 10] {
            let x = rng.array(1 << log2n)
            let unit = withSplit(x, stride: 1) { split in
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(kFFTDirection_Forward))
            }
            for stride in [2, 3] {
                let m = x.count / 2
                var re = [Float](repeating: -7, count: m * stride)
                var im = [Float](repeating: -7, count: m * stride)
                for k in 0..<m { re[k * stride] = x[2 * k]; im[k * stride] = x[2 * k + 1] }
                re.withUnsafeMutableBufferPointer { r in
                    im.withUnsafeMutableBufferPointer { i in
                        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                        vDSP_fft_zrip(setup, &split, vDSP_Stride(stride), vDSP_Length(log2n), FFTDirection(kFFTDirection_Forward))
                    }
                }
                for k in 0..<m {
                    XCTAssertEqual(re[k * stride], unit.re[k], accuracy: 1e-6, "stride \(stride) re[\(k)] log2n \(log2n)")
                    XCTAssertEqual(im[k * stride], unit.im[k], accuracy: 1e-6, "stride \(stride) im[\(k)] log2n \(log2n)")
                    for gap in 1..<stride where k * stride + gap < re.count {
                        XCTAssertEqual(re[k * stride + gap], -7, "the stride gap must not be touched")
                        XCTAssertEqual(im[k * stride + gap], -7, "the stride gap must not be touched")
                    }
                }
            }
        }
    }

    func testCtozDeinterleavesWithStrides() {
        // Four complex numbers (1,2) (3,4) (5,6) (7,8) as interleaved floats.
        var complexes: [DSPComplex] = []
        for k in 0..<4 {
            let real = Float(2 * k + 1)
            let imag = Float(2 * k + 2)
            complexes.append(DSPComplex(real: real, imag: imag))
        }
        var re = [Float](repeating: 0, count: 4)
        var im = [Float](repeating: 0, count: 4)
        complexes.withUnsafeBufferPointer { c in
            re.withUnsafeMutableBufferPointer { r in
                im.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    vDSP_ctoz(c.baseAddress!, 2, &split, 1, 4)
                }
            }
        }
        XCTAssertEqual(re, [1, 3, 5, 7])
        XCTAssertEqual(im, [2, 4, 6, 8])

        // Input stride 4 floats (every other complex), output stride 2.
        var re2 = [Float](repeating: -1, count: 8)
        var im2 = [Float](repeating: -1, count: 8)
        complexes.withUnsafeBufferPointer { c in
            re2.withUnsafeMutableBufferPointer { r in
                im2.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    vDSP_ctoz(c.baseAddress!, 4, &split, 2, 2)
                }
            }
        }
        XCTAssertEqual(re2, [1, -1, 5, -1, -1, -1, -1, -1])
        XCTAssertEqual(im2, [2, -1, 6, -1, -1, -1, -1, -1])
    }
}

final class VDSPArithmeticTests: XCTestCase {

    func testVsubSubtractsTheFirstPointerFromTheSecond() {
        // Apple: vDSP_vsub(B, IB, A, IA, C, IC, N) computes C = A - B.
        let first: [Float] = [1, 2, 3, 4]
        let second: [Float] = [10, 20, 30, 40]
        var c = [Float](repeating: 0, count: 4)
        vDSP_vsub(first, 1, second, 1, &c, 1, 4)
        XCTAssertEqual(c, [9, 18, 27, 36], "C = second - first")
        // Strided (the generic path), mixed strides.
        let strided: [Float] = [1, 99, 2, 99, 3, 99]
        var d = [Float](repeating: 0, count: 3)
        vDSP_vsub(strided, 2, second, 1, &d, 1, 3)
        XCTAssertEqual(d, [9, 18, 27])
        var e = [Float](repeating: -1, count: 6)
        vDSP_vsub(first, 1, second, 1, &e, 2, 3)
        XCTAssertEqual(e, [9, -1, 18, -1, 27, -1])
    }

    func testVsubLongVectorsUseTheFastPathCorrectly() {
        var rng = Rng(state: 5)
        let a = rng.array(1003), b = rng.array(1003)
        var c = [Float](repeating: 0, count: 1003)
        vDSP_vsub(b, 1, a, 1, &c, 1, 1003)
        for i in 0..<1003 { XCTAssertEqual(c[i], a[i] - b[i]) }
    }

    func testVmulVaddVsmulVthres() {
        var rng = Rng(state: 11)
        let n = 515
        let a = rng.array(n), b = rng.array(n)
        var out = [Float](repeating: 0, count: n)
        vDSP_vmul(a, 1, b, 1, &out, 1, vDSP_Length(n))
        for i in 0..<n { XCTAssertEqual(out[i], a[i] * b[i]) }
        vDSP_vadd(a, 1, b, 1, &out, 1, vDSP_Length(n))
        for i in 0..<n { XCTAssertEqual(out[i], a[i] + b[i]) }
        var scalar: Float = 0.37
        vDSP_vsmul(a, 1, &scalar, &out, 1, vDSP_Length(n))
        for i in 0..<n { XCTAssertEqual(out[i], a[i] * 0.37) }
        // strided vmul reads every other element of each input and writes every third output
        var strided = [Float](repeating: -9, count: 3 * 10)
        vDSP_vmul(a, 2, b, 2, &strided, 3, 10)
        for i in 0..<10 {
            XCTAssertEqual(strided[3 * i], a[2 * i] * b[2 * i])
            XCTAssertEqual(strided[3 * i + 1], -9)
        }
        var threshold: Float = 0.25
        vDSP_vthres(a, 1, &threshold, &out, 1, vDSP_Length(n))
        for i in 0..<n { XCTAssertEqual(out[i], a[i] >= 0.25 ? a[i] : 0) }
    }

    func testZvabsAndZvmags() {
        var re: [Float] = [3, 0, -5], im: [Float] = [4, 2, 12]
        var mags = [Float](repeating: 0, count: 3), squares = [Float](repeating: 0, count: 3)
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_zvabs(&split, 1, &mags, 1, 3)
                vDSP_zvmags(&split, 1, &squares, 1, 3)
            }
        }
        XCTAssertEqual(mags, [5, 2, 13])
        XCTAssertEqual(squares, [25, 4, 169])
    }
}

final class VDSPReductionTests: XCTestCase {

    private let sizes = [0, 1, 2, 7, 8, 9, 15, 16, 17, 100, 1000, 4097]

    private func check(_ name: String, _ got: Float, _ want: Double, count: Int, line: UInt = #line) {
        // Float accumulation: the error grows with the number of terms; compare against the Double reference.
        let tolerance = 1e-5 * max(1.0, abs(want)) + 2e-6 * Double(count)
        XCTAssertEqual(Double(got), want, accuracy: tolerance, "\(name), n = \(count)", line: line)
    }

    func testSumsAndMeansAtUnitAndNonUnitStride() {
        var rng = Rng(state: 3)
        for n in sizes {
            let x = rng.array(n)
            let sum = x.reduce(0.0) { $0 + Double($1) }
            let squares = x.reduce(0.0) { $0 + Double($1) * Double($1) }
            var r: Float = -1
            x.withUnsafeBufferPointer { p in
                vDSP_sve(p.baseAddress ?? UnsafePointer(bitPattern: 8)!, 1, &r, vDSP_Length(n))
                check("sve", r, sum, count: n)
                vDSP_svesq(p.baseAddress ?? UnsafePointer(bitPattern: 8)!, 1, &r, vDSP_Length(n))
                check("svesq", r, squares, count: n)
                vDSP_meanv(p.baseAddress ?? UnsafePointer(bitPattern: 8)!, 1, &r, vDSP_Length(n))
                check("meanv", r, n > 0 ? sum / Double(n) : 0, count: n)
                vDSP_measqv(p.baseAddress ?? UnsafePointer(bitPattern: 8)!, 1, &r, vDSP_Length(n))
                check("measqv", r, n > 0 ? squares / Double(n) : 0, count: n)
                vDSP_rmsqv(p.baseAddress ?? UnsafePointer(bitPattern: 8)!, 1, &r, vDSP_Length(n))
                check("rmsqv", r, n > 0 ? (squares / Double(n)).squareRoot() : 0, count: n)
            }
            // The same values read through stride 3 must give the same answers (the generic path).
            var spread = [Float](repeating: 123, count: max(1, 3 * n))
            for i in 0..<n { spread[3 * i] = x[i] }
            spread.withUnsafeBufferPointer { p in
                vDSP_sve(p.baseAddress!, 3, &r, vDSP_Length(n))
                check("sve stride 3", r, sum, count: n)
                vDSP_svesq(p.baseAddress!, 3, &r, vDSP_Length(n))
                check("svesq stride 3", r, squares, count: n)
                vDSP_meanv(p.baseAddress!, 3, &r, vDSP_Length(n))
                check("meanv stride 3", r, n > 0 ? sum / Double(n) : 0, count: n)
                vDSP_rmsqv(p.baseAddress!, 3, &r, vDSP_Length(n))
                check("rmsqv stride 3", r, n > 0 ? (squares / Double(n)).squareRoot() : 0, count: n)
            }
        }
    }

    func testDotProduct() {
        var rng = Rng(state: 17)
        for n in sizes {
            let a = rng.array(n), b = rng.array(n)
            var want = 0.0
            for i in 0..<n { want += Double(a[i]) * Double(b[i]) }
            var r: Float = -1
            let dummy: [Float] = [0]
            a.withUnsafeBufferPointer { pa in
                b.withUnsafeBufferPointer { pb in
                    vDSP_dotpr(pa.baseAddress ?? dummy.withUnsafeBufferPointer { $0.baseAddress! },
                               1, pb.baseAddress ?? dummy.withUnsafeBufferPointer { $0.baseAddress! }, 1, &r, vDSP_Length(n))
                }
            }
            check("dotpr", r, want, count: n)
            // mixed strides
            var spread = [Float](repeating: 55, count: max(1, 2 * n))
            for i in 0..<n { spread[2 * i] = b[i] }
            a.withUnsafeBufferPointer { pa in
                spread.withUnsafeBufferPointer { pb in
                    vDSP_dotpr(pa.baseAddress ?? dummy.withUnsafeBufferPointer { $0.baseAddress! }, 1, pb.baseAddress!, 2, &r, vDSP_Length(n))
                }
            }
            check("dotpr mixed stride", r, want, count: n)
        }
    }

    func testMaxMagnitude() {
        var rng = Rng(state: 23)
        for n in sizes where n > 0 {
            var x = rng.array(n)
            x[n / 2] = -1.5 // the largest magnitude is negative
            var r: Float = 0
            vDSP_maxmgv(x, 1, &r, vDSP_Length(n))
            XCTAssertEqual(r, 1.5, "n = \(n)")
            var spread = [Float](repeating: 0.1, count: 2 * n)
            for i in 0..<n { spread[2 * i] = x[i] }
            vDSP_maxmgv(spread, 2, &r, vDSP_Length(n))
            XCTAssertEqual(r, 1.5, "stride 2, n = \(n)")
        }
        var r: Float = 5
        vDSP_maxmgv([1], 1, &r, 0)
        XCTAssertEqual(r, 0, "empty input gives 0")
    }

    func testFastPathsAgreeWithTheScalarReferenceOnLongAudioBlocks() {
        // The TimeStretch usage: dot products and energies over a few thousand samples.
        var rng = Rng(state: 31)
        let n = 4096 + 5
        let a = rng.array(n), b = rng.array(n)
        var scalarDot: Float = 0, scalarEnergy: Float = 0
        for i in 0..<n { scalarDot += a[i] * b[i]; scalarEnergy += a[i] * a[i] }
        var dot: Float = 0, energy: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(n))
        vDSP_svesq(a, 1, &energy, vDSP_Length(n))
        XCTAssertEqual(dot, scalarDot, accuracy: 1e-3)
        XCTAssertEqual(energy, scalarEnergy, accuracy: 1e-3)
    }
}

final class VDSPWindowAndDecimationTests: XCTestCase {

    private func hann(_ n: Int, weight: Double) -> [Double] {
        (0..<n).map { weight * (1 - cos(2 * Double.pi * Double($0) / Double(n))) }
    }

    func testHannDenormNormAndHalfWindow() {
        for n in [8, 9, 64, 1024] {
            var w = [Float](repeating: 0, count: n)
            vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_DENORM))
            let denorm = hann(n, weight: 0.5)
            for i in 0..<n { XCTAssertEqual(Double(w[i]), denorm[i], accuracy: 1e-6, "DENORM n = \(n) i = \(i)") }
            XCTAssertEqual(w[0], 0)

            vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
            let norm = hann(n, weight: 0.8165)
            for i in 0..<n { XCTAssertEqual(Double(w[i]), norm[i], accuracy: 1e-6, "NORM n = \(n) i = \(i)") }

            // HALF: only the first (n + 1) / 2 points are produced; the rest of the buffer is untouched.
            var half = [Float](repeating: 99, count: n)
            vDSP_hann_window(&half, vDSP_Length(n), Int32(vDSP_HALF_WINDOW | vDSP_HANN_DENORM))
            let produced = (n + 1) / 2
            for i in 0..<produced { XCTAssertEqual(Double(half[i]), denorm[i], accuracy: 1e-6, "HALF n = \(n) i = \(i)") }
            for i in produced..<n { XCTAssertEqual(half[i], 99, "HALF must not write past (n + 1) / 2, n = \(n) i = \(i)") }

            var halfNorm = [Float](repeating: 99, count: n)
            vDSP_hann_window(&halfNorm, vDSP_Length(n), Int32(vDSP_HALF_WINDOW | vDSP_HANN_NORM))
            for i in 0..<produced { XCTAssertEqual(Double(halfNorm[i]), norm[i], accuracy: 1e-6) }
            for i in produced..<n { XCTAssertEqual(halfNorm[i], 99) }
        }
    }

    func testDesampIsAFirFilterWithDecimation() {
        // C[n] = sum_p A[n * DF + p] * F[p]
        let a: [Float] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        let f: [Float] = [0.5, -1, 2]
        for decimation in [1, 2, 3] {
            let outCount = 4
            var c = [Float](repeating: 0, count: outCount)
            vDSP_desamp(a, vDSP_Stride(decimation), f, &c, vDSP_Length(outCount), vDSP_Length(f.count))
            for n in 0..<outCount {
                var want: Float = 0
                for p in 0..<f.count { want += a[n * decimation + p] * f[p] }
                XCTAssertEqual(c[n], want, accuracy: 1e-5, "decimation \(decimation), n = \(n)")
            }
        }
        // A long filter, as the analysers use it.
        var rng = Rng(state: 77)
        let signal = rng.array(2048 + 63), taps = rng.array(64)
        var out = [Float](repeating: 0, count: 2048)
        vDSP_desamp(signal, 1, taps, &out, 2048, 64)
        for n in stride(from: 0, to: 2048, by: 131) {
            var want = 0.0
            for p in 0..<64 { want += Double(signal[n + p]) * Double(taps[p]) }
            XCTAssertEqual(Double(out[n]), want, accuracy: 1e-4)
        }
    }
}
#endif
