import AVFoundation
import CoreAudio
import Observation
import os

private let log = Logger(subsystem: "io.github.sachinbhatnagar.motiv8", category: "meter")

/// Live input level from the MV7's own CoreAudio input (never the system default,
/// which may be another mic). Runs only while something on screen shows it.
@MainActor
@Observable
final class LevelMeter {
    enum Status: Equatable {
        case idle, running, noPermission, noDevice, failed(String)
    }

    /// 0...1 on a -60...0 dBFS scale, smoothed for display.
    private(set) var level: Double = 0
    /// Held peak in dBFS, decays slowly.
    private(set) var peakDb: Double = -120
    private(set) var status: Status = .idle

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var viewers = 0

    static let floorDb = -60.0

    func acquire() {
        viewers += 1
        log.notice("meter acquire viewers=\(self.viewers)")
        if viewers == 1 { Task { await start() } }
    }

    func release() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { stop() }
    }

    private func start() async {
        guard engine == nil else { return }
        log.notice("meter start: auth=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { status = .noPermission; return }
        default:
            status = .noPermission
            return
        }
        guard viewers > 0 else { return }
        guard let deviceID = Self.mv7InputDevice() else { log.error("meter: MV7 input not found"); status = .noDevice; return }
        log.notice("meter: MV7 device id \(deviceID)")

        let engine = AVAudioEngine()
        let input = engine.inputNode
        guard let unit = input.audioUnit else { status = .failed("no input unit"); return }
        var id = deviceID
        let err = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                       kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard err == noErr else { status = .failed("couldn't select the MV7 (\(err))"); return }

        let format = input.inputFormat(forBus: 0)
        log.notice("meter: format \(format.description, privacy: .public)")
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let db = Self.peakDb(of: buffer)
            Task { @MainActor in self?.ingest(db) }
        }
        // The graph only pulls input when something downstream consumes it:
        // feed a muted mixer so the tap receives buffers without any playback.
        let sink = AVAudioMixerNode()
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)
        engine.connect(sink, to: engine.mainMixerNode, format: format)
        sink.outputVolume = 0
        do {
            try engine.start()
            self.engine = engine
            status = .running
            log.notice("meter: running")
        } catch {
            input.removeTap(onBus: 0)
            status = .failed(error.localizedDescription)
            log.error("meter: start failed \(error.localizedDescription)")
        }
    }

    private func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        level = 0
        peakDb = -120
        if status == .running { status = .idle }
    }

    private func ingest(_ db: Double) {
        let target = max(0, min(1, (db - Self.floorDb) / -Self.floorDb))
        // Fast attack, slower release, like a hardware meter.
        level = target > level ? target : level * 0.85 + target * 0.15
        peakDb = db > peakDb ? db : max(db, peakDb - 0.5)
    }

    nonisolated private static func peakDb(of buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData else { return -120 }
        var peak: Float = 0
        for ch in 0..<Int(buffer.format.channelCount) {
            let samples = data[ch]
            for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(samples[i])) }
        }
        return peak > 0 ? Double(20 * log10(peak)) : -120
    }

    /// Finds the CoreAudio input device whose name contains "MV7".
    nonisolated static func mv7InputDevice() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { id in
            hasInput(id) && (name(of: id)?.localizedCaseInsensitiveContains("MV7") ?? false)
        }
    }

    nonisolated private static func name(of id: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    nonisolated private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                              mScope: kAudioObjectPropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.contains { $0.mNumberChannels > 0 }
    }
}

extension LevelMeter {
    /// One-line reading for the UI, in plain language.
    var hint: String {
        switch status {
        case .noPermission: return "Allow microphone access in System Settings to see your level."
        case .noDevice: return "Can't find the MV7's audio input."
        case .failed(let why): return "Level meter unavailable: \(why)."
        case .idle: return "Starting the level meter..."
        case .running:
            if peakDb > -3 { return "Peaking near 0 dBFS. Turn the gain down." }
            if peakDb < -40 { return "Very quiet. Move closer or raise the gain." }
            return "Peaks stay below -3 dBFS. Good."
        }
    }

    var peakText: String {
        status == .running && peakDb > -100 ? String(format: "%.0f dBFS", peakDb) : "-"
    }
}
