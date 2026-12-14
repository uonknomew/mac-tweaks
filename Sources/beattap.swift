import Cocoa
import CoreAudio
import AudioToolbox
import Network

// MARK: - Spotify beat stream
// Taps ONLY Spotify's own audio output (Core Audio process tap, macOS 14.2+; nothing else is captured, Spotify keeps
// playing normally), runs it through BeatDSP and streams bass / kick / drop 100x a second as server-sent events on
// 127.0.0.1:47821/beat for the Spicetify cover. The tap only exists while the page is connected (it connects while
// music plays), so the audio hardware isn't kept awake otherwise. Needs "System Audio Recording" (asked on first use).
final class SpotifyBeat {
    var clients: [NWConnection] = []
    var tapID = AudioObjectID(kAudioObjectUnknown)
    var aggID = AudioObjectID(kAudioObjectUnknown)
    var procID: AudioDeviceIOProcID?
    var procs: [AudioObjectID] = []
    var outUID = ""
    var latency = 0.0
    var timer: Timer?
    let q = DispatchQueue(label: "mactweaks.beat", qos: .userInteractive)
    var dsp: BeatDSP?          // touched only on q
    var channels = 2
    var sampleRate = 48000.0
    var failed = ""

    func add(_ c: NWConnection) {
        clients.append(c)
        sync()
        hello(c)
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.sync() } }
    }

    func remove(_ c: NWConnection) {
        clients.removeAll { $0 === c }
        if clients.isEmpty { stop(); timer?.invalidate(); timer = nil }
    }

    func hello(_ c: NWConnection) {
        let msg = "event: info\ndata: {\"latency\":\(String(format: "%.3f", latency)),\"running\":\(aggID != kAudioObjectUnknown),\"error\":\"\(failed)\"}\n\n"
        c.send(content: msg.data(using: .utf8)!, completion: .contentProcessed { _ in })
    }

    // (re)build the tap when Spotify's audio processes or the output device change
    func sync() {
        guard !clients.isEmpty else { return }
        guard #available(macOS 14.2, *) else { failed = "needs macOS 14.2"; return }
        let p = spotifyProcessObjects()
        let u = defaultOutputUID()
        if p == procs && u == outUID && (aggID != kAudioObjectUnknown || p.isEmpty) { return }
        stop()
        procs = p; outUID = u
        guard !p.isEmpty, !u.isEmpty else { return }
        start()
        for c in clients { hello(c) }
    }

    @available(macOS 14.2, *)
    func start() {
        let desc = CATapDescription(stereoMixdownOfProcesses: procs)
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        desc.name = "Mac Tweaks Spotify beat"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { failed = "tap \(err)"; mtlog("beat: create tap failed \(err)"); return }
        tapID = tap
        var fmt = AudioStreamBasicDescription()
        var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(tap, &a, 0, nil, &sz, &fmt)
        let rate = fmt.mSampleRate > 0 ? fmt.mSampleRate : 48000
        channels = max(1, Int(fmt.mChannelsPerFrame))
        sampleRate = rate
        let d: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mac Tweaks beat",
            kAudioAggregateDeviceUIDKey: "com.uonknomew.mactweaks.beat." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(d as CFDictionary, &agg)
        guard err == noErr else { failed = "aggregate \(err)"; mtlog("beat: aggregate failed \(err)"); stop(); return }
        aggID = agg
        q.sync { dsp = BeatDSP(sampleRate: rate) }
        var pid: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&pid, agg, q) { [weak self] _, input, inTime, _, _ in self?.process(input, inTime) }
        guard err == noErr, let pid = pid else { failed = "ioproc \(err)"; mtlog("beat: ioproc failed \(err)"); stop(); return }
        procID = pid
        err = AudioDeviceStart(agg, pid)
        guard err == noErr else { failed = "start \(err)"; mtlog("beat: start failed \(err)"); stop(); return }
        latency = outputLatency()
        failed = ""
        mtlog("beat: tapping \(procs.count) Spotify process(es) at \(Int(rate)) Hz, output latency \(Int(latency * 1000)) ms")
    }

    func stop() {
        if let pid = procID, aggID != kAudioObjectUnknown { AudioDeviceStop(aggID, pid); AudioDeviceDestroyIOProcID(aggID, pid) }
        procID = nil
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID); aggID = AudioObjectID(kAudioObjectUnknown) }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tapID) }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        procs = []
    }

    // audio thread (q): mix to mono, run the detector, batch the 10 ms frames of this buffer into one message
    func process(_ input: UnsafePointer<AudioBufferList>, _ inTime: UnsafePointer<AudioTimeStamp>) {
        guard dsp != nil else { return }
        // wall-clock time (ms since 1970) of this buffer's first sample, from the audio clock: the page schedules every
        // frame from this stamp, so late or bunched delivery to Spotify's busy page can't shift the pulse
        let now = Date().timeIntervalSince1970
        var base = now
        if inTime.pointee.mFlags.contains(.hostTimeValid) {
            let host = inTime.pointee.mHostTime, mach = mach_absolute_time()
            let dSec = (Double(mach) - Double(host)) * SpotifyBeat.tick
            base = now - dSec
        }
        let rate = sampleRate
        var idx = 0
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var out = ""
        if abl.count == 1 {
            let b = abl[0]
            guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { return }
            let ch = max(1, Int(b.mNumberChannels))
            let n = Int(b.mDataByteSize) / 4 / ch
            for i in 0..<n {
                var s: Float = 0
                for c in 0..<ch { s += p[i * ch + c] }
                idx = i
                dsp!.push(s / Float(ch)) { out += line($0, base + Double(idx) / rate) }
            }
        } else if abl.count > 1 {
            let n = Int(abl[0].mDataByteSize) / 4
            for i in 0..<n {
                var s: Float = 0
                for b in abl { if let p = b.mData?.assumingMemoryBound(to: Float.self), Int(b.mDataByteSize) / 4 > i { s += p[i] } }
                idx = i
                dsp!.push(s / Float(abl.count)) { out += line($0, base + Double(idx) / rate) }
            }
        }
        if out.isEmpty { return }
        let data = out.data(using: .utf8)!
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            for c in self.clients { c.send(content: data, completion: .contentProcessed { _ in }) }
        }
    }

    // "data: bass kick drop loud dropAgoMs epochMs" (epochMs = when that audio left Spotify, before output latency)
    func line(_ f: BeatDSP.Frame, _ at: Double) -> String {
        "data: " + String(format: "%.3f %.2f %d %.3f %d %.1f", f.bass, f.kick, f.drop ? 1 : 0, f.loud, Int(f.dropAgo * 1000), at * 1000) + "\n\n"
    }

    static let tick: Double = { var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); return Double(tb.numer) / Double(tb.denom) / 1e9 }()

    // MARK: Core Audio lookups
    func spotifyProcessObjects() -> [AudioObjectID] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz) == noErr, sz > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(sz) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz, &ids) == noErr else { return [] }
        return ids.filter { (stringProp($0, kAudioProcessPropertyBundleID) ?? "").hasPrefix("com.spotify.client") }.sorted()
    }

    func stringProp(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &sz, &cf) == noErr, let s = cf else { return nil }
        return s.takeRetainedValue() as String
    }

    func defaultOutputDevice() -> AudioDeviceID {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = AudioDeviceID(0)
        var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz, &dev)
        return dev
    }

    func defaultOutputUID() -> String {
        let dev = defaultOutputDevice()
        return dev == 0 ? "" : (stringProp(dev, kAudioDevicePropertyDeviceUID) ?? "")
    }

    // how long after the tap sees a sample it comes out of the speakers / headphones (Bluetooth is ~0.15-0.25 s)
    func outputLatency() -> Double {
        let dev = defaultOutputDevice()
        func u32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32 {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var v: UInt32 = 0
            var sz = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(obj, &a, 0, nil, &sz, &v)
            return v
        }
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate: Float64 = 48000
        var sz = UInt32(MemoryLayout<Float64>.size)
        AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &rate)
        var frames = u32(dev, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput)
            + u32(dev, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput)
            + u32(dev, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeOutput)
        var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var ssz: UInt32 = 0
        if AudioObjectGetPropertyDataSize(dev, &sa, 0, nil, &ssz) == noErr, ssz >= 4 {
            var streams = [AudioStreamID](repeating: 0, count: Int(ssz) / 4)
            AudioObjectGetPropertyData(dev, &sa, 0, nil, &ssz, &streams)
            frames += u32(streams[0], kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal)
        }
        return Double(frames) / max(8000, rate)
    }
}
