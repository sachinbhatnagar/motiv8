import AVFoundation
import CoreAudio
import M8Denoise
import Observation
import SwiftUI
import Synchronization
import os

private let log = Logger(subsystem: "io.github.sachinbhatnagar.motiv8", category: "noise")

/// UIDs published by Motiv8Mic.driver (apps/Motiv8/Driver).
enum Motiv8MicDriver {
    static let bridgeUID = "io.github.sachinbhatnagar.motiv8.bridge"
    static let micUID = "io.github.sachinbhatnagar.motiv8.mic"
    // Installed by the Motiv8 .pkg into /Library/Audio/Plug-Ins/HAL (scripts/release.sh).

    static func device(uid: String) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let err = withUnsafeMutablePointer(to: &cfUID) { q in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                       UInt32(MemoryLayout<CFString>.size), q, &size, &id)
        }
        if err == noErr && id != kAudioObjectUnknown { return id }
        return hiddenDevice(uid: uid)
    }

    /// Hidden devices (the Bridge) are documented as reachable through DeviceForUID.
    private static func hiddenDevice(uid: String) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDeviceForUID,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var cfUID: Unmanaged<CFString> = Unmanaged.passUnretained(uid as CFString)
        var id = AudioDeviceID(kAudioObjectUnknown)
        let err = withUnsafeMutablePointer(to: &cfUID) { inPtr in
            withUnsafeMutablePointer(to: &id) { outPtr in
                var t = AudioValueTranslation(mInputData: inPtr, mInputDataSize: UInt32(MemoryLayout<CFString>.size),
                                              mOutputData: outPtr, mOutputDataSize: UInt32(MemoryLayout<AudioDeviceID>.size))
                var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
                return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &t)
            }
        }
        return err == noErr && id != kAudioObjectUnknown ? id : nil
    }
}

/// Noise cancellation state for the UI: driver install, current level, pipeline status.
@MainActor
@Observable
final class NoiseCancel {
    static let shared = NoiseCancel()

    enum Status: Equatable {
        case notInstalled, idle, running, noPermission, noDevice, failed(String)
    }

    private(set) var status: Status = .notInstalled
    /// Strength now; scenes set it on apply, the editors set it directly.
    var level: FfiNoise {
        didSet {
            UserDefaults.standard.set(level.key, forKey: "noiseLevel")
            pipeline.setAttenuation(noiseAttenuationDb(level: level))
            AppModel.shared.refreshActiveScene()
        }
    }
    var isInstalled: Bool { status != .notInstalled }

    @ObservationIgnored private let pipeline = NoisePipeline()
    @ObservationIgnored private var micDevice: AudioDeviceID?
    @ObservationIgnored private var inUseListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var devicesListener: AudioObjectPropertyListenerBlock?

    private init() {
        level = FfiNoise(key: UserDefaults.standard.string(forKey: "noiseLevel")) ?? .off
        pipeline.setAttenuation(noiseAttenuationDb(level: level))
        pipeline.onConfigurationChange = {
            MainActor.assumeIsolated {
                log.notice("noise: audio configuration changed, restarting")
                NoiseCancel.shared.stop()
                // Let Core Audio finish reconfiguring both devices before re-checking.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    NoiseCancel.shared.refresh()
                }
            }
        }
        // Safety net: Core Audio doesn't always announce "in use" changes after a
        // reconfiguration, so compare once a second and fix any mismatch.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { NoiseCancel.shared.reconcile() }
        }
    }

    /// Re-checks the driver and (re)starts the pipeline when an app is using Motiv8 Mic.
    func refresh() {
        watchDeviceList()
        let mic = Motiv8MicDriver.device(uid: Motiv8MicDriver.micUID)
        guard let mic, Motiv8MicDriver.device(uid: Motiv8MicDriver.bridgeUID) != nil else {
            stop(); status = .notInstalled; return
        }
        if mic != micDevice { watch(mic) }
        let inUse = Self.isRunningSomewhere(mic)
        log.notice("noise: refresh, Motiv8 Mic in use: \(inUse)")
        if inUse { Task { await start() } } else { stop(); status = .idle }
    }

    /// Cheap check: restart or stop only when the pipeline disagrees with reality.
    private func reconcile() {
        guard let mic = micDevice, status != .notInstalled else { return }
        let inUse = Self.isRunningSomewhere(mic)
        if inUse != pipeline.isRunning, !starting { refresh() }
    }

    @ObservationIgnored private var starting = false

    private func start() async {
        starting = true
        defer { starting = false }
        guard !pipeline.isRunning else { status = .running; return }
        log.notice("noise: start, mic permission \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { status = .noPermission; return }
        default: status = .noPermission; return
        }
        guard let input = LevelMeter.mv7InputDevice() else { log.notice("noise: MV7 input not found"); status = .noDevice; return }
        guard let bridge = Motiv8MicDriver.device(uid: Motiv8MicDriver.bridgeUID) else { status = .notInstalled; return }
        do {
            try pipeline.start(input: input, bridge: bridge)
            status = .running
            log.notice("noise: running")
        } catch {
            status = .failed(error.localizedDescription)
            log.error("noise: start failed \(error.localizedDescription, privacy: .public)")
        }
    }

    private func stop() {
        if pipeline.isRunning { pipeline.stop(); log.notice("noise: stopped") }
    }

    /// Devices come and go when the MV7 is plugged in and when Core Audio restarts
    /// (installing the driver restarts it, which also drops our listeners).
    private func watchDeviceList() {
        guard devicesListener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated {
                let nc = NoiseCancel.shared
                nc.micDevice = nil   // force the in-use listener to be re-attached
                nc.refresh()
            }
        }
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                           mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, block)
        devicesListener = block
    }

    /// Follows whether any app (Zoom, OBS...) has Motiv8 Mic open, so the
    /// denoiser only spends CPU while someone listens.
    private func watch(_ mic: AudioDeviceID) {
        if let old = micDevice, let l = inUseListener {
            var a = Self.runningAddress
            AudioObjectRemovePropertyListenerBlock(old, &a, .main, l)
        }
        micDevice = mic
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { NoiseCancel.shared.refresh() }
        }
        var a = Self.runningAddress
        AudioObjectAddPropertyListenerBlock(mic, &a, .main, block)
        inUseListener = block
    }

    private static var runningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private static func isRunningSomewhere(_ id: AudioDeviceID) -> Bool {
        var a = runningAddress
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &running) == noErr && running != 0
    }
}

extension FfiNoise {
    /// The four presets; Custom is its own segment with a slider.
    static let presets: [FfiNoise] = [.off, .light, .medium, .strong]
    static let customRange = 0...40

    var label: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
        case .custom(let db): "Custom \(db) dB"
        }
    }

    /// Reduction in whole dB (what the slider shows).
    var db: Int { Int(noiseAttenuationDb(level: self).rounded()) }

    var key: String {
        if case .custom(let db) = self { return "custom:\(db)" }
        return label.lowercased()
    }

    init?(key: String?) {
        guard let key else { return nil }
        if key.hasPrefix("custom:"), let db = UInt8(key.dropFirst(7)), Int(db) <= Self.customRange.upperBound {
            self = .custom(db: db)
        } else if let match = Self.presets.first(where: { $0.key == key }) {
            self = match
        } else {
            return nil
        }
    }
}

/// Segments of the noise picker: the presets plus Custom.
enum NoiseKind: Hashable {
    case preset(FfiNoise), custom

    init(_ n: FfiNoise) {
        if case .custom = n { self = .custom } else { self = .preset(n) }
    }
}

// MARK: Realtime pipeline

/// Single-producer single-consumer float ring. Lock-free, allocation-free on the audio threads.
final class FloatRing: @unchecked Sendable {
    private let buf: UnsafeMutablePointer<Float>
    private let cap: Int
    private let head = Atomic<Int>(0) // total written
    private let tail = Atomic<Int>(0) // total read

    init(capacity: Int) {
        cap = capacity
        buf = .allocate(capacity: capacity)
        buf.initialize(repeating: 0, count: capacity)
    }
    deinit { buf.deallocate() }

    var count: Int { head.load(ordering: .acquiring) - tail.load(ordering: .acquiring) }

    /// Writes what fits; returns frames written.
    @discardableResult
    func write(_ src: UnsafePointer<Float>, _ n: Int, stride: Int = 1) -> Int {
        let h = head.load(ordering: .relaxed)
        let room = cap - (h - tail.load(ordering: .acquiring))
        let m = min(n, room)
        for i in 0..<m { buf[(h + i) % cap] = src[i * stride] }
        head.store(h + m, ordering: .releasing)
        return m
    }

    /// Reads up to n frames; returns frames read.
    func read(_ dst: UnsafeMutablePointer<Float>, _ n: Int) -> Int {
        let t = tail.load(ordering: .relaxed)
        let m = min(n, head.load(ordering: .acquiring) - t)
        for i in 0..<m { dst[i] = buf[(t + i) % cap] }
        tail.store(t + m, ordering: .releasing)
        return m
    }

    /// Drops frames from the read side (consumer only), keeping the newest `keep`.
    func trim(keep: Int) {
        let t = tail.load(ordering: .relaxed)
        let excess = head.load(ordering: .acquiring) - t - keep
        if excess > 0 { tail.store(t + excess, ordering: .releasing) }
    }

    func reset() {
        tail.store(head.load(ordering: .acquiring), ordering: .releasing)
    }
}

/// MV7 input -> raw ring -> worker (resample to 48 kHz, DeepFilterNet) -> out ring -> Motiv8 Bridge.
final class NoisePipeline: @unchecked Sendable {
    static let rate = 48_000.0

    private let raw = FloatRing(capacity: 96_000)
    private let out = FloatRing(capacity: 48_000)
    private let wake = DispatchSemaphore(value: 0)
    private let dn: OpaquePointer? = Bundle.main.path(forResource: "DeepFilterNet3_onnx", ofType: "tar.gz").flatMap { m8dn_new($0) }
    private let running = Flag()
    private let primed = Flag()
    private var capture: AVAudioEngine?
    private var render: AVAudioEngine?
    private var worker: Thread?
    private var observers: [NSObjectProtocol] = []
    private var startedRates: (Double, Double) = (0, 0)
    private var inputDevice = AudioDeviceID(kAudioObjectUnknown)
    private var bridgeDevice = AudioDeviceID(kAudioObjectUnknown)
    /// Called on the main queue when an engine's device format changes (e.g. an
    /// app switches Motiv8 Mic to 44.1 kHz); the owner restarts the pipeline.
    var onConfigurationChange: (() -> Void)?

    var isRunning: Bool { running.get() }

    func setAttenuation(_ db: Float) {
        if let dn { m8dn_set_attenuation(dn, db) }
    }

    func start(input: AudioDeviceID, bridge: AudioDeviceID) throws {
        guard dn != nil else { throw PipelineError("the noise model failed to load") }
        stop()
        raw.reset(); out.reset(); primed.set(false)

        // Capture: MV7 into a sink node, channel 0 only (the MV7 is a mono mic).
        let cap = AVAudioEngine()
        try Self.select(device: input, on: cap.inputNode)
        // Ask Core Audio for the MV7's real rate: right after switching devices the
        // input node can still describe the previous default input.
        let inRate = Self.nominalRate(of: input)
        let hwChannels = max(1, cap.inputNode.inputFormat(forBus: 0).channelCount)
        guard inRate > 0, let inFormat = AVAudioFormat(standardFormatWithSampleRate: inRate, channels: hwChannels)
        else { throw PipelineError("the MV7 input isn't ready") }
        startedRates = (inRate, Self.nominalRate(of: bridge))
        inputDevice = input; bridgeDevice = bridge
        let raw = self.raw, wake = self.wake
        let sink = AVAudioSinkNode { _, frames, abl in
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
            if let b = list.first, let data = b.mData?.assumingMemoryBound(to: Float.self) {
                raw.write(data, Int(frames), stride: max(1, Int(b.mNumberChannels)))
                wake.signal()
            }
            return noErr
        }
        cap.attach(sink)
        cap.connect(cap.inputNode, to: sink, format: inFormat)

        // Render: 48 kHz mono into the hidden Motiv8 Bridge device.
        let ren = AVAudioEngine()
        try Self.select(device: bridge, on: ren.outputNode)
        let monoFormat = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1)!
        let out = self.out, primed = self.primed
        let source = AVAudioSourceNode(format: monoFormat) { _, _, frames, abl in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            let n = Int(frames)
            for b in list {
                guard let dst = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                // Keep latency bounded: start once 20 ms is queued, drop back if over 80 ms.
                if !primed.get() {
                    if out.count >= 960 { primed.set(true) }
                    else { dst.update(repeating: 0, count: n); continue }
                }
                if out.count > 3840 { out.trim(keep: 1440) }
                let got = out.read(dst, n)
                if got < n {
                    (dst + got).update(repeating: 0, count: n - got)
                    primed.set(false)
                }
            }
            return noErr
        }
        ren.attach(source)
        ren.connect(source, to: ren.mainMixerNode, format: monoFormat)

        running.set(true)
        let thread = Thread { [weak self] in self?.work(inRate: inFormat.sampleRate) }
        thread.name = "Motiv8 noise"
        thread.qualityOfService = .userInteractive
        thread.start()
        worker = thread

        do {
            try ren.start()
            try cap.start()
        } catch {
            running.set(false)
            wake.signal()
            throw error
        }
        capture = cap
        render = ren
        log.notice("noise: started, MV7 in \(inFormat.description, privacy: .public), bridge out \(ren.outputNode.outputFormat(forBus: 0).description, privacy: .public)")
        observers = [(cap, "capture"), (ren, "render")].map { engine, name in
            NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                   queue: .main) { [weak self, weak engine] _ in
                guard let self, let engine else { return }
                let now = (Self.nominalRate(of: self.inputDevice), Self.nominalRate(of: self.bridgeDevice))
                if now == self.startedRates {
                    // Same formats (AVAudioEngine also posts this as it settles): just resume.
                    if !engine.isRunning { try? engine.start() }
                    return
                }
                log.notice("noise: \(name, privacy: .public) format changed to \(now.0) / \(now.1) Hz")
                self.onConfigurationChange?()
            }
        }
    }

    func stop() {
        guard running.exchange(false) else { return }
        wake.signal()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        capture?.stop(); render?.stop()
        capture = nil; render = nil; worker = nil
    }

    /// Worker loop: resample whatever arrived to 48 kHz, then denoise in 480-frame hops.
    private func work(inRate: Double) {
        guard let dn else { return }
        let hop = Int(m8dn_hop_size(dn))
        let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inRate, channels: 1, interleaved: false)!
        let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false)!
        let converter = inRate == Self.rate ? nil : AVAudioConverter(from: inFmt, to: outFmt)
        converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        let chunk = 4096
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(chunk))!
        let convBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(chunk * 2))!
        var pending = [Float](); pending.reserveCapacity(chunk * 2)
        var cleaned = [Float](repeating: 0, count: hop)

        while running.get() {
            _ = wake.wait(timeout: .now() + .milliseconds(50))
            while raw.count > 0 {
                let n = raw.read(inBuf.floatChannelData![0], chunk)
                inBuf.frameLength = AVAudioFrameCount(n)
                if let converter {
                    var fed = false
                    var err: NSError?
                    convBuf.frameLength = 0
                    converter.convert(to: convBuf, error: &err) { _, status in
                        if fed { status.pointee = .noDataNow; return nil }
                        fed = true; status.pointee = .haveData; return inBuf
                    }
                    let p = convBuf.floatChannelData![0]
                    pending.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(convBuf.frameLength)))
                } else {
                    pending.append(contentsOf: UnsafeBufferPointer(start: inBuf.floatChannelData![0], count: n))
                }
                var offset = 0
                while pending.count - offset >= hop {
                    pending.withUnsafeBufferPointer { src in
                        cleaned.withUnsafeMutableBufferPointer { dst in
                            _ = m8dn_process(dn, src.baseAddress! + offset, dst.baseAddress!)
                        }
                    }
                    cleaned.withUnsafeBufferPointer { _ = out.write($0.baseAddress!, hop) }
                    offset += hop
                }
                pending.removeFirst(offset)
            }
        }
    }

    static func nominalRate(of device: AudioDeviceID) -> Double {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                           mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(device, &a, 0, nil, &size, &rate) == noErr ? rate : 0
    }

    private static func select(device: AudioDeviceID, on node: AVAudioIONode) throws {
        guard let unit = node.audioUnit else { throw PipelineError("no audio unit") }
        var id = device
        let err = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        if err != noErr { throw PipelineError("couldn't open the audio device (\(err))") }
    }

    deinit { if let dn { m8dn_free(dn) } }
}

/// Atomic bool in a class so realtime closures can capture it (Atomic itself is noncopyable).
final class Flag: @unchecked Sendable {
    private let value = Atomic<Bool>(false)
    func get() -> Bool { value.load(ordering: .acquiring) }
    func set(_ v: Bool) { value.store(v, ordering: .releasing) }
    func exchange(_ v: Bool) -> Bool { value.exchange(v, ordering: .acquiringAndReleasing) }
}

struct PipelineError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

// MARK: UI

/// "Noise cancellation" picker shared by the live editor and the scene editor.
struct NoiseField: View {
    let selection: FfiNoise?
    let onPick: (FfiNoise) -> Void
    @State private var noise = NoiseCancel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                FieldLabel(text: "Noise cancellation", tip: Tip.noise)
                Spacer()
                if let badge = noise.badge {
                    Text(badge).font(Typeface.ui(11, .semibold))
                        .foregroundStyle(noise.status == .running ? Palette.signal : Palette.ink3)
                }
            }
            PosterSegmented(options: FfiNoise.presets.map { (NoiseKind.preset($0), $0.label) } + [(.custom, "Custom")],
                            selection: selection.map(NoiseKind.init)) { kind in
                switch kind {
                case .preset(let n): onPick(n)
                // Start the slider where the current setting already is.
                case .custom: onPick(.custom(db: UInt8(min(selection?.db ?? 18, FfiNoise.customRange.upperBound))))
                }
            }
            if case .custom(let db) = selection {
                VStack(spacing: 7) {
                    HStack {
                        Text("Reduction").font(Typeface.ui(12)).foregroundStyle(Palette.ink2).help(Tip.reduction)
                        Spacer()
                        Text("\(db) dB").font(Typeface.ui(12, .semibold))
                    }
                    PosterSlider(value: Int(db), range: FfiNoise.customRange, ticks: [0, 12, 24, 36], tip: Tip.reduction) {
                        onPick(.custom(db: UInt8($0)))
                    }
                    HStack { FieldLabel(text: "Gentle"); Spacer(); FieldLabel(text: "Maximum") }
                }
                .padding(.top, 4)
            }
        }
    }
}

/// Device page section: what Motiv8 Mic is, and whether it's working.
struct Motiv8MicSection: View {
    @State private var noise = NoiseCancel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Motiv8 Mic").font(Typeface.ui(14, .semibold))
            Text("A noise-cancelled copy of your MV7. Choose \"Motiv8 Mic\" as the microphone in Zoom, OBS, Discord or any other app; each scene sets how much noise it removes.")
                .font(Typeface.ui(12)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Circle().fill(noise.status == .running ? Palette.signal : Palette.ink3).frame(width: 7, height: 7)
                Text(noise.statusLine).font(Typeface.ui(12, .semibold))
            }
            if !noise.isInstalled {
                Text("Motiv8 Mic is missing. Run the Motiv8 installer again to add it back.")
                    .font(Typeface.ui(11)).foregroundStyle(Palette.ink3)
            }
        }
    }
}

extension NoiseCancel {
    /// Short tag next to the editors' Noise cancellation label; nothing when idle.
    var badge: String? {
        switch status {
        case .idle: return nil
        case .running: return "Active"
        default: return statusLine
        }
    }

    var statusLine: String {
        switch status {
        case .notInstalled: return "Not installed"
        case .idle: return "Ready"
        case .running: return "Active"
        case .noPermission: return "Needs microphone access"
        case .noDevice: return "Waiting for the MV7"
        case .failed(let why): return "Stopped: \(why)"
        }
    }
}
