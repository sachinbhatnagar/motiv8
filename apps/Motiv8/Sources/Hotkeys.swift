import AppKit
import Carbon.HIToolbox
import Observation

/// A recorded key combination. Stored as Carbon codes so it can be registered
/// globally (Carbon hotkeys deliver press and release without Accessibility).
struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32
    var keys: [String]

    /// Builds a shortcut from a key event; requires at least one of Ctrl/Opt/Cmd.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) || flags.contains(.option) || flags.contains(.control) else { return nil }
        var mods: UInt32 = 0
        var keys: [String] = []
        if flags.contains(.control) { mods |= UInt32(controlKey); keys.append("Ctrl") }
        if flags.contains(.option) { mods |= UInt32(optionKey); keys.append("Opt") }
        if flags.contains(.shift) { mods |= UInt32(shiftKey); keys.append("Shift") }
        if flags.contains(.command) { mods |= UInt32(cmdKey); keys.append("Cmd") }
        keys.append(Self.name(for: event))
        self.keyCode = UInt32(event.keyCode)
        self.modifiers = mods
        self.keys = keys
    }

    private static func name(for event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Escape: return "Esc"
        case kVK_F1...kVK_F20: return "F\(Int(event.keyCode))"
        default:
            return (event.charactersIgnoringModifiers ?? "?").uppercased()
        }
    }
}

enum MuteBehaviour: String, Codable, CaseIterable {
    case toggle, pushToTalk, pushToMute

    var label: String {
        switch self {
        case .toggle: "Toggle"
        case .pushToTalk: "Push to talk"
        case .pushToMute: "Push to mute"
        }
    }

    var hint: String {
        switch self {
        case .toggle: "Each press flips mute."
        case .pushToTalk: "You stay muted. Hold the keys to talk."
        case .pushToMute: "You stay live. Hold the keys to mute."
        }
    }
}

/// User preferences for hotkeys and the mute badge, persisted in UserDefaults.
@MainActor
@Observable
final class HotkeySettings {
    static let shared = HotkeySettings()

    var muteShortcut: Shortcut? { didSet { save(); reloadHotkeys() } }
    var behaviour: MuteBehaviour = .toggle { didSet { save(); behaviourChanged() } }
    var sceneShortcuts: [String: Shortcut] = [:] { didSet { save(); reloadHotkeys() } }
    var showBadge = true { didSet { save() } }
    var playClick = false { didSet { save() } }
    var muteOnLock = true { didSet { save() } }
    /// motiv8:// links that can unmute or change settings. Off by default: any
    /// web page can open a link, and that must never be able to unmute the mic.
    var allowURLControl = false { didSet { save() } }

    @ObservationIgnored private var loading = false

    private struct Stored: Codable {
        var muteShortcut: Shortcut?
        var behaviour: MuteBehaviour
        var sceneShortcuts: [String: Shortcut]
        var showBadge: Bool
        var playClick: Bool
        var muteOnLock: Bool
        var allowURLControl: Bool?
    }

    private init() {
        loading = true
        if let data = UserDefaults.standard.data(forKey: "hotkeys"),
           let s = try? JSONDecoder().decode(Stored.self, from: data) {
            muteShortcut = s.muteShortcut
            behaviour = s.behaviour
            sceneShortcuts = s.sceneShortcuts
            showBadge = s.showBadge
            playClick = s.playClick
            muteOnLock = s.muteOnLock
            allowURLControl = s.allowURLControl ?? false
        }
        loading = false
    }

    private func save() {
        guard !loading else { return }
        let s = Stored(muteShortcut: muteShortcut, behaviour: behaviour, sceneShortcuts: sceneShortcuts,
                       showBadge: showBadge, playClick: playClick, muteOnLock: muteOnLock,
                           allowURLControl: allowURLControl)
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: "hotkeys") }
    }

    /// Skipped during init: @Observable routes init assignments through didSet, and
    /// reload() reads `shared`, which would re-enter the static initializer and trap.
    private func reloadHotkeys() {
        guard !loading else { return }
        HotkeyCenter.shared.reload()
    }

    /// Push to talk rests muted: switching to it mutes right away.
    private func behaviourChanged() {
        guard !loading else { return }
        if behaviour == .pushToTalk { AppModel.shared.setMuted(true, announce: true) }
    }
}

/// Registers global hotkeys and routes press/release to the model.
@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: (Bool) -> Void] = [:]
    private var handler: EventHandlerRef?
    /// Paused while the recorder listens, so the old combo doesn't fire.
    var isPaused = false

    func install() {
        guard handler == nil else { return }
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let hotkeyID = id.id
            MainActor.assumeIsolated { HotkeyCenter.shared.fire(hotkeyID, pressed: pressed) }
            return noErr
        }, types.count, &types, nil, &handler)
        reload()
    }

    func reload() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        actions.removeAll()
        let settings = HotkeySettings.shared
        var next: UInt32 = 1
        if let s = settings.muteShortcut {
            register(s, id: next) { pressed in AppModel.shared.muteHotkey(pressed: pressed) }
            next += 1
        }
        for (sceneId, s) in settings.sceneShortcuts {
            register(s, id: next) { pressed in if pressed { AppModel.shared.applyScene(id: sceneId) } }
            next += 1
        }
    }

    private func register(_ s: Shortcut, id: UInt32, action: @escaping (Bool) -> Void) {
        var ref: EventHotKeyRef?
        let hotkeyID = EventHotKeyID(signature: OSType(0x4D54_5638), id: id) // "MTV8"
        let status = RegisterEventHotKey(s.keyCode, s.modifiers, hotkeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            AppModel.shared.notice = "\(s.keys.joined(separator: " ")) is already used by another app."
            return
        }
        refs.append(ref)
        actions[id] = action
    }

    private func fire(_ id: UInt32, pressed: Bool) {
        guard !isPaused else { return }
        actions[id]?(pressed)
    }
}

extension AppModel {
    /// Hotkey press/release, interpreted by the chosen behaviour.
    func muteHotkey(pressed: Bool) {
        switch HotkeySettings.shared.behaviour {
        case .toggle: if pressed { setMuted(!(device?.isMuted ?? false), announce: true) }
        case .pushToTalk: setMuted(!pressed, announce: true)
        case .pushToMute: setMuted(pressed, announce: true)
        }
    }

    /// Mutes or unmutes, optionally with the on-screen badge and click.
    func setMuted(_ muted: Bool, announce: Bool) {
        guard let d = device else { return }
        if d.isMuted != muted { apply(.micMute(on: muted)) }
        guard announce else { return }
        let settings = HotkeySettings.shared
        if settings.showBadge { MuteHUD.shared.show(muted: muted, keys: settings.muteShortcut?.keys) }
        if settings.playClick { NSSound(named: muted ? "Pop" : "Tink")?.play() }
    }

    func applyScene(id: String) {
        if let scene = scenes.first(where: { $0.id == id }) { applyScene(scene) }
    }
}
