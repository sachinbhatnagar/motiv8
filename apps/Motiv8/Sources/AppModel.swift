import SwiftUI
import Observation

extension DeviceSnapshot: @unchecked Sendable {}
extension FfiSetting: @unchecked Sendable {}

/// Single source of truth for the UI. Mirrors the Rust core's device state and
/// applies settings optimistically, rolling back if the mic refuses.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var devices: [String: DeviceSnapshot] = [:]
    var selectedSerial: String?
    /// Last user-facing problem, shown briefly in the UI.
    var notice: String?
    let simulated: Bool
    let meter = LevelMeter()
    /// Saved scenes, in the user's order.
    var scenes: [FfiScene] = []
    /// The saved scene the mic currently matches, if any.
    var activeSceneId: String?
    /// Scene being sent to the mic (mode changes take ~2 s).
    var applyingSceneId: String?

    @ObservationIgnored let core = Motiv8Core()
    @ObservationIgnored private var bridge: CoreBridge?

    init(simulated: Bool = ProcessInfo.processInfo.environment["MOTIV8_SIMULATED"] == "1"
                            || CommandLine.arguments.contains("-simulated")) {
        self.simulated = simulated
    }

    var device: DeviceSnapshot? {
        guard let serial = selectedSerial ?? devices.keys.sorted().first else { return nil }
        return devices[serial]
    }

    func start() {
        guard bridge == nil else { return }
        let bridge = CoreBridge(model: self)
        self.bridge = bridge
        openScenes()
        do {
            try core.start(listener: bridge, simulated: simulated)
        } catch {
            notice = error.localizedDescription
        }
    }

    /// Latest unsent value per kind of setting (e.g. while a slider is dragged).
    @ObservationIgnored private var pending: [String: FfiSetting] = [:]
    @ObservationIgnored private var draining: Set<String> = []

    /// Applies a setting to the selected mic. The UI updates at once; values of
    /// the same kind are coalesced so a fast slider only sends its newest step.
    func apply(_ setting: FfiSetting) {
        guard let serial = device?.serial else { return }
        if var snap = devices[serial] {
            snap.applyOptimistically(setting)
            devices[serial] = snap
        }
        let key = setting.kind
        pending[key] = setting
        guard !draining.contains(key) else { return }
        draining.insert(key)
        let core = self.core
        Task.detached(priority: .userInitiated) {
            while let next = await self.takePending(key) {
                do {
                    try core.set(serial: serial, setting: next)
                } catch {
                    let fresh = core.snapshot(serial: serial)
                    let message = Self.describe(error)
                    await MainActor.run {
                        if let fresh { self.devices[serial] = fresh }
                        self.notice = message
                    }
                }
            }
        }
    }

    private func takePending(_ key: String) -> FfiSetting? {
        guard let next = pending.removeValue(forKey: key) else {
            draining.remove(key)
            return nil
        }
        return next
    }

    func identify() {
        guard let serial = device?.serial else { return }
        let core = self.core
        Task.detached { try? core.identify(serial: serial) }
    }

    func toggleMute() {
        apply(.micMute(on: !(device?.micMute ?? false)))
    }

    /// Plain-language message for anything the core throws.
    nonisolated static func describe(_ error: Error) -> String {
        guard let error = error as? FfiError else { return error.localizedDescription }
        switch error {
        case .Locked: return "Auto Level controls this. Switch to Manual first."
        case .Timeout: return "The mic didn't answer. Check the USB cable."
        case .Disconnected, .NotConnected: return "The mic was disconnected."
        case .Rejected(let message), .Invalid(let message), .Io(let message):
            return "The mic refused that change (\(message))."
        case .Scenes(let message):
            return message.prefix(1).uppercased() + message.dropFirst() + "."
        }
    }

    // Called by the bridge on the main actor.
    fileprivate func upsert(_ snap: DeviceSnapshot) {
        let isNew = devices[snap.serial] == nil
        devices[snap.serial] = snap
        refreshActiveScene()
        if isNew { NoiseCancel.shared.refresh() }
    }
    fileprivate func remove(_ serial: String) {
        devices.removeValue(forKey: serial)
        if selectedSerial == serial { selectedSerial = nil }
        NoiseCancel.shared.refresh()
    }
}

/// Receives core callbacks on a Rust thread and hops to the main actor.
private final class CoreBridge: CoreListener, @unchecked Sendable {
    weak var model: AppModel?
    init(model: AppModel) { self.model = model }

    func attached(device: DeviceSnapshot) { deliver { $0.upsert(device) } }
    func changed(device: DeviceSnapshot) { deliver { $0.upsert(device) } }
    func detached(serial: String) { deliver { $0.remove(serial) } }

    private func deliver(_ work: @escaping @MainActor (AppModel) -> Void) {
        Task { @MainActor [weak self] in
            if let model = self?.model { work(model) }
        }
    }
}

extension DeviceSnapshot {
    /// Mirrors what the mic will echo, so the UI responds instantly.
    mutating func applyOptimistically(_ setting: FfiSetting) {
        switch setting {
        case .micMute(let on): micMute = on
        case .gainSteps(let steps): gainSteps = steps
        case .headphoneVolume(let db): headphoneVolumeDb = db
        case .mode(let mode): self.mode = mode
        case .panelLock(let on): panelLock = on
        case .ledMeter(let on): ledMeter = on
        case .ledDim(let on): ledDim = on
        case .eq(let eq): self.eq = eq
        case .compressor(let c): compressor = c
        case .limiter(let on): limiter = on
        case .monitorMix(let p): monitorMix = p
        }
    }

    var isMuted: Bool { micMute ?? false }
    var isManual: Bool { mode == .manual }
    var gainDb: Double? { gainSteps.map { Double($0) * 1.5 } }

    var position: FfiPosition? {
        if case .autoLevel(let p, _) = mode { return p }
        return nil
    }

    var tone: FfiTone? {
        if case .autoLevel(_, let t) = mode { return t }
        return nil
    }
}

extension Double {
    /// "27" or "25.5"
    var dbText: String { truncatingRemainder(dividingBy: 1) == 0 ? String(Int(self)) : String(format: "%.1f", self) }
}

extension FfiSetting {
    /// Settings with the same kind replace each other while queued.
    var kind: String {
        switch self {
        case .micMute: "mute"
        case .gainSteps: "gain"
        case .headphoneVolume: "volume"
        case .mode: "mode"
        case .panelLock: "lock"
        case .ledMeter: "meter"
        case .ledDim: "dim"
        case .eq: "eq"
        case .compressor: "compressor"
        case .limiter: "limiter"
        case .monitorMix: "mix"
        }
    }
}
