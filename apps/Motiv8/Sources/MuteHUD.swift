import AppKit
import SwiftUI

/// The on-screen badge shown when mute changes from a hotkey: a red MUTED or
/// blue LIVE band near the bottom of the screen the pointer is on.
@MainActor
final class MuteHUD {
    static let shared = MuteHUD()

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(muted: Bool, keys: [String]?) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let host = NSHostingView(rootView: HUDView(muted: muted, keys: keys))
        host.frame.size = host.fittingSize
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.minY + 120))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private func hide() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return p
    }
}

struct HUDView: View {
    let muted: Bool
    let keys: [String]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(muted ? "MUTED" : "LIVE").font(Typeface.head(64)).tracking(-1).lineLimit(1).fixedSize()
                Spacer(minLength: 24)
                Image(systemName: muted ? "mic.slash" : "mic").font(.system(size: 26, weight: .medium))
            }
            HStack {
                Text("Shure MV7").font(Typeface.ui(12, .semibold))
                Spacer()
                if let keys { KeyCaps(keys: keys, tint: Palette.liveInk) }
            }
        }
        .foregroundStyle(Palette.liveInk)
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 14)
        .frame(width: 300)
        .background(RoundedRectangle(cornerRadius: 10).fill(muted ? Palette.muted : Palette.live))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(muted ? "Microphone muted" : "Microphone live")
    }
}
