#if DEBUG
import SwiftUI
import AppKit

/// `-snapshot <dir>`: renders the real views offscreen to PNGs, then quits.
/// Used for design review and visual regression without screen-capture rights.
@MainActor
enum SnapshotRunner {
    static var outputDir: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "-snapshot"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }

    static func run(model: AppModel, to dir: URL) {
        Task { @MainActor in
            model.start()
            for _ in 0..<100 where model.device == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for scheme in [ColorScheme.dark, .light] {
                let name = scheme == .dark ? "dark" : "light"
                render(PopoverView(), model: model, scheme: scheme,
                       size: nil, to: dir.appendingPathComponent("popover-\(name).png"))
                render(MainWindowView(page: .scenes, scene: "podcast"), model: model, scheme: scheme,
                       size: CGSize(width: 1100, height: 760), to: dir.appendingPathComponent("window-scene-podcast-\(name).png"))
                for page in Page.allCases {
                    render(MainWindowView(page: page), model: model, scheme: scheme,
                           size: CGSize(width: 1100, height: 760),
                           to: dir.appendingPathComponent("window-\(page.rawValue.lowercased())-\(name).png"))
                }
            }
            NSApp.terminate(nil)
        }
    }

    private static func render<V: View>(_ view: V, model: AppModel, scheme: ColorScheme, size: CGSize?, to url: URL) {
        let content = view
            .environment(model)
            .environment(\.colorScheme, scheme)
            .environment(\.isSnapshot, true)
            .frame(width: size?.width, height: size?.height)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        // Dynamic NSColors resolve against the current drawing appearance.
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
        appearance.performAsCurrentDrawingAppearance {
            guard let cg = renderer.cgImage else { return }
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
#endif
