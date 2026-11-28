import SwiftUI

/// Click to record a global shortcut. Esc cancels, Delete clears.
struct ShortcutRecorder: View {
    let shortcut: Shortcut?
    let onChange: (Shortcut?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button { recording ? stop() : start() } label: {
            HStack {
                if recording {
                    Text("Press the keys you want to use").font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                    Spacer()
                    Text("Esc to cancel").font(Typeface.ui(11)).foregroundStyle(Palette.ink3)
                } else if let shortcut {
                    KeyCaps(keys: shortcut.keys)
                    Spacer()
                    Text("Change").font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.link)
                } else {
                    Text("Record shortcut").font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.link)
                    Spacer()
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .overlay(RoundedRectangle(cornerRadius: Radius.control)
                .strokeBorder(recording ? Palette.live : Palette.seam, lineWidth: recording ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(shortcut.map { "Shortcut \($0.keys.joined(separator: " "))" } ?? "Record shortcut")
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        HotkeyCenter.shared.isPaused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case 53: stop()                                   // Esc
            case 51, 117: onChange(nil); stop()               // Delete
            default:
                if let s = Shortcut(event: event) { onChange(s); stop() } else { NSSound.beep() }
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        HotkeyCenter.shared.isPaused = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct HotkeysPage: View {
    @Environment(AppModel.self) private var model
    @State private var settings = HotkeySettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("HOTKEYS").font(Typeface.head(52)).tracking(-0.5)
            HStack(alignment: .top, spacing: 48) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Mute").font(Typeface.ui(14, .semibold))
                    PosterSegmented(options: MuteBehaviour.allCases.map { ($0, $0.label) }, selection: settings.behaviour) {
                        settings.behaviour = $0
                    }
                    Text(settings.behaviour.hint).font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                    ShortcutRecorder(shortcut: settings.muteShortcut) { settings.muteShortcut = $0 }
                    if settings.muteShortcut == nil {
                        Text("No shortcut yet. Pick one your streaming and call apps don't use.")
                            .font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
                    }
                    Rectangle().fill(Palette.seam).frame(height: 1)
                    PosterCheck(title: "Show the on-screen badge", hint: "when mute changes", isOn: settings.showBadge) { settings.showBadge = $0 }
                    PosterCheck(title: "Play a click", hint: "when mute changes", isOn: settings.playClick) { settings.playClick = $0 }
                    PosterCheck(title: "Mute when the screen locks", isOn: settings.muteOnLock) { settings.muteOnLock = $0 }
                }
                .frame(width: 440)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Scenes").font(Typeface.ui(14, .semibold))
                    Text("Jump straight to a scene from any app.").font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                        .padding(.bottom, 6)
                    ForEach(model.scenes) { scene in
                        HStack(spacing: 16) {
                            Text(scene.displayName).font(Typeface.head(20, .bold)).tracking(0.3).lineLimit(1)
                            Spacer()
                            ShortcutRecorder(shortcut: settings.sceneShortcuts[scene.id]) { settings.sceneShortcuts[scene.id] = $0 }
                                .frame(width: 230)
                        }
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) { Rectangle().fill(Palette.seam).frame(height: 1) }
                    }
                }
            }
        }
        .padding(.horizontal, 40).padding(.vertical, 28)
    }
}

struct AutomationsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var automations = Automations.shared

    private struct Rule: Identifiable {
        let scene: FfiScene
        let app: FfiAppRef
        var id: String { scene.id + "/" + app.bundleId }
    }

    private var rules: [Rule] { model.scenes.flatMap { s in s.apps.map { Rule(scene: s, app: $0) } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("AUTOMATIONS").font(Typeface.head(52)).tracking(-0.5)
                    Text("When an app comes to the front, Motiv8 switches to its scene and stays there until another rule fires.")
                        .font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                }
                Spacer()
                SnapMenu {
                    ForEach(model.scenes) { scene in
                        Button(scene.name) { addRule(to: scene) }
                    }
                } label: {
                    Label("Add rule", systemImage: "plus").font(Typeface.ui(12, .semibold))
                }
                .menuStyle(.borderlessButton).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.live))
                .foregroundStyle(Palette.liveInk)
            }
            PosterCheck(title: "Switch scenes automatically", isOn: automations.isEnabled, tip: Tip.automations) { automations.isEnabled = $0 }
            if automations.isManual {
                HStack(spacing: 8) {
                    Text("Paused while Manual is selected. Applying any scene resumes them.")
                        .font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                    Button("Resume now") { automations.isManual = false }
                        .buttonStyle(.plain).font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.link)
                }
            }
            VStack(spacing: 0) {
                row(header: true, icon: nil, app: "App", scene: nil, last: "Last switched", on: nil)
                if rules.isEmpty {
                    Text("No rules yet. Add one to switch scenes when an app comes to the front.")
                        .font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(rules) { rule in
                    row(header: false, icon: Automations.icon(for: rule.app.bundleId), app: rule.app.name, scene: rule,
                        last: automations.lastFired[rule.app.bundleId].map { $0.formatted(.relative(presentation: .named)) } ?? "Never",
                        on: rule)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
            .clipShape(RoundedRectangle(cornerRadius: Radius.control))
            .opacity(automations.isEnabled ? 1 : 0.5)
            Text("When no rule matches, Motiv8 keeps the current scene.")
                .font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
        }
        .padding(.horizontal, 40).padding(.vertical, 28)
    }

    /// Redraws an icon into a plain 44x44 sRGB bitmap.
    private static func flattened(_ icon: NSImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 44, height: 44, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        icon.draw(in: NSRect(x: 0, y: 0, width: 44, height: 44))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private func row(header: Bool, icon: NSImage?, app: String, scene: Rule?, last: String, on: Rule?) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                if let icon {
                    // ImageRenderer washes out the whole snapshot when it draws a multi-representation
                    // app icon, so snapshots get a flattened bitmap of it instead.
                    if isSnapshot, let cg = Self.flattened(icon) {
                        Image(decorative: cg, scale: 2).resizable().frame(width: 22, height: 22)
                    } else {
                        Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                    }
                }
                Text(app).font(header ? Typeface.ui(11, .semibold) : Typeface.ui(13, .medium))
                    .foregroundStyle(header ? Palette.ink3 : Palette.ink)
            }
            .frame(width: 280, alignment: .leading)
            Group {
                if let rule = scene {
                    SnapMenu {
                        ForEach(model.scenes) { target in
                            Button(target.name) { move(rule, to: target) }
                        }
                    } label: {
                        Text(rule.scene.displayName).font(Typeface.head(16, .bold)).tracking(0.3)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                } else {
                    Text("Scene").font(Typeface.ui(11, .semibold)).foregroundStyle(Palette.ink3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(last).font(header ? Typeface.ui(11, .semibold) : Typeface.ui(12))
                .foregroundStyle(header ? Palette.ink3 : Palette.ink2)
                .frame(width: 150, alignment: .leading)
            Group {
                if let rule = on {
                    HStack(spacing: 14) {
                        PosterCheck(title: "", isOn: rule.app.enabled) { setEnabled(rule, $0) }
                            .accessibilityLabel("Rule for \(rule.app.name) enabled")
                        Button { remove(rule) } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.ink3)
                        }
                        .buttonStyle(.plain).help("Remove rule").accessibilityLabel("Remove rule for \(rule.app.name)")
                    }
                } else {
                    Text("On").font(Typeface.ui(11, .semibold)).foregroundStyle(Palette.ink3)
                }
            }
            .frame(width: 80, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .frame(height: header ? 34 : 52)
        .background(header ? Palette.well : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.seam).frame(height: 1) }
    }

    private func addRule(to scene: FfiScene) {
        guard let app = Automations.pickApp() else { return }
        // An app belongs to one scene: drop it from any other scene first.
        for var other in model.scenes where other.apps.contains(where: { $0.bundleId == app.bundleId }) && other.id != scene.id {
            other.apps.removeAll { $0.bundleId == app.bundleId }
            model.saveScene(other)
        }
        var target = model.scenes.first { $0.id == scene.id } ?? scene
        if !target.apps.contains(where: { $0.bundleId == app.bundleId }) { target.apps.append(app) }
        model.saveScene(target)
    }

    private func move(_ rule: Rule, to target: FfiScene) {
        guard target.id != rule.scene.id else { return }
        var from = rule.scene
        from.apps.removeAll { $0.bundleId == rule.app.bundleId }
        model.saveScene(from)
        var to = model.scenes.first { $0.id == target.id } ?? target
        to.apps.append(rule.app)
        model.saveScene(to)
    }

    private func setEnabled(_ rule: Rule, _ on: Bool) {
        var s = rule.scene
        if let i = s.apps.firstIndex(where: { $0.bundleId == rule.app.bundleId }) { s.apps[i].enabled = on }
        model.saveScene(s)
    }

    private func remove(_ rule: Rule) {
        var s = rule.scene
        s.apps.removeAll { $0.bundleId == rule.app.bundleId }
        model.saveScene(s)
    }
}
