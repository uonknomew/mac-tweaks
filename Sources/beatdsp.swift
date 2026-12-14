import Foundation
import Accelerate

// Turns raw audio into what the Spotify cover reacts to, 100 times a second:
//   bass  0...1  how loud the low end (35-140 Hz: kick drum, 808, sub bass) is right now, relative to this song's loud parts
//   kick  0...1  > 0 on the frame a bass hit starts (how hard it hit)
//   drop  true   when a drop is confirmed: the bass is back much louder than in the last few seconds after a breakdown;
//         dropAgo = how long ago the hit that started it was (the page shows the flash that much earlier)
// Levels are normalised against a slowly falling peak, so quiet and loud songs move the same amount.
struct BeatDSP {
    struct Biquad {
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0, z1 = 0.0, z2 = 0.0
        init(lowpass f: Double, fs: Double, q: Double = 0.7071) { set(f, fs, q, low: true) }
        init(highpass f: Double, fs: Double, q: Double = 0.7071) { set(f, fs, q, low: false) }
        mutating func set(_ f: Double, _ fs: Double, _ q: Double, low: Bool) {
            let w = 2 * Double.pi * f / fs, c = cos(w), al = sin(w) / (2 * q), a0 = 1 + al
            if low { b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0; b2 = b0 } else { b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0; b2 = b0 }
            a1 = -2 * c / a0; a2 = (1 - al) / a0
        }
        @inline(__always) mutating func run(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    struct Frame { var bass: Double; var kick: Double; var drop: Bool; var dropAgo: Double; var loud: Double }

    let fs: Double
    let hop: Int
    var lp1: Biquad, lp2: Biquad, hp: Biquad
    var acc = 0, envB = 1e-9, envF = 1e-9
    let envA: Double
    var t = 0.0
    var hiB = -60.0, hiF = -60.0
    var lastKick = -1.0, lastDrop = -100.0
    var shortB = -60.0, longB = -60.0
    var lull = 0.0
    // onsets from the low-end spectral flux (200 per second)
    let flux: LowFlux
    let fdt: Double
    var fh: [Float] = Array(repeating: 0, count: 80)     // last 0.4 s of flux
    var f1: Float = 0, f2: Float = 0                      // previous two flux values (peak picking)
    var fmax: Float = 1
    var pendingKick = 0.0
    static var kSD: Float = 2.2, kFrac: Float = 0.12   // onset threshold: mean + kSD*sd of the last 0.4 s, and kFrac of the recent strongest hit

    init(sampleRate: Double) {
        fs = sampleRate
        hop = max(64, Int(sampleRate / 100))
        lp1 = Biquad(lowpass: 140, fs: sampleRate)
        lp2 = Biquad(lowpass: 140, fs: sampleRate)
        hp = Biquad(highpass: 35, fs: sampleRate)
        envA = 1 - exp(-1 / (0.015 * sampleRate))   // 15 ms power envelope: smooth over a bass cycle, still sharp for kicks
        flux = LowFlux(sampleRate: sampleRate)
        fdt = Double(flux.hop) / sampleRate
    }

    // feed mono samples; calls `out` once per 10 ms frame
    mutating func push(_ x: Float, _ out: (Frame) -> Void) {
        let v = Double(x)
        let b = hp.run(lp2.run(lp1.run(v)))
        envB += (b * b - envB) * envA
        envF += (v * v - envF) * envA
        if let f = flux.push(x) { onset(f) }
        acc += 1
        if acc >= hop { out(frame()); acc = 0 }
    }

    // peak picking on the flux: a local maximum clearly above the last 0.4 s (mean + 1.4 sd) and above 12 % of the
    // song's recent strongest hit. 45 ms minimum gap so 808 rolls (1/32 notes) still register one by one.
    mutating func onset(_ f: Float) {
        let c = f1
        var mean: Float = 0, sq: Float = 0
        vDSP_meanv(fh, 1, &mean, vDSP_Length(fh.count))
        vDSP_measqv(fh, 1, &sq, vDSP_Length(fh.count))
        let sd = sqrtf(max(0, sq - mean * mean))
        let thr = max(mean + BeatDSP.kSD * sd, fmax * BeatDSP.kFrac, 8)
        let bdb = 10 * log10(envB + 1e-12)
        if c > f2 && c >= f && c > thr && t - lastKick > 0.045 && bdb > hiB - 30 && bdb > -70 {
            let k = Double(min(1, max(0.2, (c - thr) / max(1, fmax * 0.6) + 0.3)))
            pendingKick = max(pendingKick, k)
            lastKick = t
        }
        fmax = max(min(c, fmax * 2 + 20), fmax * Float(exp(-fdt / 3)))   // one huge first hit after silence can't mute the next seconds
        fh.removeFirst(); fh.append(f)
        f2 = f1; f1 = f
    }

    mutating func frame() -> Frame {
        let dt = Double(hop) / fs
        t += dt
        let bdb = 10 * log10(envB + 1e-12)
        let fdb = 10 * log10(envF + 1e-12)
        // loud reference: jumps up with the music, sinks 0.6 dB/s (a 20 s breakdown still reads as quiet), floor -60 dB
        hiB = max(bdb, hiB - 0.6 * dt, -60)
        hiF = max(fdb, hiF - 0.6 * dt, -60)
        let silent = fdb < -60
        let bass = silent ? 0 : min(1, max(0, (bdb - (hiB - 26)) / 26))
        let loud = silent ? 0 : min(1, max(0, (fdb - (hiF - 30)) / 30))
        let kick = silent ? 0 : pendingKick
        pendingKick = 0

        // drop: the bass slams back in after a breakdown / build-up. `lull` counts seconds of weak bass (decays slowly
        // while the bass is back), so one loud boom in the middle of a chorus is not a drop. Usually caught at the hit
        // itself (onset); this slower check catches drops that swell in without a clear first hit.
        shortB += (bdb - shortB) * min(1, dt / 0.25)
        longB += (bdb - longB) * min(1, dt / 6)
        if shortB < hiB - 18 { lull = min(6, lull + dt) } else { lull = max(0, lull - dt * 0.3) }
        var drop = false, ago = 0.0
        if lull > 1.5 && shortB > hiB - 15 && shortB - longB > 10 && t - lastDrop > 8 && !silent {
            drop = true; lastDrop = t; lull = 0
            // confirmed ~0.3 s in; date it back to the hit that started it so the flash lands on that hit
            if t - lastKick < 0.6 { ago = t - lastKick }
        }
        return Frame(bass: bass, kick: kick, drop: drop, dropAgo: ago, loud: loud)
    }
}
