import AppKit
import ServiceManagement

/// Removes what the installer put on the Mac: the Motiv8 Mic driver, the app itself
/// (only when it runs from /Applications) and the installer receipts. macOS asks
/// for the administrator password once, then Core Audio restarts without the driver.
@MainActor
enum Uninstaller {
    enum Failure: LocalizedError {
        case cancelled, failed(String)
        var errorDescription: String? {
            switch self {
            case .cancelled: nil
            case .failed(let why): "Couldn't uninstall Motiv8: \(why)"
            }
        }
    }

    static func run(deleteScenes: Bool) throws {
        let app = Bundle.main.bundlePath
        // Development builds live in DerivedData; never delete those.
        let removeApp = app.hasPrefix("/Applications/") && app.hasSuffix(".app") && !app.contains("'")
        var steps = [
            "/bin/rm -rf /Library/Audio/Plug-Ins/HAL/Motiv8Mic.driver",
            "/usr/sbin/pkgutil --forget io.github.sachinbhatnagar.motiv8 >/dev/null 2>&1",
            "/usr/sbin/pkgutil --forget io.github.sachinbhatnagar.motiv8.mic >/dev/null 2>&1",
        ]
        if removeApp { steps.append("/bin/rm -rf '\(app)'") }
        // Core Audio only notices a removed driver on restart; launchd starts it again.
        steps.append("/usr/bin/killall coreaudiod")
        let shell = steps.joined(separator: "; ") + "; true"
        let source = "do shell script \"\(shell)\" with prompt \"Motiv8 needs your password to remove the Motiv8 Mic.\" with administrator privileges"

        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            // -128 is "user cancelled" from the password prompt.
            if (error[NSAppleScript.errorNumber] as? Int) == -128 { throw Failure.cancelled }
            throw Failure.failed(error[NSAppleScript.errorMessage] as? String ?? "unknown error")
        }

        try? SMAppService.mainApp.unregister()
        if deleteScenes {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.removeItem(at: support.appendingPathComponent("Motiv8"))
            if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        }
        NSApp.terminate(nil)
    }
}
