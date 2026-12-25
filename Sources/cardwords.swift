import Foundation
import AVFoundation
import NaturalLanguage
import Speech

// MARK: - Lyric Card: when is each word sung?
// Lyrics only say when a line starts. The card asks here while the song is still being recorded:
//   POST /clip-words  {"lang":"en","clock":ms,"lines":[[" I'm"," here"],…],"at":[[from,to],…]}
//     lines: the words with the spaces in front of them. at: when the lyrics say each line is sung, in song time. clock: song time minus the time of day.
//   → {"start": when the recording began (ms since 1970), "head": its first seconds as a WAV, and one of
//      "words": [[start,end,sure],…]          for exactly these words (owner's own copy: a bigger model that is told what to listen for)
//      "heard": [["text",start,end],…]}       what macOS itself understood, the page finds the lyrics in it
//   Times are ms from the first sample. Everything stays on this Mac, and nothing is downloaded: without a speech model for the language the answer is empty.
final class CardWords {
    struct Ask: Decodable { var lang = "", clock = 0.0, lines: [[String]] = [], at: [[Double]]? = nil
        var ok: Bool { !lines.isEmpty && lines.count <= 80 && lines.allSatisfy { !$0.isEmpty && $0.count <= 60 && $0.allSatisfy { !$0.isEmpty && $0.count <= 80 } } && (at.map { $0.count == lines.count && $0.allSatisfy { $0.count == 2 } } ?? true) }
    }
    // the bigger model takes a second to load, so it starts together with the recording
    private static let script = Bundle.main.url(forResource: "words", withExtension: "py")
    private var helper: (Process, Pipe, Pipe)?
    func warm() {
        drop()
        guard let script = Self.script, let python = UserDefaults.standard.string(forKey: "cardWordsPython"), FileManager.default.isExecutableFile(atPath: python) else { return }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: python); p.arguments = ["-I", "-B", script.path]
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        do { try p.run(); helper = (p, i, o) } catch { mtlog("card words: \(error.localizedDescription)") }
    }
    func drop() { if let (p, _, _) = helper, p.isRunning { p.terminate() }; helper = nil }

    /// sound: stereo pairs
    func find(_ ask: Ask, _ sound: [Float], _ rate: Double, _ startMs: Double, _ done: @escaping ([String: Any]) -> Void) {
        let mine = helper; helper = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let began = Date(), mono = Self.mono(sound, rate)
            var out: [String: Any] = [:]
            if let mine, let w = Self.told(mine, ask, mono, startMs) { out["words"] = w }
            else if let h = Self.heard(ask, mono) { out["heard"] = h }
            mtlog(String(format: "card words: %d lines in %.1f s of sound, %.1f s, %@", ask.lines.count, Double(mono.count) / 16000, Date().timeIntervalSince(began), out.keys.first ?? "nothing"))
            DispatchQueue.main.async { done(out) }
        }
    }

    private static func told(_ h: (Process, Pipe, Pipe), _ ask: Ask, _ mono: [Float], _ startMs: Double) -> [[Double]]? {
        let (p, i, o) = h
        let watch = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watch); defer { watch.cancel() }
        var head: [String: Any] = ["lang": ask.lang, "lines": ask.lines]
        if let at = ask.at { head["at"] = at.map { $0.map { ($0 - ask.clock - startMs).rounded() } } }
        guard var d = try? JSONSerialization.data(withJSONObject: head) else { return nil }
        d.append(10); mono.withUnsafeBytes { d.append(contentsOf: $0) }
        // a helper that died must not take this app down with it
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try i.fileHandleForWriting.write(contentsOf: d); try i.fileHandleForWriting.close() } catch { p.terminate(); return nil }
        let text = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("{") }), let r = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let w = r["words"] as? [[Double]], w.count == ask.lines.joined().count else { return nil }
        return w
    }

    private static func heard(_ ask: Ask, _ mono: [Float]) -> [[Any]]? {
        let text = ask.lines.map { $0.joined() }.joined(separator: "\n")
        let lang = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? ask.lang
        guard !lang.isEmpty else { return nil }
        let gate = DispatchSemaphore(value: 0); var out: [[Any]]?
        let job = Task { defer { gate.signal() }; out = try? await listen(lang, mono) }
        if gate.wait(timeout: .now() + 8) == .timedOut { job.cancel(); return nil }
        return out
    }
    private static func listen(_ lang: String, _ mono: [Float]) async throws -> [[Any]]? {
        let short = { (l: Locale) in l.language.languageCode?.identifier ?? "" }
        let ready = await SpeechTranscriber.installedLocales.filter { short($0) == Locale(identifier: lang).language.languageCode?.identifier }
        guard SpeechTranscriber.isAvailable, let loc = ready.first(where: { $0.region?.identifier == "US" }) ?? ready.first else { return nil }
        let own = await !AssetInventory.reservedLocales.contains(where: { $0.identifier(.bcp47) == loc.identifier(.bcp47) })
        if own { _ = try await AssetInventory.reserve(locale: loc) }     // an app may only hold a few languages, so it is given back
        let out = try? await transcribe(loc, mono)
        if own { await AssetInventory.release(reservedLocale: loc) }
        return out ?? nil
    }
    private static func transcribe(_ loc: Locale, _ mono: [Float]) async throws -> [[Any]]? {
        let tr = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        guard await AssetInventory.status(forModules: [tr]) == .installed,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [tr]), let buffer = pcm(mono, format) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [tr])
        async let words: [[Any]] = {
            var o: [[Any]] = []
            for try await r in tr.results { for run in r.text.runs { if let a = run.audioTimeRange {
                let s = String(r.text[run.range].characters).trimmingCharacters(in: .whitespaces); if !s.isEmpty { o.append([s, (a.start.seconds * 1000).rounded(), (a.end.seconds * 1000).rounded()]) }
            } } }
            return o
        }()
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
        feed.yield(AnalyzerInput(buffer: buffer)); feed.finish()
        if let end = try await analyzer.analyzeSequence(stream) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
        return try await words
    }

    // MARK: sound
    /// stereo pairs at any rate → 16 kHz mono
    static func mono(_ s: [Float], _ rate: Double) -> [Float] {
        guard let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else { return [] }
        let n = s.count / 2; var m = [Float](repeating: 0, count: n)
        for i in 0..<n { m[i] = (s[i * 2] + s[i * 2 + 1]) / 2 }
        guard let out = convert(m, from, to) else { return [] }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }
    private static func pcm(_ mono: [Float], _ to: AVAudioFormat) -> AVAudioPCMBuffer? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false).flatMap { convert(mono, $0, to) }
    }
    private static func convert(_ m: [Float], _ from: AVAudioFormat, _ to: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !m.isEmpty, let a = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(m.count)),
              let b = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(m.count) * to.sampleRate / from.sampleRate) + 64),
              let c = AVAudioConverter(from: from, to: to) else { return nil }
        m.withUnsafeBufferPointer { a.floatChannelData![0].update(from: $0.baseAddress!, count: m.count) }; a.frameLength = AVAudioFrameCount(m.count)
        var given = false, err: NSError?
        c.convert(to: b, error: &err) { _, st in if given { st.pointee = .endOfStream; return nil }; given = true; st.pointee = .haveData; return a }
        return err == nil && b.frameLength > 0 ? b : nil
    }
}
