import AppKit
import CoreAudio
import AudioToolbox
import Network

// MARK: - Lyric Card: the sung part, and off to the iPhone
// Spicetify's Lyric Card asks for the few seconds of the song that belong to the chosen lines while Spotify plays them:
//   GET  /clip            {"ok":true,"recording":false,"error":""}
//   POST /clip?ms=20000   records Spotify only (Core Audio process tap), answers with a WAV when ms have passed or on /clip-stop.
//                         X-Start = when the first sample left Spotify (ms since 1970). mute=1 keeps the speakers silent meanwhile.
//                         words=1: the card will ask when each word is sung.
//   POST /clip-words      when each word is sung, from what has been recorded so far or from the recording that just ended (see cardwords.swift)
//   POST /clip-stop       ends the recording early
//   POST /card?name=…     an MP4 body: saved in Downloads; airdrop=1 also opens AirDrop with it, link=… goes on the clipboard for the story.
//   POST /card?begin=1&…  puts a card online while its sound is still being recorded (body: length, the live card's data as JSON, the silent preview as MP4), answers with its id
//   POST /card?to=…&id=…  its second part (body: length, {"env": the beat}, the full MP4). to=link copies the link, to=phone makes the story on the iPhone (see cardshare.swift)
//   POST /card-drop?id=…  the recording was cancelled
//   POST /card-open?id=…  a card that is online already: to=link copies it, to=phone opens it on the iPhone
//   GET  /card            {"links":true,"step":"Putting it online…"}
// Nothing is kept: the recording lives in memory until it is handed to the page. Same Spotify-page-only check as the rest.
final class CardClip {
    static let maxMs = 120_000, maxUpload = 300 << 20
    private var tapID = AudioObjectID(kAudioObjectUnknown), aggID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let share = CardShare(), words = CardWords()
    private let q = DispatchQueue(label: "mactweaks.cardclip", qos: .userInitiated)
    // touched only on q
    private var samples: [Float] = [], startMs = 0.0, rate = 48000.0, limit = 0
    private var done: [Float] = []      // the last recording, kept for a moment so its words can still be asked for
    // touched only on main
    private var client: NWConnection?, cors = "", timer: Timer?
    private(set) var error = ""
    var recording: Bool { client != nil }

    // MARK: requests (main thread). Returns false when the path isn't ours.
    func handle(_ line: String, _ headers: (String) -> String?, body: Data, _ c: NWConnection, beat: SpotifyBeat, cors: String) -> Bool {
        let parts = line.split(separator: " "); guard parts.count > 1 else { return false }
        let url = URLComponents(string: String(parts[1])), method = parts[0]
        func arg(_ n: String) -> String? { url?.queryItems?.first { $0.name == n }?.value }
        switch (method, url?.path) {
        case ("GET", "/clip"):
            reply(c, 200, json(["ok": true, "recording": recording && aggID != kAudioObjectUnknown, "error": error]), cors)
        case ("POST", "/clip"):
            guard !recording else { reply(c, 409, json(["error": "Already recording."]), cors); return true }
            let ms = min(Self.maxMs, max(500, Int(arg("ms") ?? "") ?? 20_000))
            self.cors = cors; client = c; error = ""
            if arg("words") == "1" { words.warm() }
            watch(c); begin(ms, mute: arg("mute") == "1", beat: beat, tries: 12)
        case ("POST", "/clip-words"):
            let size = Int(headers("content-length") ?? "") ?? 0
            guard size > 0, size <= 200_000 else { reply(c, 413, Data(), cors); return true }
            receive(c, body, size) { [weak self] data in
                guard let self, let data, let ask = try? JSONDecoder().decode(CardWords.Ask.self, from: data), ask.ok else { self?.reply(c, 400, Data(), cors); return }
                let (sound, start, rate) = self.q.sync { (self.samples.isEmpty ? self.done : self.samples, self.startMs, self.rate) }
                guard start > 0, sound.count > Int(rate) else { self.reply(c, 409, self.json(["error": "Nothing recorded."]), cors); return }
                self.words.find(ask, sound, rate, start) { [weak self] found in
                    var out = found
                    if !out.isEmpty { out["start"] = start; out["head"] = Self.wav(Array(sound.prefix(Int(rate) * 8)), rate).base64EncodedString() }
                    self?.reply(c, 200, self?.json(out) ?? Data(), cors)
                }
            }
        case ("POST", "/clip-stop"):
            finish(); reply(c, 204, Data(), cors)
        case ("GET", "/card"):
            reply(c, 200, json(["links": share.ready, "story": CardShare.stories, "step": share.step]), cors)
        case ("POST", "/card-drop"):
            share.drop(arg("id") ?? ""); reply(c, 204, Data(), cors)
        case ("POST", "/card-open"):
            share.again(arg("id") ?? "", toPhone: arg("to") == "phone") { [weak self] in self?.answer($0, c, cors) }
        case ("POST", "/card"):
            let size = Int(headers("content-length") ?? "") ?? 0
            guard size > 0, size <= Self.maxUpload else { reply(c, 413, Data(), cors); return true }
            receive(c, body, size) { [weak self] data in
                guard let data else { c.cancel(); return }
                if arg("begin") != nil {
                    guard let (live, clip) = CardShare.unpack(data, CardShare.Live.self), live.ok, Self.isMP4(clip) else { self?.reply(c, 415, Data(), cors); return }
                    let card = CardShare.Card(live: live, title: arg("title") ?? "", artist: arg("artist") ?? "", lines: arg("lines") ?? "", uri: arg("uri") ?? "", name: Self.fileName(arg("name") ?? "Lyric card"))
                    self?.share.begin(clip, card) { [weak self] in self?.answer($0.map { CardShare.Answer(url: $0, phone: "") }, c, cors) }
                    return
                }
                if let to = arg("to") {
                    guard let (sung, video) = CardShare.unpack(data, CardShare.Sung.self), CardShare.Live.beat(sung.env), Self.isMP4(video) else { self?.reply(c, 415, Data(), cors); return }
                    self?.share.finish(arg("id") ?? "", sung, video, toPhone: to == "phone") { [weak self] in self?.answer($0, c, cors) }
                    return
                }
                self?.save(data, name: arg("name") ?? "Lyric card", airdrop: arg("airdrop") == "1", link: arg("link") ?? "", c, cors)
            }
        default: return false
        }
        return true
    }

    private func answer(_ r: Result<CardShare.Answer, Error>, _ c: NWConnection, _ cors: String) {
        switch r {
        case .success(let a): reply(c, 200, json(["url": a.url, "phone": a.phone, "note": a.note]), cors)
        case .failure(let e): mtlog("card link: \(e.localizedDescription)"); reply(c, 500, json(["error": e.localizedDescription]), cors)
        }
    }

    private func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }

    private func reply(_ c: NWConnection, _ code: Int, _ body: Data, _ cors: String, type: String = "application/json", extra: String = "") {
        let head = "HTTP/1.1 \(code) \(code < 400 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n\(cors)\(extra)Connection: close\r\n\r\n"
        c.send(content: head.data(using: .utf8)! + body, completion: .contentProcessed { _ in c.cancel() })
    }

    // the page went away (card closed): stop at once
    private func watch(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, err in
            guard let self, self.client === c else { return }
            if done || err != nil { self.client = nil; self.timer?.invalidate(); self.teardown(); self.words.drop(); c.cancel(); return }
            self.watch(c)
        }
    }

    // MARK: recording
    private func begin(_ ms: Int, mute: Bool, beat: SpotifyBeat, tries: Int) {
        guard let c = client else { return }
        guard #available(macOS 14.2, *) else { fail("Needs macOS 14.2 or newer."); return }
        let procs = beat.spotifyProcessObjects(), out = beat.defaultOutputUID()
        if procs.isEmpty || out.isEmpty {   // Spotify opens its audio only once it plays
            guard tries > 0 else { fail("Spotify isn't playing on this Mac."); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in if self?.client === c { self?.begin(ms, mute: mute, beat: beat, tries: tries - 1) } }
            return
        }
        let desc = CATapDescription(stereoMixdownOfProcesses: procs)
        desc.uuid = UUID(); desc.isPrivate = true; desc.name = "Mac Tweaks lyric card"
        desc.muteBehavior = mute ? .mutedWhenTapped : .unmuted
        var err = AudioHardwareCreateProcessTap(desc, &tapID)
        guard err == noErr else { fail("Couldn't listen to Spotify (tap \(err))."); return }
        var fmt = AudioStreamBasicDescription(), sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(tapID, &a, 0, nil, &sz, &fmt)
        let r = fmt.mSampleRate > 0 ? fmt.mSampleRate : 48000
        q.sync { samples = []; done = []; samples.reserveCapacity(Int(r) * 2 * ms / 1000); startMs = 0; rate = r; limit = Int(r * Double(ms) / 1000) * 2 }
        let d: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mac Tweaks lyric card",
            kAudioAggregateDeviceUIDKey: "com.uonknomew.mactweaks.card." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: out,
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: out]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        err = AudioHardwareCreateAggregateDevice(d as CFDictionary, &aggID)
        guard err == noErr else { fail("Couldn't listen to Spotify (device \(err))."); return }
        err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, q) { [weak self] _, input, time, _, _ in self?.take(input, time) }
        guard err == noErr, let procID else { fail("Couldn't listen to Spotify (io \(err))."); return }
        err = AudioDeviceStart(aggID, procID)
        guard err == noErr else { fail("Couldn't listen to Spotify (start \(err))."); return }
        timer = Timer.scheduledTimer(withTimeInterval: Double(ms) / 1000 + 0.3, repeats: false) { [weak self] _ in self?.finish() }
    }

    // q: keep stereo, whatever layout the tap delivers
    private func take(_ input: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>) {
        guard samples.count < limit else { return }
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = abl.first, let l = first.mData?.assumingMemoryBound(to: Float.self), first.mDataByteSize > 0 else { return }
        if startMs == 0 {
            var at = Date().timeIntervalSince1970
            if time.pointee.mFlags.contains(.hostTimeValid) { at -= (Double(mach_absolute_time()) - Double(time.pointee.mHostTime)) * SpotifyBeat.tick }
            startMs = at * 1000
        }
        let ch = max(1, Int(first.mNumberChannels)), n = Int(first.mDataByteSize) / 4 / ch
        if ch > 1 { for i in 0..<n { samples.append(l[i * ch]); samples.append(l[i * ch + 1]) } }
        else {
            let r = abl.count > 1 && abl[1].mDataByteSize >= first.mDataByteSize ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil
            for i in 0..<n { samples.append(l[i]); samples.append((r ?? l)[i]) }
        }
    }

    private func finish() {
        guard let c = client else { return }
        timer?.invalidate(); timer = nil
        teardown()
        client = nil
        let (wav, start, heard) = q.sync { () -> (Data, Double, Bool) in
            let w = Self.wav(samples, rate), heard = samples.contains { abs($0) > 1e-5 }
            done = samples; samples = []; return (w, startMs, heard)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.client == nil else { return }
            self.words.drop(); self.q.async { self.done = [] }
        }
        // without the permission macOS hands over silence instead of an error
        guard start > 0, heard else { error = "Mac Tweaks only heard silence. Allow it in System Settings > Privacy & Security > Screen & System Audio Recording, then try again."; mtlog("card clip: silence"); reply(c, 500, json(["error": error]), cors); return }
        reply(c, 200, wav, cors, type: "audio/wav", extra: "Access-Control-Expose-Headers: X-Start\r\nX-Start: \(String(format: "%.2f", start))\r\n")
    }

    private func fail(_ why: String) {
        error = why; mtlog("card clip: \(why)"); words.drop()
        teardown(); timer?.invalidate(); timer = nil
        if let c = client { client = nil; reply(c, 500, json(["error": why]), cors) }
    }

    private func teardown() {
        if let p = procID, aggID != kAudioObjectUnknown { AudioDeviceStop(aggID, p); AudioDeviceDestroyIOProcID(aggID, p) }
        procID = nil
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID); aggID = AudioObjectID(kAudioObjectUnknown) }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tapID) }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    /// 32-bit float stereo WAV
    static func wav(_ s: [Float], _ rate: Double) -> Data {
        var d = Data(capacity: 44 + s.count * 4)
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let bytes = s.count * 4, r = Int(rate)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(3); u16(2); u32(r); u32(r * 8); u16(8); u16(32)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        s.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    // MARK: the finished video
    private func receive(_ c: NWConnection, _ got: Data, _ size: Int, _ done: @escaping (Data?) -> Void) {
        if got.count >= size { done(got.prefix(size)); return }
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, end, err in
            guard let self, let data, err == nil else { done(nil); return }
            let all = got + data
            if end && all.count < size { done(nil); return }
            self.receive(c, all, size, done)
        }
    }

    static func isMP4(_ d: Data) -> Bool { d.count > 12 && d.dropFirst(4).prefix(4).elementsEqual(Array("ftyp".utf8)) }

    static func fileName(_ raw: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let s = raw.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return String((s.isEmpty ? "Lyric card" : s).prefix(120))
    }

    /// the project's own card page, which plays the card from the part after #
    static let cardPage = "https://uonknomew.github.io/Spotify-Tweaks-Mac/"

    private func save(_ data: Data, name: String, airdrop: Bool, link: String, _ c: NWConnection, _ cors: String) {
        // an MP4 starts with a "ftyp" box; anything else isn't a card
        guard Self.isMP4(data) else { reply(c, 415, Data(), cors); return }
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0], base = Self.fileName(name)
        var file = dir.appendingPathComponent(base + ".mp4"), n = 1
        while FileManager.default.fileExists(atPath: file.path) { n += 1; file = dir.appendingPathComponent("\(base) \(n).mp4") }
        do { try data.write(to: file, options: .atomic) } catch { reply(c, 500, json(["error": error.localizedDescription]), cors); return }
        var sent = false
        if airdrop, link.hasPrefix(Self.cardPage) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string) }
        if airdrop, let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: [file]) {
            NSApp.activate(ignoringOtherApps: true)
            s.perform(withItems: [file]); sent = true
        }
        reply(c, 200, json(["file": file.lastPathComponent, "airdrop": sent]), cors)
    }
}
