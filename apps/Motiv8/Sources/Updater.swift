import Sparkle
import Observation

/// Sparkle auto-updates. The feed and public key live in Info.plist
/// (SUFeedURL, SUPublicEDKey); updates are EdDSA-signed at release time.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    @ObservationIgnored private let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkNow() { controller.checkForUpdates(nil) }
}
