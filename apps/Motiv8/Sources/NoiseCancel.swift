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
    static let bundleName = "Motiv8Mic.driver"
    static let installDir = "/Library/Audio/Plug-Ins/HAL"
    static var installedURL: URL { URL(fileURLWithPath: installDir).appendingPathComponent(bundleName) }
    static var bundledURL: URL? { Bundle.main.url(forResource: "Motiv8Mic", withExtension: "driver") }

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

    static func bundleVersion(at url: URL) -> Int? {
        (Bundle(url: url)?.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init)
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
    private(set) var installing = false
    /// Strength now; scenes set it on apply, the editors set it directly.
    var level: FfiNoise {
        didSet {
            UserDefaults.standard.set(level.key, forKey: "noiseLevel")
            pipeline.setAttenuation(noiseAttenuationDb(level: level))
            AppModel.shared.refreshActiveScene()
        }
    }
    var isInstalled: Bool { status != .notInstalled }
    var updateAvailable: Bool {
        guard let b = Motiv8MicDriver.bundledURL.flatMap(Motiv8MicDriver.bundleVersion),
              let i = Motiv8MicDriver.bundleVersion(at: Motiv8MicDriver.installedURL) else { return false }
        return b > i
    }

    @ObservationIgnored private let pipeline = NoisePipeline()
    @ObservationIgnored private var micDevice: AudioDeviceID?
    @ObservationIgnored private var inUseListener: AudioObjectPropertyListenerBlock?

    private init() {
        level = FfiNoise(key: UserDefaults.standard.string(forKey: "noiseLevel")) ?? .off
        pipeline.setAttenuation(noiseAttenuationDb(level: level))
    }

    /// Re-checks the driver and (re)starts the pipeline when an app is using Motiv8 Mic.
    func refresh() {
        let mic = Motiv8MicDriver.device(uid: Motiv8MicDriver.micUID)
        guard let mic, Motiv8MicDriver.device(uid: Motiv8MicDriver.bridgeUID) != nil else {
            stop(); status = .notInstalled; return
        }
        if mic != micDevice { watch(mic) }
        if Self.isRunningSomewhere(mic) { Task { await start() } } else { stop(); status = .idle }
    }

    private func start() async {
        guard !pipeline.isRunning else { status = .running; return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { status = .noPermission; return }
        default: status = .noPermission; return
        }
        guard let input = LevelMeter.mv7InputDevice() else { status = .noDevice; return }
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

    // MARK: Install

    /// Copies the bundled driver into /Library/Audio/Plug-Ins/HAL and restarts
    /// Core Audio. macOS asks for an administrator password.
    func install() async -> Bool {
        guard let src = Motiv8MicDriver.bundledURL else { return false }
        let dst = Motiv8MicDriver.installDir
        let cmd = "rm -rf \(q(Motiv8MicDriver.installedURL.path)) && mkdir -p \(q(dst)) && "
            + "cp -R \(q(src.path)) \(q(dst + "/")) && launchctl kickstart -k system/com.apple.audio.coreaudiod"
        return await runPrivileged(cmd, prompt: "Motiv8 wants to install Motiv8 Mic, a noise-cancelled microphone other apps can use.")
    }

    func uninstall() async -> Bool {
        let cmd = "rm -rf \(q(Motiv8MicDriver.installedURL.path)) && launchctl kickstart -k system/com.apple.audio.coreaudiod"
        stop()
        return await runPrivileged(cmd, prompt: "Motiv8 wants to remove Motiv8 Mic.")
    }

    private func runPrivileged(_ shell: String, prompt: String) async -> Bool {
        installing = true
        defer { installing = false }
        let script = "do shell script \"\(esc(shell))\" with prompt \"\(esc(prompt))\" with administrator privileges"
        let ok = await Task.detached { () -> Bool in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            do { try p.run(); p.waitUntilExit() } catch { return false }
            return p.terminationStatus == 0
        }.value
        // Core Audio needs a moment to come back and publish the devices.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(250))
            refresh()
            if isInstalled == FileManager.default.fileExists(atPath: Motiv8MicDriver.installedURL.path) { break }
        }
        return ok
    }

    /// Single-quotes for the shell.
    private func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    /// Escapes for an AppleScript string literal.
    private func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

extension FfiNoise: CaseIterable {
    public static var allCases: [FfiNoise] { [.off, .light, .medium, .strong] }

    var label: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
        }
    }

    var key: String { label.lowercased() }

    init?(key: String?) {
        guard let match = FfiNoise.allCases.first(where: { $0.key == key }) else { return nil }
        self = match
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
    private let dn: OpaquePointer? = m8dn_new()
    private let running = Flag()
    private let primed = Flag()
    private var capture: AVAudioEngine?
    private var render: AVAudioEngine?
    private var worker: Thread?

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
        let inFormat = cap.inputNode.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0 else { throw PipelineError("the MV7 input isn't ready") }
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
    }

    func stop() {
        guard running.exchange(false) else { return }
        wake.signal()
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
                FieldLabel(text: "Noise cancellation")
                Spacer()
                Text(noise.statusLine).font(Typeface.ui(11)).foregroundStyle(Palette.ink3)
            }
            PosterSegmented(options: FfiNoise.allCases.map { ($0, $0.label) }, selection: selection) { onPick($0) }
            if !noise.isInstalled {
                HStack(spacing: 6) {
                    Text("Works through Motiv8 Mic, a microphone other apps can pick.")
                        .font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                    Button(noise.installing ? "Installing..." : "Install") { Task { await noise.install() } }
                        .buttonStyle(.plain).font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.link)
                        .disabled(noise.installing)
                }
            }
        }
    }
}

/// Device page section: install state and the one thing users must do (pick Motiv8 Mic).
struct Motiv8MicSection: View {
    @State private var noise = NoiseCancel.shared
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Motiv8 Mic").font(Typeface.ui(14, .semibold))
            Text("A noise-cancelled copy of your MV7. Choose \"Motiv8 Mic\" as the microphone in Zoom, OBS, Discord or any other app; each scene sets how much noise it removes.")
                .font(Typeface.ui(12)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Circle().fill(noise.status == .running ? Palette.signal : Palette.ink3).frame(width: 7, height: 7)
                Text(noise.statusLine).font(Typeface.ui(12, .semibold))
                Spacer()
                if noise.isInstalled {
                    if noise.updateAvailable {
                        SecondaryButton(title: "Update") { Task { await noise.install() } }
                    }
                    SecondaryButton(title: "Remove...") { confirmRemove = true }
                } else {
                    PrimaryButton(title: noise.installing ? "Installing..." : "Install Motiv8 Mic") { Task { await noise.install() } }
                        .disabled(noise.installing)
                }
            }
            Text("Installing asks for your administrator password and restarts Mac audio for a second.")
                .font(Typeface.ui(11)).foregroundStyle(Palette.ink3)
        }
        .confirmationDialog("Remove Motiv8 Mic?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await noise.uninstall() } }
        } message: {
            Text("Apps using it will need another microphone.")
        }
    }
}

extension NoiseCancel {
    var statusLine: String {
        switch status {
        case .notInstalled: return "Not installed"
        case .idle: return "Ready, no app is using it"
        case .running: return "On, \(level.label.lowercased())"
        case .noPermission: return "Needs microphone access"
        case .noDevice: return "Waiting for the MV7"
        case .failed(let why): return "Stopped: \(why)"
        }
    }
}
