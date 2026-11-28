import SwiftUI

/// Field label in the UI face, sentence case (no tracked caps).
struct FieldLabel: View {
    let text: String
    var tip: String?
    var body: some View { Text(text).font(Typeface.ui(11)).foregroundStyle(Palette.ink3).tip(tip) }
}

/// The approved segmented control: sunken well, raised knob on the active segment.
struct PosterSegmented<Value: Hashable>: View {
    let options: [(Value, String)]
    let selection: Value?
    var isEnabled = true
    /// Hover tip per option; values that are `Explained` describe themselves.
    var tip: ((Value) -> String?)?
    let onSelect: (Value) -> Void

    private func tipFor(_ value: Value) -> String? { tip?(value) ?? (value as? Explained)?.tip }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Button { onSelect(value) } label: {
                    Text(label)
                        .font(Typeface.ui(12, on ? .semibold : .medium))
                        .foregroundStyle(on ? Palette.ink : Palette.ink2)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Palette.knob)
                                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.seam))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tip(tipFor(value))
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityHint(tipFor(value) ?? "")
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.well))
        .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
        .opacity(isEnabled ? 1 : 0.4)
        .disabled(!isEnabled)
    }
}

/// Segmented LED ladder echoing the MV7's own panel. `level` is 0...1, nil = idle.
struct LEDLadder: View {
    var level: Double?
    var segments = 20
    var lit = Palette.signal
    var off = Palette.ledOff
    var hot = Palette.muted
    var height: CGFloat = 12

    var body: some View {
        let count = Int(((level ?? 0) * Double(segments)).rounded())
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { i in
                let isHot = i >= Int(Double(segments) * 0.85)
                Rectangle().fill(i < count ? (isHot ? hot : lit) : off).frame(height: height)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue(level.map { "\(Int($0 * 100)) percent" } ?? "idle")
    }
}

/// Thin rail, square thumb, tick marks. The thumb follows the pointer
/// continuously; values snap to hardware steps and stream out while dragging.
struct PosterSlider: View {
    let value: Int
    let range: ClosedRange<Int>
    var ticks: [Int] = []
    var isEnabled = true
    var tip: String?
    /// Called with each new step while dragging and once more on release.
    let onChange: (Int) -> Void

    @State private var dragFraction: Double?
    @State private var lastSent: Int?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var span: Double { Double(max(range.upperBound - range.lowerBound, 1)) }

    private func step(_ delta: Int) -> KeyPress.Result {
        let next = value + delta
        guard range.contains(next) else { return .handled }
        onChange(next)
        return .handled
    }
    private var valueFraction: Double { Double(value - range.lowerBound) / span }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let frac = dragFraction ?? valueFraction
            let x = width * frac
            ZStack(alignment: .leading) {
                Rectangle().fill(Palette.ledOff).frame(height: 2)
                Rectangle().fill(Palette.live).frame(width: x, height: 2)
                ForEach(ticks, id: \.self) { t in
                    Rectangle().fill(Palette.seam).frame(width: 1, height: 10)
                        .offset(x: width * Double(t - range.lowerBound) / span)
                }
                RoundedRectangle(cornerRadius: 2).fill(Palette.ink)
                    .frame(width: 12, height: 16)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .scaleEffect(dragFraction == nil ? 1 : 1.15)
                    .offset(x: x - 6)
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { g in
                    let f = min(max(g.location.x / width, 0), 1)
                    dragFraction = f
                    let step = range.lowerBound + Int((f * span).rounded())
                    if step != (lastSent ?? value) {
                        lastSent = step
                        onChange(step)
                    }
                }
                .onEnded { _ in
                    withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.85)) { dragFraction = nil }
                    lastSent = nil
                })
            .animation(dragFraction == nil && !reduceMotion ? .spring(response: 0.25, dampingFraction: 0.9) : nil, value: value)
        }
        .frame(height: 24)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(.upArrow) { step(1) }
        .opacity(isEnabled ? 1 : 0.4)
        .disabled(!isEnabled)
        .tip(tip)
        .accessibilityElement()
        .accessibilityValue("\(value)")
        .accessibilityAdjustableAction { dir in
            let next = dir == .increment ? value + 1 : value - 1
            if range.contains(next) { onChange(next) }
        }
    }
}

/// Square checkbox in the live ink.
struct PosterCheck: View {
    let title: String
    var hint: String?
    let isOn: Bool
    var isEnabled = true
    var tip: String?
    let onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!isOn) } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(isOn ? Palette.live : .clear)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(isOn ? .clear : Palette.ink3, lineWidth: 1.5))
                    if isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.liveInk) }
                }
                .frame(width: 16, height: 16)
                Text(title).font(Typeface.ui(13)).foregroundStyle(Palette.ink)
                if let hint { Text(hint).font(Typeface.ui(12)).foregroundStyle(Palette.ink3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .disabled(!isEnabled)
        .tip(tip)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Tonal well on the band: a darker step of the band's own colour, no outline.
struct BandButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: systemImage).font(.system(size: 12, weight: .semibold))
                Text(title).font(Typeface.ui(13, .semibold))
            }
            .foregroundStyle(Palette.bandInk)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: Radius.control)
                .fill(Palette.bandButton.opacity(hover ? 1.45 : 1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Headliner band fill. Live: vivid green with soundwave lines. Muted: flat red, no waves.
struct BandBackground: View {
    let muted: Bool

    var body: some View {
        if muted {
            Palette.muted
        } else {
            ZStack {
                LinearGradient(colors: [Palette.bandTop, Palette.bandFoot], startPoint: .top, endPoint: .bottom)
                Canvas { ctx, size in
                    // Five interleaved sine lines, like a slowed waveform across the band.
                    let waves: [(amp: CGFloat, len: CGFloat, phase: CGFloat, y: CGFloat, a: Double)] = [
                        (14, 260, 0.0, 0.30, 0.16), (22, 340, 1.4, 0.45, 0.12), (10, 190, 2.6, 0.58, 0.14),
                        (26, 420, 0.7, 0.72, 0.09), (16, 300, 3.3, 0.86, 0.11),
                    ]
                    for w in waves {
                        var p = Path()
                        let baseY = size.height * w.y
                        p.move(to: CGPoint(x: 0, y: baseY + w.amp * sin(w.phase)))
                        var x: CGFloat = 4
                        while x <= size.width {
                            p.addLine(to: CGPoint(x: x, y: baseY + w.amp * sin(x / w.len * 2 * .pi + w.phase)))
                            x += 4
                        }
                        ctx.stroke(p, with: .color(.white.opacity(w.a)), lineWidth: 1.5)
                    }
                }
            }
        }
    }
}

/// Small square icon button with a hairline border.
struct IconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink2)
                .frame(width: 28, height: 28)
                .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Keycaps such as Ctrl Opt M.
struct KeyCaps: View {
    let keys: [String]
    var tint = Palette.ink
    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { k in
                Text(k).font(Typeface.ui(11, .semibold)).foregroundStyle(tint)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(tint.opacity(0.6)))
            }
        }
    }
}

extension FfiPosition { var label: String { self == .near ? "Near" : "Far" } }
extension FfiTone {
    var label: String {
        switch self { case .dark: "Dark"; case .natural: "Natural"; case .bright: "Bright" }
    }
}

extension FfiMode {
    var title: String { self == .manual ? "Manual" : "Auto Level" }
    var detail: String {
        if case .autoLevel(let p, let t) = self { return "\(p.label) · \(t.label)" }
        return "Gain set by hand"
    }
}

func mixLabel(_ position: UInt8?) -> String {
    guard let p = position else { return "-" }
    if p == 13 { return "Centre" }
    return p < 13 ? "Towards mic" : "Towards playback"
}

/// Filled live-ink button for the main action of a view.
struct PrimaryButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title).font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.liveInk)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.live))
                .opacity(isEnabled ? 1 : 0.6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Hairline button for secondary actions.
struct SecondaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.ink2)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The M8 mark from the app icon, drawn live so it stays crisp at any size.
struct M8Mark: View {
    var size: CGFloat = 26

    var body: some View {
        // Same mark as the app icon: flat graphite tile, green M8, tally square at top left of the M.
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.23).fill(Color(hex: 0x17191F))
            HStack(alignment: .top, spacing: size * 0.03) {
                Rectangle().fill(Color(hex: 0x2FE06B))
                    .frame(width: size * 0.1, height: size * 0.1)
                    .padding(.top, size * 0.1)
                Text("M8").font(Typeface.head(size * 0.6)).foregroundStyle(Color(hex: 0x2FE06B))
                    .fixedSize()
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Motiv8")
    }
}

/// A `Menu` that offscreen snapshots can draw: ImageRenderer paints real menus as
/// placeholder blocks, so snapshots show only the label.
struct SnapMenu<Content: View, MenuLabel: View>: View {
    @Environment(\.isSnapshot) private var isSnapshot
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> MenuLabel

    var body: some View {
        if isSnapshot { label() } else { Menu(content: content, label: label) }
    }
}
