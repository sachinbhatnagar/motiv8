import AppKit
import Observation

/// Switches scenes when an app with a rule comes to the front. Sticky: the
/// scene stays until another rule fires (no rule match keeps the current one),
/// and a rule never re-applies the scene that was applied last, so tweaks made
/// while bouncing between Motiv8 and the recording app survive.
@MainActor
@Observable
final class Automations {
    static let shared = Automations()

    var isEnabled = UserDefaults.standard.object(forKey: "automationsEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "automationsEnabled") }
    }
    /// Manual mode: the user is adjusting by hand, so no rule fires until a scene is applied.
    var isManual = UserDefaults.standard.bool(forKey: "manualMode") {
        didSet { UserDefaults.standard.set(isManual, forKey: "manualMode") }
    }
    /// The scene most recently applied, by a rule or by hand.
    @ObservationIgnored var lastAppliedSceneId: String?

    /// bundle id -> last time its rule switched the scene.
    private(set) var lastFired: [String: Date] =
        (UserDefaults.standard.dictionary(forKey: "automationsLastFired") as? [String: Date]) ?? [:]

    @ObservationIgnored private var observer: NSObjectProtocol?

    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let bundleId = app?.bundleIdentifier else { return }
            MainActor.assumeIsolated { Automations.shared.appActivated(bundleId) }
        }
    }

    private func appActivated(_ bundleId: String) {
        let model = AppModel.shared
        guard isEnabled, !isManual, model.device != nil,
              let sceneId = model.core.sceneForApp(bundleId: bundleId),
              sceneId != model.activeSceneId, sceneId != lastAppliedSceneId,
              model.applyingSceneId == nil else { return }
        model.applyScene(id: sceneId)
        lastFired[bundleId] = Date()
        UserDefaults.standard.set(lastFired, forKey: "automationsLastFired")
    }

    /// Lets the user pick an app from /Applications.
    static func pickApp() -> FfiAppRef? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Choose app"
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        return FfiAppRef(bundleId: id, name: name, enabled: true)
    }

    static func icon(for bundleId: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}
