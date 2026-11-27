import Foundation

/// A named set of settings. Built-ins for now; Phase 5 moves storage, editing
/// and MOTIV import into the Rust core.
struct MicScene: Identifiable, Hashable {
    let id: String
    let name: String
    let trigger: String?
    let mode: FfiMode
    var eq: FfiEq? = nil
    var compressor: FfiCompressor? = nil
    var limiter: Bool? = nil
    let mix: UInt8

    /// Mode goes first: the mic reloads its DSP after a mode change, and the
    /// core waits for that before sending the rest.
    var settings: [FfiSetting] {
        var s: [FfiSetting] = [.mode(mode: mode), .monitorMix(position: mix)]
        if let eq { s.append(.eq(eq: eq)) }
        if let compressor { s.append(.compressor(compressor: compressor)) }
        if let limiter { s.append(.limiter(on: limiter)) }
        return s
    }

    var detail: String {
        switch mode {
        case .manual:
            let parts = [eq.map(\.label), compressor.map(\.label)].compactMap { $0 }
            return (["Manual"] + parts).joined(separator: " · ")
        case .autoLevel(let p, let t):
            return "Auto · \(p.label) · \(t.label)"
        }
    }

    func matches(_ d: DeviceSnapshot) -> Bool {
        guard d.mode == mode, d.monitorMix == mix else { return false }
        if mode == .manual {
            if let eq, d.eq != eq { return false }
            if let compressor, d.compressor != compressor { return false }
            if let limiter, d.limiter != limiter { return false }
        }
        return true
    }

    static let builtIn: [MicScene] = [
        MicScene(id: "podcast", name: "PODCAST", trigger: nil, mode: .manual,
              eq: .presenceBoost, compressor: .medium, limiter: true, mix: 13),
        MicScene(id: "streaming", name: "STREAMING", trigger: "OBS",
              mode: .autoLevel(position: .far, tone: .natural), mix: 18),
        MicScene(id: "video", name: "VIDEO", trigger: nil,
              mode: .autoLevel(position: .far, tone: .bright), mix: 13),
        MicScene(id: "meetings", name: "MEETINGS", trigger: "Zoom",
              mode: .autoLevel(position: .near, tone: .bright), mix: 10),
        MicScene(id: "voiceover", name: "VOICE-OVER", trigger: nil, mode: .manual,
              eq: .flat, compressor: .heavy, limiter: true, mix: 8),
    ]
}

extension FfiEq {
    var label: String {
        switch self {
        case .flat: "Flat"
        case .highPass: "High pass"
        case .presenceBoost: "Presence"
        case .highPassAndPresenceBoost: "Both"
        }
    }
}

extension FfiCompressor {
    var label: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .medium: "Medium"
        case .heavy: "Heavy"
        }
    }
}

extension AppModel {
    func activeScene() -> MicScene? {
        guard let d = device else { return nil }
        return MicScene.builtIn.first { $0.matches(d) }
    }
}
