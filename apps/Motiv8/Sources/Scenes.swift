import SwiftUI

extension FfiScene: @unchecked Sendable {}
extension FfiScene: Identifiable {}

extension FfiScene {
    var displayName: String { name.uppercased() }
    var trigger: String? { apps.first?.name }
    var isManual: Bool { mode == .manual }

    var detail: String {
        switch mode {
        case .manual:
            let parts = [eq.map(\.label), compressor.map(\.label)].compactMap { $0 }
            return (["Manual"] + parts).joined(separator: " · ")
        case .autoLevel(let p, let t):
            return "Auto · \(p.label) · \(t.label)"
        }
    }

    var position: FfiPosition? { if case .autoLevel(let p, _) = mode { return p } else { return nil } }
    var tone: FfiTone? { if case .autoLevel(_, let t) = mode { return t } else { return nil } }
}

extension FfiEq {
    var label: String {
        switch self {
        case .flat: "Flat"
        case .highPass: "High pass"
        case .presenceBoost: "Presence"
        case .highPassAndPresenceBoost: "Both"
        }
    }
}

extension FfiCompressor {
    var label: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .medium: "Medium"
        case .heavy: "Heavy"
        }
    }
}

/// Scene operations. Storage, validation and matching live in the Rust core.
extension AppModel {
    var activeScene: FfiScene? { scenes.first { $0.id == activeSceneId } }

    func openScenes() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(simulated ? "Motiv8 Demo" : "Motiv8", isDirectory: true)
        do {
            scenes = try core.openScenes(dir: dir.path)
        } catch {
            notice = "Couldn't load your scenes. \(Self.describe(error))"
        }
    }

    func applyScene(_ scene: FfiScene) {
        NoiseCancel.shared.level = scene.noise
        Automations.shared.isManual = false
        Automations.shared.lastAppliedSceneId = scene.id
        guard let serial = device?.serial else { return }
        applyingSceneId = scene.id
        let core = self.core
        Task.detached(priority: .userInitiated) {
            var failure: String?
            do { try core.applyScene(serial: serial, id: scene.id) } catch { failure = Self.describe(error) }
            await MainActor.run {
                self.applyingSceneId = nil
                if let failure { self.notice = failure }
                self.refreshActiveScene()
            }
        }
    }

    @discardableResult
    func saveScene(_ scene: FfiScene) -> FfiScene? {
        do {
            let saved = try core.saveScene(scene: scene)
            scenes = core.scenes()
            refreshActiveScene()
            return saved
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    func deleteScene(_ scene: FfiScene) {
        do {
            try core.deleteScene(id: scene.id)
            scenes = core.scenes()
            refreshActiveScene()
        } catch {
            notice = Self.describe(error)
        }
    }

    /// The mic's current settings as a new, unsaved scene (empty id).
    func captureCurrent(named name: String) -> FfiScene? {
        guard let serial = device?.serial, var scene = try? core.captureScene(serial: serial, name: name) else { return nil }
        scene.noise = NoiseCancel.shared.level
        return scene
    }

    func nextSceneName() -> String {
        let taken = Set(scenes.map { $0.name.lowercased() })
        var n = 1
        while true {
            let candidate = n == 1 ? "New scene" : "New scene \(n)"
            if !taken.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    /// The core matches mic settings; noise cancellation lives in the app, so it's checked here.
    func refreshActiveScene() {
        let id = device.flatMap { core.activeSceneId(serial: $0.serial) }
        activeSceneId = scenes.first { $0.id == id && $0.noise == NoiseCancel.shared.level }?.id
    }
}
