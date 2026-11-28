import SwiftUI

/// Opens the main window and rolls the menu-bar panel up, so only one of them is on screen.
@MainActor
struct OpenMainWindow: DynamicProperty {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    func callAsFunction() {
        dismiss()
        openWindow(id: "main")
        NSApp.activate()
    }
}

struct PopoverView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let d = model.device {
                ConnectedPopover(device: d)
            } else {
                NoMicPopover()
            }
        }
        .frame(width: 360)
        .background(Palette.ground)
        .overlay(alignment: .bottom) { NoticeBar() }
        .task { model.start() }
        .onAppear { model.meter.acquire() }
        .onDisappear { model.meter.release() }
    }
}

private struct ConnectedPopover: View {
    @Environment(AppModel.self) private var model
    private let openMain = OpenMainWindow()
    let device: DeviceSnapshot

    var body: some View {
        VStack(spacing: 0) {
            TopBar(device: device)
            Headliner(device: device)
            Readouts(device: device)
            controls
            mix
            scenes
            Footer()
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            PosterSegmented(options: [(true, "Auto Level"), (false, "Manual")],
                            selection: device.mode.map { $0 != .manual }, tip: Tip.mode) { auto in
                model.apply(.mode(mode: auto
                    ? .autoLevel(position: device.position ?? .near, tone: device.tone ?? .natural)
                    : .manual))
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel(text: "Position", tip: Tip.position)
                    PosterSegmented(options: [(FfiPosition.near, "Near"), (.far, "Far")],
                                    selection: device.position, isEnabled: !device.isManual) { p in
                        model.apply(.mode(mode: .autoLevel(position: p, tone: device.tone ?? .natural)))
                    }
                }
                .frame(width: 112)
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel(text: "Tone", tip: Tip.tone)
                    PosterSegmented(options: [(FfiTone.dark, "Dark"), (.natural, "Natural"), (.bright, "Bright")],
                                    selection: device.tone, isEnabled: !device.isManual) { t in
                        model.apply(.mode(mode: .autoLevel(position: device.position ?? .near, tone: t)))
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
    }

    private var mix: some View {
        VStack(spacing: 8) {
            HStack {
                FieldLabel(text: "Monitor mix", tip: Tip.monitorMix)
                Spacer()
                Text(mixLabel(device.monitorMix)).font(Typeface.ui(11, .semibold)).foregroundStyle(Palette.ink2)
            }
            PosterSlider(value: Int(device.monitorMix ?? 13), range: 0...26, ticks: [0, 13, 26], tip: Tip.monitorMix) { v in
                model.apply(.monitorMix(position: UInt8(v)))
            }
            HStack { FieldLabel(text: "Mic"); Spacer(); FieldLabel(text: "Playback") }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 16)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.seam).frame(height: 1) }
    }

    private var scenes: some View {
        VStack(spacing: 0) {
            HStack {
                FieldLabel(text: "Scenes")
                Spacer()
                Button("Edit") { openMain() }
                    .buttonStyle(.plain).font(Typeface.ui(11, .semibold)).foregroundStyle(Palette.link)
            }
            .padding(.horizontal, 10).padding(.bottom, 6)
            ManualRow()
            ForEach(model.scenes) { scene in
                SceneRow(scene: scene, isActive: !Automations.shared.isManual && scene.id == model.activeSceneId,
                         isApplying: scene.id == model.applyingSceneId) { model.applyScene(scene) }
            }
        }
        .padding(.horizontal, 6).padding(.top, 12).padding(.bottom, 10)
    }
}

/// Always-present row: hand control. Pauses automations until a scene is applied.
struct ManualRow: View {
    var body: some View {
        let on = Automations.shared.isManual
        Button { Automations.shared.isManual = true } label: {
            HStack(spacing: 12) {
                Text("MANUAL").font(Typeface.head(18, .bold)).tracking(0.4)
                    .frame(width: 118, alignment: .leading)
                Text(on ? "Automations paused" : "Adjust by hand").font(Typeface.ui(12))
                    .foregroundStyle(on ? Palette.pickInk : Palette.ink2)
                Spacer(minLength: 0)
            }
            .foregroundStyle(on ? Palette.pickInk : Palette.ink)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 4).fill(on ? Palette.pick : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Tip.manualRow)
        .accessibilityLabel(on ? "Manual, automations paused" : "Manual: pause automations")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct SceneRow: View {
    let scene: FfiScene
    let isActive: Bool
    var isApplying = false
    var nameSize: CGFloat = 18
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(scene.displayName).font(Typeface.head(nameSize, .bold)).tracking(0.4)
                    .lineLimit(1)
                    .frame(width: 118, alignment: .leading)
                Text(isApplying ? "Applying..." : scene.detail).font(Typeface.ui(12))
                    .foregroundStyle(isActive ? Palette.pickInk : Palette.ink2)
                Spacer(minLength: 0)
                if let t = scene.trigger {
                    Text(t).font(Typeface.ui(11)).foregroundStyle(isActive ? Palette.pickInk : Palette.ink3)
                }
            }
            .foregroundStyle(isActive ? Palette.pickInk : Palette.ink)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 4).fill(isActive ? Palette.pick : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Apply the \(scene.name) scene to the mic.")
        .accessibilityLabel("Scene \(scene.name)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct TopBar: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSnapshot

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Palette.signal).frame(width: 7, height: 7)
            Text("Shure MV7").font(Typeface.ui(13, .semibold)).foregroundStyle(Palette.ink)
            Text(meta).font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
            Spacer()
        }
        .frame(minHeight: 28)   // same bar height as before the identify button moved to Device
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
    }

    private var meta: String {
        var parts = ["USB"]
        if let r = device.sampleRate { parts.append(String(format: "%.1f kHz", Double(r) / 1000)) }
        if model.simulated { parts.append("demo") }
        return parts.joined(separator: " · ")
    }
}

/// The state is the headliner: blue LIVE or a red MUTED flood.
private struct Headliner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let device: DeviceSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(device.isMuted ? "MUTED" : "LIVE")
                    .font(Typeface.head(76)).tracking(-1)
                    .foregroundStyle(Palette.bandInk)
                    .lineLimit(1).fixedSize()
                Spacer()
                BandButton(title: device.isMuted ? "Unmute" : "Mute",
                           systemImage: device.isMuted ? "mic" : "mic.slash") { model.toggleMute() }
                    .help(Tip.mute)
                    .padding(.top, 12)   // line up with the cap height of the headliner
            }
            HStack(spacing: 14) {
                Text(device.mode?.title ?? "-").font(Typeface.ui(14, .semibold)).foregroundStyle(Palette.bandInk)
                Rectangle().fill(secondary).frame(width: 1, height: 12)
                Text(device.mode?.detail ?? "").font(Typeface.ui(14)).foregroundStyle(secondary)
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BandBackground(muted: device.isMuted))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: device.isMuted)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(device.isMuted ? "Muted" : "Live")
    }

    private var secondary: Color { device.isMuted ? Palette.mutedInk2 : Palette.bandInk2 }
}

private struct Readouts: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSnapshot

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    Text(device.gainDb.map(\.dbText) ?? "-").font(Typeface.head(40))
                    Text("dB").font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.ink2)
                }
                .foregroundStyle(Palette.ink)
                Text(device.isManual ? "Gain set by hand" : "Gain set by Auto Level")
                    .font(Typeface.ui(11)).foregroundStyle(Palette.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(width: 112, alignment: .leading)
            .overlay(alignment: .trailing) { Rectangle().fill(Palette.seam).frame(width: 1) }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    FieldLabel(text: "Input", tip: Tip.input)
                    Spacer()
                    Text(device.isMuted ? "Muted" : model.meter.peakText).font(Typeface.ui(11, .semibold)).foregroundStyle(Palette.ink2)
                }
                LEDLadder(level: model.meter.level).opacity(device.isMuted ? 0.35 : 1)
                Text(device.isMuted ? "Muted on the mic. Nothing is being sent." : model.meter.hint)
                    .font(Typeface.ui(11)).foregroundStyle(Palette.ink3)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.seam).frame(height: 1) }
    }
}

private struct Footer: View {
    private let openMain = OpenMainWindow()

    var body: some View {
        HStack(spacing: 0) {
            Button { openMain() } label: {
                HStack(spacing: 6) {
                    Text("Open Motiv8").font(Typeface.ui(12, .semibold))
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.ink2)
                }
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { NSApp.terminate(nil) } label: {
                Text("Quit").font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
            .overlay(alignment: .leading) { Rectangle().fill(Palette.seam).frame(width: 1) }
        }
        .background(Palette.well)
        .overlay(alignment: .top) { Rectangle().fill(Palette.seam).frame(height: 1) }
    }
}

private struct NoMicPopover: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().strokeBorder(Palette.ink3, lineWidth: 1.5).frame(width: 7, height: 7)
                Text("No mic connected").font(Typeface.ui(13, .semibold)).foregroundStyle(Palette.ink2)
            }
            .padding(16)
            VStack(alignment: .leading, spacing: 10) {
                Text("NO MIC").font(Typeface.head(76)).tracking(-1).foregroundStyle(Palette.ink3).lineLimit(1).fixedSize()
                Text("Plug your MV7 in over USB. Motiv8 finds it on its own and picks up where you left off.")
                    .font(Typeface.ui(13)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.well)
            VStack(alignment: .leading, spacing: 10) {
                tip("cable.connector", "Use a data cable, not a charge-only one")
                tip("cable.connector.horizontal", "Try a port directly on your Mac, not a hub")
                tip("app.badge", "Quit MOTIV if it's open; it can hold the mic")
            }
            .padding(16)
            Footer()
        }
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Palette.ink3).frame(width: 16)
            Text(text).font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
        }
    }
}

/// Transient error line, e.g. when the mic refuses a change.
struct NoticeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let notice = model.notice {
            Text(notice)
                .font(Typeface.ui(12, .medium))
                .foregroundStyle(Palette.bandInk)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.muted)
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(4))
                    if model.notice == notice { model.notice = nil }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
