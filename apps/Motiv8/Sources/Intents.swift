import AppIntents

/// Shortcuts actions. They run inside the app, which is always running in the menu bar.

struct SceneEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Scene"
    static let defaultQuery = SceneQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SceneQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [SceneEntity] {
        AppModel.shared.scenes.filter { identifiers.contains($0.id) }.map { SceneEntity(id: $0.id, name: $0.name) }
    }

    @MainActor
    func suggestedEntities() async throws -> [SceneEntity] {
        AppModel.shared.scenes.map { SceneEntity(id: $0.id, name: $0.name) }
    }
}

struct ToggleMuteIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle MV7 Mute"
    static let description = IntentDescription("Mutes or unmutes your Shure MV7.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let model = AppModel.shared
        guard let d = model.device else { throw MicError.notConnected }
        let muted = !d.isMuted
        model.setMuted(muted, announce: true)
        return .result(value: muted)
    }
}

struct SetMuteIntent: AppIntent {
    static let title: LocalizedStringResource = "Set MV7 Mute"
    static let description = IntentDescription("Mutes or unmutes your Shure MV7.")

    @Parameter(title: "Muted", default: true)
    var muted: Bool

    static var parameterSummary: some ParameterSummary { Summary("Set MV7 muted to \(\.$muted)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard AppModel.shared.device != nil else { throw MicError.notConnected }
        AppModel.shared.setMuted(muted, announce: true)
        return .result()
    }
}

struct ApplySceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply MV7 Scene"
    static let description = IntentDescription("Switches your Shure MV7 to a saved Motiv8 scene.")

    @Parameter(title: "Scene")
    var scene: SceneEntity

    static var parameterSummary: some ParameterSummary { Summary("Apply \(\.$scene)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard AppModel.shared.device != nil else { throw MicError.notConnected }
        AppModel.shared.applyScene(id: scene.id)
        return .result()
    }
}

enum MicError: Error, CustomLocalizedStringResourceConvertible {
    case notConnected
    var localizedStringResource: LocalizedStringResource { "No Shure MV7 is connected." }
}

struct Motiv8Shortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleMuteIntent(), phrases: ["Toggle mute in \(.applicationName)"],
                    shortTitle: "Toggle Mute", systemImageName: "mic.slash")
        AppShortcut(intent: ApplySceneIntent(), phrases: ["Apply a scene in \(.applicationName)"],
                    shortTitle: "Apply Scene", systemImageName: "music.note.list")
    }
}
