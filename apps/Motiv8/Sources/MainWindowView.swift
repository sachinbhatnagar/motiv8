import SwiftUI
import ServiceManagement

enum Page: String, CaseIterable, Identifiable {
    case scenes = "Scenes", automations = "Automations", hotkeys = "Hotkeys", device = "Device"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .scenes: "music.note.list"
        case .automations: "macwindow"
        case .hotkeys: "keyboard"
        case .device: "slider.horizontal.3"
        }
    }
}

struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @State private var page: Page

    init(page: Page = .scenes) { _page = State(initialValue: page) }

    var body: some View {
        VStack(spacing: 0) {
            Toolbar(page: $page)
            if let d = model.device {
                Strip(device: d)
                Group {
                    switch page {
                    case .scenes: ScenesPage(device: d)
                    case .automations: LaterPage(title: "AUTOMATIONS", text: "Switch scenes automatically when an app comes to the front. This arrives in Phase 6.")
                    case .hotkeys: LaterPage(title: "HOTKEYS", text: "A global mute shortcut with toggle, push to talk and push to mute, plus scene shortcuts. This arrives in Phase 6.")
                    case .device: DevicePage(device: d)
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
        .overlay(alignment: .bottom) { NoticeBar() }
        .frame(minWidth: 960, minHeight: 680)
        .task { model.start() }
        .onAppear { model.meter.acquire() }
        .onDisappear { model.meter.release() }
    }
}

private struct Toolbar: View {
    @Binding var page: Page

    var body: some View {
        HStack(spacing: 4) {
            Spacer().frame(width: 72) // traffic lights
            Text("Shure MV7").font(Typeface.ui(13, .semibold)).foregroundStyle(Palette.ink)
            Spacer()
            ForEach(Page.allCases) { p in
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
                .accessibilityAddTraits(page == p ? .isSelected : [])
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(Palette.well)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.seam).frame(height: 1) }
    }
}

/// The headliner as a full-width strip on every page.
private struct Strip: View {
    @Environment(AppModel.self) private var model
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
                    Text("Input").font(Typeface.ui(11)).foregroundStyle(secondary)
                    Spacer()
                    Text(device.isMuted ? "Muted" : model.meter.peakText).font(Typeface.ui(11, .semibold))
                }
                LEDLadder(level: device.isMuted ? 0 : model.meter.level, segments: 32,
                          lit: Palette.liveInk, off: Color.white.opacity(0.18), hot: Palette.pick)
            }
            BandButton(title: device.isMuted ? "Unmute" : "Mute",
                       systemImage: device.isMuted ? "mic" : "mic.slash") { model.toggleMute() }
        }
        .foregroundStyle(Palette.liveInk)
        .padding(.leading, 24).padding(.trailing, 20).padding(.vertical, 14)
        .background(device.isMuted ? Palette.muted : Palette.live)
        .animation(.easeOut(duration: 0.18), value: device.isMuted)
    }

    private var secondary: Color { device.isMuted ? Palette.mutedInk2 : Palette.liveInk2 }
    private var detail: String {
        var s = device.mode?.detail ?? ""
        if let scene = model.activeScene() { s += " · scene \(scene.name.capitalized)" }
        return s
    }
}

// MARK: Scenes

private struct ScenesPage: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSnapshot
    @State private var selected: String = "current"

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                FieldLabel(text: "Scenes").padding(.horizontal, 10).padding(.bottom, 10)
                currentRow
                Rectangle().fill(Palette.seam).frame(height: 1).padding(.vertical, 4)
                ForEach(MicScene.builtIn) { scene in
                    let isSel = selected == scene.id
                    Button { selected = scene.id } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(scene.name).font(Typeface.head(20, .bold)).tracking(0.3)
                                Spacer()
                                if let t = scene.trigger { Text(t).font(Typeface.ui(11)).opacity(0.7) }
                            }
                            Text(scene.detail).font(Typeface.ui(12)).opacity(0.75)
                        }
                        .foregroundStyle(isSel ? Palette.pickInk : Palette.ink)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 4).fill(isSel ? Palette.pick : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 16)
            .frame(width: 300)
            .overlay(alignment: .trailing) { Rectangle().fill(Palette.seam).frame(width: 1) }

            Scrolling {
                if let scene = MicScene.builtIn.first(where: { $0.id == selected }) {
                    SceneDetail(scene: scene, device: device)
                } else {
                    LiveEditor(device: device)
                }
            }
        }
    }

    private var currentRow: some View {
        let isSel = selected == "current"
        return Button { selected = "current" } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("CURRENT").font(Typeface.head(20, .bold)).tracking(0.3)
                Text(model.activeScene().map { "Live · matches \($0.name.capitalized)" } ?? "Live settings on the mic")
                    .font(Typeface.ui(12)).opacity(0.75)
            }
            .foregroundStyle(isSel ? Palette.pickInk : Palette.ink2)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(isSel ? Palette.pick : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Editing the mic directly. Every change goes to the hardware immediately.
private struct LiveEditor: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text("CURRENT").font(Typeface.head(52)).tracking(-0.5)
                Text("Changes go straight to the mic.").font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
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
            PosterSegmented(options: [(true, "Auto Level"), (false, "Manual")], selection: device.mode.map { $0 != .manual }) { auto in
                model.apply(.mode(mode: auto ? .autoLevel(position: device.position ?? .near, tone: device.tone ?? .natural) : .manual))
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Position")
                    PosterSegmented(options: [(FfiPosition.near, "Near"), (.far, "Far")], selection: device.position, isEnabled: !device.isManual) { p in
                        model.apply(.mode(mode: .autoLevel(position: p, tone: device.tone ?? .natural)))
                    }
                }.frame(width: 130)
                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Tone")
                    PosterSegmented(options: [(FfiTone.dark, "Dark"), (.natural, "Natural"), (.bright, "Bright")], selection: device.tone, isEnabled: !device.isManual) { t in
                        model.apply(.mode(mode: .autoLevel(position: device.position ?? .near, tone: t)))
                    }
                }
            }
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
                        Text("Gain").font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                        Spacer()
                        Text((device.gainDb.map(\.dbText) ?? "-") + " dB").font(Typeface.ui(12, .semibold))
                    }
                    PosterSlider(value: Int(device.gainSteps ?? 0), range: 0...24, ticks: [0, 6, 12, 18, 24]) { v in
                        model.apply(.gainSteps(steps: UInt8(v)))
                    }
                    HStack { FieldLabel(text: "0 dB"); Spacer(); FieldLabel(text: "36 dB") }
                }
                labeled("EQ") {
                    PosterSegmented(options: [(FfiEq.flat, "Flat"), (.highPass, "High pass"), (.presenceBoost, "Presence"), (.highPassAndPresenceBoost, "Both")],
                                    selection: device.eq) { model.apply(.eq(eq: $0)) }
                }
                labeled("Compressor") {
                    PosterSegmented(options: [(FfiCompressor.off, "Off"), (.light, "Light"), (.medium, "Medium"), (.heavy, "Heavy")],
                                    selection: device.compressor) { model.apply(.compressor(compressor: $0)) }
                }
                PosterCheck(title: "Limiter", hint: "catches sudden peaks", isOn: device.limiter ?? false) {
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
                HStack { Text("Monitor mix").font(Typeface.ui(12)).foregroundStyle(Palette.ink2); Spacer(); Text(mixLabel(device.monitorMix)).font(Typeface.ui(12, .semibold)) }
                PosterSlider(value: Int(device.monitorMix ?? 13), range: 0...26, ticks: [0, 13, 26]) { model.apply(.monitorMix(position: UInt8($0))) }
                HStack { FieldLabel(text: "Mic"); Spacer(); FieldLabel(text: "Playback") }
            }
            VStack(spacing: 7) {
                HStack { Text("Headphone volume").font(Typeface.ui(12)).foregroundStyle(Palette.ink2); Spacer(); Text("\(device.headphoneVolumeDb ?? 0) dB").font(Typeface.ui(12, .semibold)) }
                PosterSlider(value: Int(device.headphoneVolumeDb ?? 0), range: -20...0, ticks: [-20, 0]) { model.apply(.headphoneVolume(db: Int16($0))) }
                HStack { FieldLabel(text: "-20 dB"); Spacer(); FieldLabel(text: "0 dB") }
            }
        }
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
            content()
        }
    }
}

private struct SceneDetail: View {
    @Environment(AppModel.self) private var model
    let scene: MicScene
    let device: DeviceSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(scene.name).font(Typeface.head(52)).tracking(-0.5)
                    Text(scene.matches(device) ? "Active now" : "Not active")
                        .font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                }
                Spacer()
                Button { model.applyAll(scene.settings) } label: {
                    Text("Apply scene").font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.liveInk)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.live))
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 0) {
                row("Mode", scene.mode.title + (scene.mode == .manual ? "" : " · " + scene.mode.detail))
                if let eq = scene.eq { row("EQ", eq.label) }
                if let c = scene.compressor { row("Compressor", c.label) }
                if let l = scene.limiter { row("Limiter", l ? "On" : "Off") }
                row("Monitor mix", mixLabel(scene.mix))
                row("Apply automatically", scene.trigger.map { "When \($0) is in front (Phase 6)" } ?? "Not set")
            }
            .frame(maxWidth: 520)
            Text("Editing and saving your own scenes, plus importing MOTIV presets, arrives in Phase 5.")
                .font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
        }
        .padding(.horizontal, 32).padding(.vertical, 24)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
            Spacer()
            Text(v).font(Typeface.ui(12, .medium))
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.seam).frame(height: 1) }
    }
}

// MARK: Device

private struct DevicePage: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSnapshot
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("showInDock") private var showInDock = false
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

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
                }
                HStack(alignment: .top, spacing: 48) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Touch panel and lights").font(Typeface.ui(14, .semibold))
                        PosterCheck(title: "Lock the touch panel", hint: "stops accidental taps", isOn: device.panelLock ?? false) { model.apply(.panelLock(on: $0)) }
                        PosterCheck(title: "Live level on the lights", hint: "LEDs follow your voice", isOn: device.ledMeter ?? false) { model.apply(.ledMeter(on: $0)) }
                        PosterCheck(title: "Dim the lights", hint: "for dark rooms and on camera", isOn: device.ledDim ?? false) { model.apply(.ledDim(on: $0)) }
                        Rectangle().fill(Palette.seam).frame(height: 1)
                        Text("Motiv8").font(Typeface.ui(14, .semibold))
                        PosterCheck(title: "Open at login", isOn: openAtLogin) { on in
                            do {
                                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            } catch { model.notice = "Couldn't change the login item: \(error.localizedDescription)" }
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                        PosterCheck(title: "Show icon in the Dock", isOn: showInDock) { on in
                            showInDock = on
                            NSApp.setActivationPolicy(on ? .regular : .accessory)
                        }
                        FieldLabel(text: "Appearance")
                        PosterSegmented(options: [("system", "System"), ("light", "Light"), ("dark", "Dark")], selection: appearance) { appearance = $0 }
                    }
                    .frame(width: 440)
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
