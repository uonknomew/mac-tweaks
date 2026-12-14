import Accelerate

// Low-end spectral flux (SuperFlux style): 2048-point FFT every 5 ms over 20-600 Hz, log magnitudes, and for each bin
// how much it rose versus 10 ms ago (compared with the max of its neighbours, so a gliding 808 doesn't count as new
// notes all the time). A new 808 note or a distorted uptempo kick lights up new bins even when the overall loudness
// stays flat, which is where a plain loudness detector misses them.
final class LowFlux {
    let n = 2048
    let hop: Int
    let nb: Int
    let setup: FFTSetup
    var ring: [Float]
    var widx = 0, since = 0
    let win: [Float]
    var frame: [Float], re: [Float], im: [Float]
    var hist: [[Float]]           // last 3 log spectra (band bins)
    let weight: [Float]
    var level: Float = -120      // band level of the latest frame (dB)

    init(sampleRate fs: Double) {
        hop = max(32, Int(fs / 200))
        let binHz = fs / Double(n)
        nb = max(4, Int(600 / binHz))
        setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
        ring = Array(repeating: 0, count: n)
        win = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        frame = Array(repeating: 0, count: n); re = Array(repeating: 0, count: n / 2); im = Array(repeating: 0, count: n / 2)
        hist = Array(repeating: Array(repeating: -120, count: nb + 2), count: 3)
        // sub / kick body counts fully, low mids (snare body, kick click) less
        weight = (0..<(nb + 2)).map { k in let f = Double(k) * binHz; return f < 25 ? 0 : (f < 180 ? 1 : 0.45) }
    }
    deinit { vDSP_destroy_fftsetup(setup) }

    // returns a flux value every 5 ms, else nil
    func push(_ x: Float) -> Float? {
        ring[widx] = x; widx = (widx + 1) % n; since += 1
        if since < hop { return nil }
        since = 0
        // oldest → newest, windowed
        let tail = n - widx
        ring.withUnsafeBufferPointer { r in
            frame.withUnsafeMutableBufferPointer { f in
                for i in 0..<tail { f[i] = r[widx + i] }
                for i in 0..<widx { f[tail + i] = r[i] }
            }
        }
        vDSP.multiply(frame, win, result: &frame)
        var spec = [Float](repeating: -120, count: nb + 2)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ctoz($0, 2, &sc, 1, vDSP_Length(n / 2)) }
                }
                vDSP_fft_zrip(setup, &sc, 1, 11, FFTDirection(FFT_FORWARD))
                var sum: Float = 0
                for k in 1...nb {
                    let m = rp[k] * rp[k] + ip[k] * ip[k]
                    sum += m
                    spec[k] = 10 * log10f(m + 1e-9)
                }
                level = 10 * log10f(sum + 1e-9)
            }
        }
        let top = spec[1...nb].max() ?? -120
        for k in 1...nb { spec[k] = max(spec[k], top - 70) }   // ignore bins far below the loudest (noise floor)
        let ref = hist[0]                                     // 2 frames (10 ms) ago
        var flux: Float = 0
        for k in 1...nb {
            let r = max(ref[k - 1], ref[k], ref[k + 1])
            let d = spec[k] - r
            if d > 0 { flux += d * weight[k] }
        }
        hist.removeFirst(); hist.append(spec)
        return flux
    }
}
