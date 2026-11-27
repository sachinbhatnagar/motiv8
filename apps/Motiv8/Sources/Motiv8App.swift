import SwiftUI

/// Placeholder shell. Real screens arrive after the Phase 3 design review.
@main
struct Motiv8App: App {
    var body: some Scene {
        MenuBarExtra("Motiv8", systemImage: "mic.fill") {
            PopoverView()
        }
        .menuBarExtraStyle(.window)

        Window("Motiv8", id: "main") {
            MainWindowView()
        }
        .defaultSize(width: 880, height: 600)
    }
}
