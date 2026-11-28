import SwiftUI
import ServiceManagement

enum Page: String, CaseIterable, Identifiable {
    case scenes = "Scenes", automations = "Automations", hotkeys = "Hotkeys", device = "Device", about = "About"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .scenes: "music.note.list"
        case .automations: "macwindow"
        case .hotkeys: "keyboard"
        case .device: "slider.horizontal.3"
        case .about: "info.circle"
        }
    }
    var tip: String {
        switch self {
        case .scenes: "Saved setups for podcasts, calls, streaming and more. Apply one with a click."
        case .automations: "Switch scenes on their own when you open certain apps."
        case .hotkeys: "Keyboard shortcuts to mute or switch scenes from any app."
        case .device: "Mic lights, touch panel, noise cancellation and app settings."
        case .about: "About Motiv8"
        }
    }
}

struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var page: Page
    private let initialScene: String?

    init(page: Page = .scenes, scene: String? = nil) {
        _page = State(initialValue: page)
        initialScene = scene
    }

    var body: some View {
        VStack(spacing: 0) {
            Toolbar(page: $page)
            if let d = model.device {
                Strip(device: d)
                Group {
                    switch page {
                    case .scenes: ScenesPage(device: d, selected: initialScene ?? "current")
                    case .automations: Scrolling { AutomationsPage() }
                    case .hotkeys: Scrolling { HotkeysPage() }
                    case .device: DevicePage(device: d)
                    case .about: Scrolling { AboutPage() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("NO MIC").font(Typeface.head(96)).tracking(-1).foregroundStyle(Palette.ink3)
                    Text("Plug your MV7 in over USB. Motiv8 finds it on its own.")
                        .font(Typeface.ui(14)).foregroundStyle(Palette.ink2)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background(Palette.ground)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowChrome())
        .overlay(alignment: .bottom) { NoticeBar() }
        .frame(minWidth: 960, minHeight: 680)
        .task { model.start() }
        .onAppear {
            model.meter.acquire()
            // Dock icon only while the window is open; the menu bar is home otherwise.
            if !isSnapshot { NSApp.setActivationPolicy(.regular); NSApp.activate() }
        }
        .onDisappear {
            model.meter.release()
            if !isSnapshot { NSApp.setActivationPolicy(.accessory) }
        }
    }
}

/// Gives the window a unified toolbar (so the traffic lights sit centred in a
/// 52 pt bar, as designed) while our own bar draws underneath it.
private struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromeView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.toolbar == nil else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            let toolbar = NSToolbar(identifier: "motiv8.main")
            toolbar.showsBaselineSeparator = false
            window.toolbar = toolbar
            window.toolbarStyle = .unified
        }
    }
}

private struct Toolbar: View {
    @Environment(AppModel.self) private var model
    @Binding var page: Page

    var body: some View {
        HStack(spacing: 4) {
            MicPicker()
                .padding(.leading, 84) // clear the traffic lights
            Rectangle().fill(.clear).frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
            ForEach(Page.allCases.filter { $0 != .about }) { p in
                Button { page = p } label: {
                    Label(p.rawValue, systemImage: p.icon)
                        .font(Typeface.ui(12, .medium))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background {
                            if page == p {
                                RoundedRectangle(cornerRadius: Radius.control).fill(Palette.knob)
                                    .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(p.tip)
                .accessibilityAddTraits(page == p ? .isSelected : [])
            }
            // The mark doubles as the About button, set apart at the far right.
            Button { page = .about } label: {
                M8Mark()
                    .padding(3)
                    .background {
                        if page == .about {
                            RoundedRectangle(cornerRadius: Radius.control + 2).strokeBorder(Palette.seam)
                                .background(RoundedRectangle(cornerRadius: Radius.control + 2).fill(Palette.knob))
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 20)
            .help("About Motiv8")
            .accessibilityLabel("About Motiv8")
            .accessibilityAddTraits(page == .about ? .isSelected : [])
        }
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(Palette.well)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.seam).frame(height: 1) }
    }
}

/// Bordered device box: live dot, name, link details; a menu when several mics are connected.
private struct MicPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let devices = model.devices.values.sorted { $0.serial < $1.serial }
        Group {
            if devices.count > 1 {
                SnapMenu {
                    ForEach(devices, id: \.serial) { d in
                        Button("Shure MV7 (\(d.serial.suffix(4)))") { model.selectedSerial = d.serial }
                    }
                } label: { label }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            } else {
                label
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var label: some View {
        HStack(spacing: 8) {
            if let d = model.device {
                Circle().fill(Palette.signal).frame(width: 7, height: 7)
                Text("Shure MV7").font(Typeface.ui(13, .semibold)).foregroundStyle(Palette.ink)
                Text(meta(d)).font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
            } else {
                Circle().strokeBorder(Palette.ink3, lineWidth: 1.5).frame(width: 7, height: 7)
                Text("No mic connected").font(Typeface.ui(13, .semibold)).foregroundStyle(Palette.ink2)
            }
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.ink3)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
    }

    private func meta(_ d: DeviceSnapshot) -> String {
        var parts = ["USB"]
        if let r = d.sampleRate { parts.append(String(format: "%.1f kHz", Double(r) / 1000)) }
        return parts.joined(separator: " · ")
    }
}

/// The headliner as a full-width strip on every page.
private struct Strip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let device: DeviceSnapshot

    var body: some View {
        HStack(spacing: 28) {
            Text(device.isMuted ? "MUTED" : "LIVE").font(Typeface.head(72)).tracking(-1).lineLimit(1).fixedSize()
            VStack(alignment: .leading, spacing: 4) {
                Text(device.mode?.title ?? "-").font(Typeface.ui(15, .semibold))
                Text(detail).font(Typeface.ui(13)).foregroundStyle(secondary)
            }
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                Text(device.gainDb.map(\.dbText) ?? "-").font(Typeface.head(44))
                Text("dB gain").font(Typeface.ui(12, .semibold)).foregroundStyle(secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Input").font(Typeface.ui(11)).foregroundStyle(secondary).help(Tip.input)
                    Spacer()
                    Text(device.isMuted ? "Muted" : model.meter.peakText).font(Typeface.ui(11, .semibold))
                }
                LEDLadder(level: device.isMuted ? 0 : model.meter.level, segments: 32,
                          lit: Palette.bandInk, off: Color.black.opacity(0.2), hot: Palette.pick)
            }
            BandButton(title: device.isMuted ? "Unmute" : "Mute",
                       systemImage: device.isMuted ? "mic" : "mic.slash") { model.toggleMute() }
                .help(Tip.mute)
        }
        .foregroundStyle(Palette.bandInk)
        .padding(.leading, 24).padding(.trailing, 20).padding(.vertical, 14)
        .background(BandBackground(muted: device.isMuted))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: device.isMuted)
    }

    private var secondary: Color { device.isMuted ? Palette.mutedInk2 : Palette.bandInk2 }
    private var detail: String {
        var s = device.mode?.detail ?? ""
        if let scene = model.activeScene { s += " · scene \(scene.name)" }
        return s
    }
}

// MARK: Scenes

private struct ScenesPage: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSnapshot
    @State private var selected: String
    @State private var pendingDelete: FfiScene?

    init(device: DeviceSnapshot, selected: String = "current") {
        self.device = device
        _selected = State(initialValue: selected)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    FieldLabel(text: "Scenes")
                    Spacer()
                    Button { newFromMic() } label: {
                        Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink2)
                    }
                    .buttonStyle(.plain).help(Tip.newScene)
                    .accessibilityLabel("New scene from the mic's current settings")
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
                currentRow
                Rectangle().fill(Palette.seam).frame(height: 1).padding(.vertical, 4)
                Scrolling {
                    VStack(spacing: 2) {
                        ForEach(model.scenes) { scene in sceneRow(scene) }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 6)
            .frame(width: 300)
            .overlay(alignment: .trailing) { Rectangle().fill(Palette.seam).frame(width: 1) }

            Scrolling {
                if let scene = model.scenes.first(where: { $0.id == selected }) {
                    SceneEditor(saved: scene, device: device) { selected = "current" }
                        .id(scene.id)
                } else {
                    LiveEditor(device: device) { newFromMic() }
                }
            }
        }
        .confirmationDialog("Delete \(pendingDelete?.name ?? "scene")?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete scene", role: .destructive) {
                if let scene = pendingDelete {
                    if selected == scene.id { selected = "current" }
                    model.deleteScene(scene)
                }
                pendingDelete = nil
            }
        } message: {
            Text("This can't be undone.")
        }
    }

    private func newFromMic() {
        guard var draft = model.captureCurrent(named: model.nextSceneName()) else { return }
        draft.apps = []
        if let saved = model.saveScene(draft) { selected = saved.id }
    }

    private func sceneRow(_ scene: FfiScene) -> some View {
        let isSel = selected == scene.id
        let isActive = model.activeSceneId == scene.id
        return Button { selected = scene.id } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(scene.displayName).font(Typeface.head(20, .bold)).tracking(0.3).lineLimit(1)
                    if isActive {
                        Circle().fill(isSel ? Palette.pickInk : Palette.signal).frame(width: 6, height: 6)
                            .accessibilityLabel("Active")
                    }
                    Spacer()
                    if let t = scene.trigger { Text(t).font(Typeface.ui(11)).opacity(0.7) }
                }
                Text(model.applyingSceneId == scene.id ? "Applying..." : scene.detail).font(Typeface.ui(12)).opacity(0.75)
            }
            .foregroundStyle(isSel ? Palette.pickInk : Palette.ink)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 4).fill(isSel ? Palette.pick : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Edit \(scene.name). Right-click to apply or delete it.")
        .contextMenu {
            Button("Apply to mic") { model.applyScene(scene) }
            Button("Edit") { selected = scene.id }
            Divider()
            Button("Delete...", role: .destructive) { pendingDelete = scene }
        }
    }

    private var currentRow: some View {
        let isSel = selected == "current"
        let manual = Automations.shared.isManual
        return Button { selected = "current"; Automations.shared.isManual = true } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("MANUAL").font(Typeface.head(20, .bold)).tracking(0.3)
                    if manual {
                        Circle().fill(isSel ? Palette.pickInk : Palette.signal).frame(width: 6, height: 6)
                            .accessibilityLabel("Active")
                    }
                }
                Text(manual ? "Automations paused" : model.activeScene.map { "Live · matches \($0.name)" } ?? "Live settings")
                    .font(Typeface.ui(12)).opacity(0.75)
            }
            .foregroundStyle(isSel ? Palette.pickInk : Palette.ink2)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(isSel ? Palette.pick : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Tip.manualRow)
    }
}

/// Editing the mic directly. Every change goes to the hardware immediately.
private struct LiveEditor: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSnapshot
    let onSaveAsScene: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("MANUAL").font(Typeface.head(52)).tracking(-0.5)
                    if Automations.shared.isManual {
                        Text("Changes go straight to the mic. Automations are paused until you apply a scene.")
                            .font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                    } else {
                        HStack(spacing: 6) {
                            Text("Changes go straight to the mic.").font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                            Button("Pause automations") { Automations.shared.isManual = true }
                                .buttonStyle(.plain).font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.link)
                        }
                    }
                }
                Spacer()
                PrimaryButton(title: "Save as scene", action: onSaveAsScene)
            }
            HStack(alignment: .top, spacing: 32) {
                voice.frame(width: 384)
                monitoring
            }
        }
        .padding(.horizontal, 32).padding(.vertical, 24)
    }

    private var voice: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Voice").font(Typeface.ui(14, .semibold))
            PosterSegmented(options: [(true, "Auto Level"), (false, "Manual")], selection: device.mode.map { $0 != .manual }, tip: Tip.mode) { auto in
                model.apply(.mode(mode: auto ? .autoLevel(position: device.position ?? .near, tone: device.tone ?? .natural) : .manual))
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Position", tip: Tip.position)
                    PosterSegmented(options: [(FfiPosition.near, "Near"), (.far, "Far")], selection: device.position, isEnabled: !device.isManual) { p in
                        model.apply(.mode(mode: .autoLevel(position: p, tone: device.tone ?? .natural)))
                    }
                }.frame(width: 130)
                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Tone", tip: Tip.tone)
                    PosterSegmented(options: [(FfiTone.dark, "Dark"), (.natural, "Natural"), (.bright, "Bright")], selection: device.tone, isEnabled: !device.isManual) { t in
                        model.apply(.mode(mode: .autoLevel(position: device.position ?? .near, tone: t)))
                    }
                }
            }
            NoiseField(selection: NoiseCancel.shared.level) { NoiseCancel.shared.level = $0 }
            if !device.isManual {
                HStack(spacing: 8) {
                    Image(systemName: "lock").font(.system(size: 11)).foregroundStyle(Palette.ink3)
                    Text("Auto Level sets gain, EQ and dynamics. Switch to Manual to edit them.")
                        .font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.well))
            }
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 7) {
                    HStack {
                        Text("Gain").font(Typeface.ui(12)).foregroundStyle(Palette.ink2).help(Tip.gain)
                        Spacer()
                        Text((device.gainDb.map(\.dbText) ?? "-") + " dB").font(Typeface.ui(12, .semibold))
                    }
                    PosterSlider(value: Int(device.gainSteps ?? 0), range: 0...24, ticks: [0, 6, 12, 18, 24], tip: Tip.gain) { v in
                        model.apply(.gainSteps(steps: UInt8(v)))
                    }
                    HStack { FieldLabel(text: "0 dB"); Spacer(); FieldLabel(text: "36 dB") }
                }
                labeled("EQ", tip: Tip.eq) {
                    PosterSegmented(options: [(FfiEq.flat, "Flat"), (.highPass, "High pass"), (.presenceBoost, "Presence"), (.highPassAndPresenceBoost, "Both")],
                                    selection: device.eq) { model.apply(.eq(eq: $0)) }
                }
                labeled("Compressor", tip: Tip.compressor) {
                    PosterSegmented(options: [(FfiCompressor.off, "Off"), (.light, "Light"), (.medium, "Medium"), (.heavy, "Heavy")],
                                    selection: device.compressor) { model.apply(.compressor(compressor: $0)) }
                }
                PosterCheck(title: "Limiter", hint: "catches sudden peaks", isOn: device.limiter ?? false, tip: Tip.limiter) {
                    model.apply(.limiter(on: $0))
                }
            }
            .opacity(device.isManual ? 1 : 0.4)
            .disabled(!device.isManual)
        }
    }

    private var monitoring: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Monitoring").font(Typeface.ui(14, .semibold))
            VStack(spacing: 7) {
                HStack { Text("Monitor mix").font(Typeface.ui(12)).foregroundStyle(Palette.ink2).help(Tip.monitorMix); Spacer(); Text(mixLabel(device.monitorMix)).font(Typeface.ui(12, .semibold)) }
                PosterSlider(value: Int(device.monitorMix ?? 13), range: 0...26, ticks: [0, 13, 26], tip: Tip.monitorMix) { model.apply(.monitorMix(position: UInt8($0))) }
                HStack { FieldLabel(text: "Mic"); Spacer(); FieldLabel(text: "Playback") }
            }
            VStack(spacing: 7) {
                HStack { Text("Headphone volume").font(Typeface.ui(12)).foregroundStyle(Palette.ink2).help(Tip.headphones); Spacer(); Text("\(device.headphoneVolumeDb ?? 0) dB").font(Typeface.ui(12, .semibold)) }
                PosterSlider(value: Int(device.headphoneVolumeDb ?? 0), range: -20...0, ticks: [-20, 0], tip: Tip.headphones) { model.apply(.headphoneVolume(db: Int16($0))) }
                HStack { FieldLabel(text: "-20 dB"); Spacer(); FieldLabel(text: "0 dB") }
            }
        }
    }

    private func labeled<C: View>(_ title: String, tip: String? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(Typeface.ui(12)).foregroundStyle(Palette.ink2).tip(tip)
            content()
        }
    }
}

/// Edits a saved scene as a draft; nothing touches the mic until Apply.
private struct SceneEditor: View {
    @Environment(AppModel.self) private var model
    let saved: FfiScene
    let device: DeviceSnapshot
    let onDeleted: () -> Void
    @State private var draft: FfiScene
    @State private var confirmDelete = false
    @Environment(\.isSnapshot) private var isSnapshot

    init(saved: FfiScene, device: DeviceSnapshot, onDeleted: @escaping () -> Void) {
        self.saved = saved
        self.device = device
        self.onDeleted = onDeleted
        _draft = State(initialValue: saved)
    }

    private var isDirty: Bool { draft != saved }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            header
            HStack(alignment: .top, spacing: 32) {
                voice.frame(width: 384)
                monitoring
            }
        }
        .padding(.horizontal, 32).padding(.vertical, 24)
        .confirmationDialog("Delete \(saved.name)?", isPresented: $confirmDelete) {
            Button("Delete scene", role: .destructive) { model.deleteScene(saved); onDeleted() }
        } message: {
            Text("This can't be undone.")
        }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                if isSnapshot {
                    Text(draft.name).font(Typeface.head(52)).tracking(-0.5)
                } else {
                    TextField("Scene name", text: $draft.name)
                        .textFieldStyle(.plain)
                        .font(Typeface.head(52)).tracking(-0.5)
                        .accessibilityLabel("Scene name")
                }
                Text(status).font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
            }
            Spacer()
            if isSnapshot {
                Image(systemName: "ellipsis").frame(width: 28, height: 28)
                    .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
            } else {
            SnapMenu {
                Button("Use the mic's current settings") { useCurrent() }
                Divider()
                Button("Delete...", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28)
            }
            .accessibilityLabel("More actions for \(saved.name)")
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
            }
            if isDirty {
                SecondaryButton(title: "Revert") { draft = saved }
                PrimaryButton(title: "Save scene") { if let s = model.saveScene(draft) { draft = s } }
            } else {
                PrimaryButton(title: model.applyingSceneId == saved.id ? "Applying..." : "Apply scene") { model.applyScene(saved) }
                    .disabled(model.applyingSceneId != nil)
            }
        }
    }

    private var status: String {
        if isDirty { return "Unsaved changes" }
        if model.activeSceneId == saved.id { return "Active now" + (saved.trigger.map { " · applies when \($0) is in front" } ?? "") }
        return saved.trigger.map { "Applies when \($0) is in front" } ?? "Not active"
    }

    private var voice: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Voice").font(Typeface.ui(14, .semibold))
            PosterSegmented(options: [(true, "Auto Level"), (false, "Manual")], selection: !draft.isManual, tip: Tip.mode) { auto in
                draft.mode = auto ? .autoLevel(position: draft.position ?? .near, tone: draft.tone ?? .natural) : .manual
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Position", tip: Tip.position)
                    PosterSegmented(options: [(FfiPosition.near, "Near"), (.far, "Far")], selection: draft.position, isEnabled: !draft.isManual) {
                        draft.mode = .autoLevel(position: $0, tone: draft.tone ?? .natural)
                    }
                }.frame(width: 130)
                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Tone", tip: Tip.tone)
                    PosterSegmented(options: [(FfiTone.dark, "Dark"), (.natural, "Natural"), (.bright, "Bright")], selection: draft.tone, isEnabled: !draft.isManual) {
                        draft.mode = .autoLevel(position: draft.position ?? .near, tone: $0)
                    }
                }
            }
            NoiseField(selection: draft.noise) { draft.noise = $0 }
            VStack(alignment: .leading, spacing: 14) {
                PosterCheck(title: "Set gain", hint: draft.gainSteps == nil ? "keeps whatever the mic is at" : nil,
                            isOn: draft.gainSteps != nil, tip: Tip.setGain) { on in
                    draft.gainSteps = on ? (device.gainSteps ?? 18) : nil
                }
                if let steps = draft.gainSteps {
                    VStack(spacing: 7) {
                        HStack { Spacer(); Text((Double(steps) * 1.5).dbText + " dB").font(Typeface.ui(12, .semibold)) }
                        PosterSlider(value: Int(steps), range: 0...24, ticks: [0, 6, 12, 18, 24], tip: Tip.gain) { draft.gainSteps = UInt8($0) }
                        HStack { FieldLabel(text: "0 dB"); Spacer(); FieldLabel(text: "36 dB") }
                    }
                }
                labeled("EQ", tip: Tip.eq) {
                    PosterSegmented(options: [(FfiEq.flat, "Flat"), (.highPass, "High pass"), (.presenceBoost, "Presence"), (.highPassAndPresenceBoost, "Both")],
                                    selection: draft.eq) { draft.eq = $0 }
                }
                labeled("Compressor", tip: Tip.compressor) {
                    PosterSegmented(options: [(FfiCompressor.off, "Off"), (.light, "Light"), (.medium, "Medium"), (.heavy, "Heavy")],
                                    selection: draft.compressor) { draft.compressor = $0 }
                }
                PosterCheck(title: "Limiter", hint: "catches sudden peaks", isOn: draft.limiter ?? false, tip: Tip.limiter) { draft.limiter = $0 }
            }
            .opacity(draft.isManual ? 1 : 0.4)
            .disabled(!draft.isManual)
            if !draft.isManual {
                Text("Gain, EQ and dynamics only apply in Manual.")
                    .font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
            }
        }
    }

    private var monitoring: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Monitoring").font(Typeface.ui(14, .semibold))
            VStack(spacing: 7) {
                HStack { Text("Monitor mix").font(Typeface.ui(12)).foregroundStyle(Palette.ink2).help(Tip.monitorMix); Spacer(); Text(mixLabel(draft.monitorMix)).font(Typeface.ui(12, .semibold)) }
                PosterSlider(value: Int(draft.monitorMix), range: 0...26, ticks: [0, 13, 26], tip: Tip.monitorMix) { draft.monitorMix = UInt8($0) }
                HStack { FieldLabel(text: "Mic"); Spacer(); FieldLabel(text: "Playback") }
            }
            PosterCheck(title: "Set headphone volume", isOn: draft.headphoneVolumeDb != nil, tip: Tip.setHeadphones) { on in
                draft.headphoneVolumeDb = on ? (device.headphoneVolumeDb ?? -5) : nil
            }
            if let vol = draft.headphoneVolumeDb {
                VStack(spacing: 7) {
                    HStack { Spacer(); Text("\(vol) dB").font(Typeface.ui(12, .semibold)) }
                    PosterSlider(value: Int(vol), range: -20...0, ticks: [-20, 0], tip: Tip.headphones) { draft.headphoneVolumeDb = Int16($0) }
                    HStack { FieldLabel(text: "-20 dB"); Spacer(); FieldLabel(text: "0 dB") }
                }
            }
            Rectangle().fill(Palette.seam).frame(height: 1)
            Text("Apply automatically").font(Typeface.ui(14, .semibold))
            if draft.apps.isEmpty {
                Text("Switch to this scene when one of these apps comes to the front.")
                    .font(Typeface.ui(12)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(draft.apps, id: \.bundleId) { app in
                HStack(spacing: 10) {
                    if let icon = Automations.icon(for: app.bundleId) { Image(nsImage: icon).resizable().frame(width: 22, height: 22) }
                    Text(app.name).font(Typeface.ui(13, .medium))
                    Spacer()
                    Button { draft.apps.removeAll { $0.bundleId == app.bundleId } } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.ink3)
                    }
                    .buttonStyle(.plain).help("Remove \(app.name)").accessibilityLabel("Remove \(app.name)")
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
            }
            Button {
                if let app = Automations.pickApp(), !draft.apps.contains(where: { $0.bundleId == app.bundleId }) {
                    draft.apps.append(app)
                }
            } label: {
                Label("Add app", systemImage: "plus").font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.link)
            }
            .buttonStyle(.plain)
        }
    }

    private func useCurrent() {
        guard let captured = model.captureCurrent(named: draft.name) else { return }
        draft.mode = captured.mode
        draft.gainSteps = captured.gainSteps
        draft.eq = captured.eq
        draft.compressor = captured.compressor
        draft.limiter = captured.limiter
        draft.monitorMix = captured.monitorMix
        draft.headphoneVolumeDb = captured.headphoneVolumeDb
    }

    private func labeled<C: View>(_ title: String, tip: String? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(Typeface.ui(12)).foregroundStyle(Palette.ink2).tip(tip)
            content()
        }
    }
}

// MARK: Device

private struct DevicePage: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSnapshot
    @AppStorage("appearance") private var appearance = "system"
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var confirmUninstall = false

    var body: some View {
        Scrolling {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .bottom) {
                    Text("DEVICE").font(Typeface.head(52)).tracking(-0.5)
                    Spacer()
                    Button { model.identify() } label: {
                        Label("Flash the mic's lights", systemImage: "dot.radiowaves.left.and.right")
                            .font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.ink2)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
                    }
                    .buttonStyle(.plain)
                    .help(Tip.identify)
                }
                HStack(alignment: .top, spacing: 48) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Touch panel and lights").font(Typeface.ui(14, .semibold))
                        PosterCheck(title: "Lock the touch panel", hint: "stops accidental taps", isOn: device.panelLock ?? false, tip: Tip.panelLock) { model.apply(.panelLock(on: $0)) }
                        PosterCheck(title: "Live level on the lights", hint: "LEDs follow your voice", isOn: device.ledMeter ?? false, tip: Tip.ledMeter) { model.apply(.ledMeter(on: $0)) }
                        PosterCheck(title: "Dim the lights", hint: "for dark rooms and on camera", isOn: device.ledDim ?? false, tip: Tip.ledDim) { model.apply(.ledDim(on: $0)) }
                        Rectangle().fill(Palette.seam).frame(height: 1)
                        Motiv8MicSection()
                        Rectangle().fill(Palette.seam).frame(height: 1)
                        Text("Motiv8").font(Typeface.ui(14, .semibold))
                        PosterCheck(title: "Open at login", isOn: openAtLogin, tip: Tip.openAtLogin) { on in
                            do {
                                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            } catch { model.notice = "Couldn't change the login item: \(error.localizedDescription)" }
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                        HStack(spacing: 12) {
                            PosterCheck(title: "Check for updates automatically", isOn: Updater.shared.automaticallyChecks, tip: Tip.updates) {
                                Updater.shared.automaticallyChecks = $0
                            }
                            Spacer()
                            Button("Check now") { Updater.shared.checkNow() }
                                .buttonStyle(.plain).font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.link)
                        }
                        PosterCheck(title: "Allow links to control the mic", hint: "for Stream Deck and scripts",
                                    isOn: HotkeySettings.shared.allowURLControl, tip: Tip.links) { HotkeySettings.shared.allowURLControl = $0 }
                        Text("motiv8://mute always works. Unmuting and other changes from links need this on.")
                            .font(Typeface.ui(11)).foregroundStyle(Palette.ink3)
                        FieldLabel(text: "Appearance")
                        PosterSegmented(options: [("system", "System"), ("light", "Light"), ("dark", "Dark")], selection: appearance, tip: Tip.appearance) { appearance = $0 }
                        Rectangle().fill(Palette.seam).frame(height: 1).padding(.top, 6)
                        HStack(spacing: 12) {
                            SecondaryButton(title: "Uninstall Motiv8...") { confirmUninstall = true }
                                .help(Tip.uninstall)
                            Text("Removes the app and the Motiv8 Mic.").font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
                        }
                    }
                    .frame(width: 440)
                    .confirmationDialog("Uninstall Motiv8?", isPresented: $confirmUninstall) {
                        Button("Uninstall", role: .destructive) { uninstall(deleteScenes: false) }
                        Button("Uninstall and Delete My Scenes", role: .destructive) { uninstall(deleteScenes: true) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes the Motiv8 app and the Motiv8 Mic from this Mac. Apps using Motiv8 Mic will lose it, and macOS will ask for your password once.")
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("About this MV7").font(Typeface.ui(14, .semibold)).padding(.bottom, 8)
                        info("Serial", device.serial)
                        info("Firmware package", device.pkgVersion)
                        info("DSP", device.dspVersion)
                        info("Controller", device.fwVersion)
                        info("Interface", device.interfaceId)
                        info("Sample rate", device.sampleRate.map { String(format: "%.1f kHz", Double($0) / 1000) })
                        info("Motiv8 core", coreVersion())
                        Text("Motiv8 doesn't update firmware. Use Shure's tools if you need a newer version.")
                            .font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.well))
                            .padding(.top, 12)
                    }
                }
            }
            .padding(.horizontal, 40).padding(.vertical, 28)
        }
    }

    private func uninstall(deleteScenes: Bool) {
        do { try Uninstaller.run(deleteScenes: deleteScenes) } catch {
            if let message = (error as? LocalizedError)?.errorDescription { model.notice = message }
        }
    }

    private func info(_ k: String, _ v: String?) -> some View {
        HStack {
            Text(k).font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
            Spacer()
            Text(v ?? "-").font(Typeface.ui(12, .medium)).textSelection(.enabled)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.seam).frame(height: 1) }
    }
}

private struct LaterPage: View {
    let title: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Typeface.head(52)).tracking(-0.5)
            Text(text).font(Typeface.ui(13)).foregroundStyle(Palette.ink2)
        }
        .padding(.horizontal, 40).padding(.vertical, 28)
    }
}

/// ScrollView in the app; plain stack when rendering snapshots (ImageRenderer
/// cannot draw scroll views).
private struct Scrolling<Content: View>: View {
    @Environment(\.isSnapshot) private var isSnapshot
    @ViewBuilder let content: Content
    var body: some View {
        if isSnapshot { content.frame(maxHeight: .infinity, alignment: .top) } else { ScrollView { content } }
    }
}

extension EnvironmentValues {
    @Entry var isSnapshot = false
}
