import AppKit

/// Starts background services at launch (they must work with no window open)
/// and handles motiv8:// links.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if SnapshotRunner.outputDir != nil { return }
        #endif
        AppAppearance.apply(UserDefaults.standard.string(forKey: "appearance") ?? "system")
        AppModel.shared.start()
        NoiseCancel.shared.refresh()
        _ = Updater.shared
        HotkeyCenter.shared.install()
        Automations.shared.start()
        DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if HotkeySettings.shared.muteOnLock { AppModel.shared.setMuted(true, announce: false) }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { URLRouter.handle($0) }
    }
}

/// motiv8://mute | identify (always) and, when allowed, unmute | toggle-mute |
/// scene/<name or id> | set?<name>=<value>
enum URLRouter {
    @MainActor
    static func handle(_ url: URL) {
        guard url.scheme == "motiv8" else { return }
        let model = AppModel.shared
        let path = url.pathComponents.filter { $0 != "/" }
        // Muting and identifying are always safe. Anything that can unmute or
        // change the sound needs the user's opt-in (Device page).
        let safe = ["mute", "identify"]
        guard safe.contains(url.host() ?? "") || HotkeySettings.shared.allowURLControl else {
            model.notice = "A link tried to control your mic. Allow it under Device > Allow links to control the mic."
            return
        }
        switch url.host() {
        case "mute": model.setMuted(true, announce: true)
        case "unmute": model.setMuted(false, announce: true)
        case "toggle-mute": model.setMuted(!(model.device?.isMuted ?? false), announce: true)
        case "identify": model.identify()
        case "scene":
            guard let key = path.first?.removingPercentEncoding,
                  let scene = model.scenes.first(where: { $0.id == key || $0.name.caseInsensitiveCompare(key) == .orderedSame })
            else { model.notice = "No scene called \(path.first ?? "that")."; return }
            model.applyScene(scene)
        case "set":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            for item in items {
                do { model.apply(try parseSetting(name: item.name, value: item.value ?? "")) } catch {
                    model.notice = AppModel.describe(error)
                }
            }
        default:
            model.notice = "Motiv8 doesn't know the link \(url.absoluteString)."
        }
    }
}
