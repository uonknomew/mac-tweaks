import AVFoundation
import CoreAudio
import CoreMediaIO
import Foundation

/// iPhone audio plays on the Mac. AirPods can only take one Bluetooth source, so instead of the iPhone holding the AirPods, the Mac keeps them
/// and picks up the iPhone's audio over the USB cable (the same "iOS Device" capture QuickTime uses), then plays it through the Mac's current
/// output, mixed with the Mac's own sound. Runs only while AirPods are the Mac's output and the iPhone is plugged in, and stops as soon as either
/// goes: while the capture is open iOS replaces the iPhone's status bar with the 9:41 recording one. Video frames required for transport are discarded.
final class IPhoneAudio: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private static let key = "IPhoneAudioOnMac"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key); newValue ? attach() : detach(); status = newValue ? status : "off" }
    }
    var status = "waiting for the iPhone"
    private var session: AVCaptureSession?
    private let queue = DispatchQueue(label: "com.uonknomew.mactweaks.iphoneaudio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var playerFormat: AVAudioFormat?
    private var lastLevelLog: CFTimeInterval = 0
    private var loud = false
    private var peakWindow:Float=0
    private var generation=0
    private var rendered=false
    private var observers:[NSObjectProtocol]=[]
    private var source:AVCaptureDevice?
    private var detaching=false
    private let videoQueue = DispatchQueue(label: "com.uonknomew.mactweaks.iphoneaudio.video", qos: .utility)
    private let videoSink = VideoSink()
    private var pending = 0                        // buffers scheduled but not yet played (keeps latency small)
    private var retryAt: CFTimeInterval = 0        // capture errors back off: 2, 4, 8 ... 60 s
    private var failures = 0
    private var retry: DispatchWorkItem?
    private var wasAirPods = false
    private var startedAt: CFTimeInterval = 0
    private var engineRetryAt: CFTimeInterval = 0  // same for an output with no usable format (queue only)
    private var engineFailures = 0

    func start() {
        var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
                                          mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(devicesChanged), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        nc.addObserver(self, selector: #selector(devicesChanged), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        nc.addObserver(self, selector: #selector(engineChanged), name: .AVAudioEngineConfigurationChange, object: engine)
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var o = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &o, DispatchQueue.main) { [weak self] _, _ in self?.outputChanged() }
        }
        // The screen-capture device list fills in a moment after the property is set.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.attach() }
    }

    /// Apple headphones over Bluetooth as the default output. The model UID ends in Apple's vendor id (4c), so renamed AirPods still count.
    private func airPodsAreOutput() -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return false }
        a.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0; size = 4
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &transport) == noErr,
              transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else { return false }
        func text(_ selector: AudioObjectPropertySelector) -> String {
            a.mSelector = selector
            var value: Unmanaged<CFString>?; var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &value) == noErr, let value else { return "" }
            return value.takeRetainedValue() as String
        }
        return text(kAudioObjectPropertyName).contains("AirPods") || text(kAudioDevicePropertyModelUID).lowercased().hasSuffix(" 4c")
    }

    private func outputChanged() {
        let airPods = airPodsAreOutput()
        if airPods != wasAirPods { wasAirPods = airPods; resetBackoff() }   // other devices coming and going don't cancel a wait
        if airPods { devicesChanged() }
        else if session != nil { mtlog("iphone audio: AirPods left the Mac, capture stopped"); detach() }
        else if enabled { status = "waiting for AirPods" }
    }

    @objc private func devicesChanged() {
        DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in
            guard let self else{return}
            if self.source?.isConnected == false { self.resetBackoff(); self.detach() } else {self.attach()}
        }
    }

    @objc private func engineChanged() {   // the Mac's output changed (AirPods connected, speaker switched): rebuild and carry on
        queue.async { [weak self] in
            guard let self, let format = self.playerFormat else { return }
            self.engineRetryAt = 0
            self.rebuildEngine(format)
        }
    }

    private func resetBackoff() {
        failures = 0; retryAt = 0
        retry?.cancel(); retry = nil
    }

    private func backOff(_ what: String) {
        failures += 1
        let delay = min(60, pow(2, Double(failures)))
        retryAt = CACurrentMediaTime() + delay
        mtlog("iphone audio: \(what), retrying in \(Int(delay)) s")
    }

    private func iPhoneDevice() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices.first
    }

    private func attach() {
        guard enabled, !detaching, session == nil else { return }
        guard airPodsAreOutput() else { status = "waiting for AirPods"; return }
        guard let device = iPhoneDevice() else { status = "waiting for the iPhone"; return }
        let wait = retryAt - CACurrentMediaTime()
        if wait > 0 {
            retry?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.retry = nil; self?.attach() }
            retry = item
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
            return
        }
        let go = { [weak self] in
            guard let self, self.enabled, !self.detaching, self.session == nil, self.airPodsAreOutput() else { return }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                let output = AVCaptureAudioDataOutput()
                output.audioSettings = [AVFormatIDKey:kAudioFormatLinearPCM, AVLinearPCMBitDepthKey:32, AVLinearPCMIsFloatKey:true, AVLinearPCMIsNonInterleaved:true, AVLinearPCMIsBigEndianKey:false]
                output.setSampleBufferDelegate(self, queue: self.queue)
                let s = AVCaptureSession()
                guard s.canAddInput(input), s.canAddOutput(output) else { self.status = "can't read the iPhone's audio"; self.backOff("cannot add input/output"); self.attach(); return }
                s.addInput(input); s.addOutput(output)
                // The iPhone's capture stream is one muxed feed: with no video consumer it may never start delivering. Keep a throwaway video output
                // that discards every frame (nothing is stored or shown) so the audio connection actually flows.
                let video = AVCaptureVideoDataOutput()
                video.alwaysDiscardsLateVideoFrames = true
                video.setSampleBufferDelegate(self.videoSink, queue: self.videoQueue)
                if s.canAddOutput(video) { s.addOutput(video) }
                self.session = s
                self.source = device
                self.startedAt = CACurrentMediaTime()
                self.status = "connected: \(device.localizedName)"
                mtlog("iphone audio: capturing from \(device.localizedName)")
                self.observers.append(NotificationCenter.default.addObserver(forName:.AVCaptureSessionRuntimeError,object:s,queue:.main) { [weak self,weak s] _ in
                    guard let self, self.session === s else {return}
                    if CACurrentMediaTime() - self.startedAt > 60 { self.failures = 0 }
                    self.status = "iPhone capture stopped, trying again"
                    self.backOff("session error")
                    self.detach()
                })
                self.queue.async { s.startRunning() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { mtlog("iphone audio: after 3 s running=\(s.isRunning) audioConnections=\(output.connections.count) enabled=\(output.connections.map { $0.isEnabled && $0.isActive })") }
            } catch {
                self.status = "can't open the iPhone: \(error.localizedDescription)"
                self.backOff("can't open: \(error.localizedDescription)")
                self.attach()
            }
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {   // the iPhone shows up as a camera-class device
        case .authorized: go()
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { if ok { go() } else { self.status = "needs Camera permission (System Settings → Privacy)"; mtlog("iphone audio: camera permission denied") } } }
        default: status = "needs Camera permission (System Settings → Privacy)"; mtlog("iphone audio: camera permission missing")
        }
    }

    private func detach() {
        guard !detaching else {return}
        detaching=true
        let old=session
        session=nil
        source=nil
        observers.forEach{ NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        queue.async { [weak self] in
            guard let self else{return}
            old?.stopRunning()
            self.generation += 1
            self.player.stop()
            self.engine.stop()
            self.playerFormat=nil
            self.pending=0
            self.engineFailures=0
            self.engineRetryAt=0
            DispatchQueue.main.asyncAfter(deadline:.now()+1.5) {
                self.detaching=false
                if self.enabled { self.attach() }
            }
        }
    }

    private func rebuildEngine(_ format: AVAudioFormat) {
        generation += 1
        rendered=false
        lastLevelLog=0
        player.stop(); engine.stop()
        if player.engine == nil { engine.attach(player) }
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        playerFormat = format
        pending = 0
        do { try engine.start(); player.play(); engineFailures = 0; engineRetryAt = 0; mtlog("iphone audio: playing on the Mac's output (\(Int(format.sampleRate)) Hz, \(format.channelCount) ch)") }
        catch {
            engineFailures += 1
            engineRetryAt = CACurrentMediaTime() + min(30, pow(2, Double(engineFailures - 1)))
            if engineFailures == 1 { mtlog("iphone audio: engine failed, retrying later: \(error)") }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let fd = CMSampleBufferGetFormatDescription(sampleBuffer), let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd) else { return }
        var description = asbd.pointee
        guard let format = AVAudioFormat(streamDescription: &description) else { return }

        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr else { return }
        guard let channels=buffer.floatChannelData else {return}
        if playerFormat != format || !engine.isRunning || !player.isPlaying {
            guard CACurrentMediaTime() >= engineRetryAt else { return }
            rebuildEngine(format)
        }
        guard engine.isRunning,player.isPlaying else {return}
        var peak:Float=0
        for c in 0..<Int(format.channelCount) {
            for i in 0..<Int(frames) {peak=max(peak,abs(channels[c][i*buffer.stride]))}
        }
        peakWindow=max(peakWindow,peak)
        let now=CACurrentMediaTime()
        if now-lastLevelLog>2 {
            let sound=peakWindow>0.0001
            let message=sound ? (rendered ? "Audio playing on Mac output" : "Receiving audio") : "Connected · iPhone is sending silence"
            if sound != loud || lastLevelLog==0 || !rendered {mtlog("iphone audio: "+message)}
            DispatchQueue.main.async { [weak self] in if self?.session != nil {self?.status=message} }
            lastLevelLog=now
            peakWindow=0
            loud=sound
        }
        if pending>12 {return}
        pending+=1
        let token=generation
        player.scheduleBuffer(buffer,completionCallbackType:.dataPlayedBack) { [weak self] _ in
            guard let owner=self else{return}
            owner.queue.async {
                guard owner.generation==token else{return}
                owner.pending=max(0,owner.pending-1)
                if !owner.rendered {owner.rendered=true;mtlog("iphone audio: output completed first buffer")}
            }
        }
    }
}

final class VideoSink: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private var frames = 0
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frames += 1
        if frames == 1 { mtlog("iphone audio: video frames flowing (discarded)") }
    }
}
