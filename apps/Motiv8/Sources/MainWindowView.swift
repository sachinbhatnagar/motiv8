import SwiftUI

struct MainWindowView: View {
    var body: some View {
        ContentUnavailableView(
            "No microphone yet",
            systemImage: "mic.badge.plus",
            description: Text("Device control lands in Phase 4. Rust core \(coreVersion()).")
        )
        .frame(minWidth: 640, minHeight: 420)
    }
}
