import SwiftUI

@main
struct Motiv8App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("showInDock") private var showInDock = false

    init() {
        NSApplication.shared.setActivationPolicy(
            UserDefaults.standard.bool(forKey: "showInDock") ? .regular : .accessory)
        #if DEBUG
        if let dir = SnapshotRunner.outputDir {
            let model = self._model.wrappedValue
            DispatchQueue.main.async { SnapshotRunner.run(model: model, to: dir) }
        }
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(model)
                .preferredColorScheme(scheme)
        } label: {
            // Menu-bar glyph doubles as a mute indicator.
            Image(nsImage: model.device?.isMuted == true ? MenuBarIcon.muted : MenuBarIcon.live)
        }
        .menuBarExtraStyle(.window)

        Window("Motiv8", id: "main") {
            MainWindowView()
                .environment(model)
                .preferredColorScheme(scheme)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 760)
        // Menu-bar apps start windowless; `-showWindow` opens it (dev and first run).
        .defaultLaunchBehavior(CommandLine.arguments.contains("-showWindow") ? .presented : .suppressed)
    }

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }
}
