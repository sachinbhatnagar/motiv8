import SwiftUI
import UniformTypeIdentifiers

extension FfiScene: @unchecked Sendable {}
extension FfiScene: Identifiable {}

extension UTType {
    /// A single exported Motiv8 scene (JSON inside).
    static let motiv8Scene = UTType(exportedAs: "io.github.sachinbhatnagar.motiv8.scene", conformingTo: .json)
}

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
        guard let serial = device?.serial else { return nil }
        return try? core.captureScene(serial: serial, name: name)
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

    func exportScene(_ scene: FfiScene) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.motiv8Scene]
        panel.nameFieldStringValue = "\(scene.name).motiv8scene"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try core.exportScene(id: scene.id, path: url.path) } catch { notice = Self.describe(error) }
    }

    /// Returns the first imported scene so the UI can select it.
    func importScenes() -> FfiScene? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.motiv8Scene, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let added = try core.importScenes(path: url.path)
            scenes = core.scenes()
            notice = added.count == 1 ? "Imported \(added[0].name)." : "Imported \(added.count) scenes."
            return added.first
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    func refreshActiveScene() {
        activeSceneId = device.flatMap { core.activeSceneId(serial: $0.serial) }
    }
}
