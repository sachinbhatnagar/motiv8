import SwiftUI

struct PopoverView: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Motiv8").font(.title2.weight(.semibold))
            Text("Core \(coreVersion())")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            Divider()
            Button("Open Motiv8") {
                openWindow(id: "main")
                NSApp.activate()
            }
            Button("Quit Motiv8") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(16)
        .frame(width: 300)
    }
}
