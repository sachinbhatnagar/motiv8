import SwiftUI

/// Hover tips in plain English, for people who have never touched an audio app.
/// One place for all the copy so the popover, live editor and scene editor say the same thing.

/// A control value that can explain itself on hover.
protocol Explained { var tip: String { get } }

extension View {
    /// `.help` only when there is something to say.
    @ViewBuilder func tip(_ text: String?) -> some View {
        if let text { help(text) } else { self }
    }
}

enum Tip {
    // Fields
    static let mode = "How the mic sets your sound: Auto Level does it for you, Manual lets you choose."
    static let position = "How far you sit from the mic. Auto Level uses this to pick the right volume. Only used in Auto Level."
    static let tone = "The overall colour of your voice. Only used in Auto Level."
    static let gain = "How much the mic boosts your voice. Turn it up if you sound quiet, down if the lights reach red."
    static let eq = "EQ shapes your voice by turning some frequencies up or down."
    static let compressor = "Evens out the gap between your loud and quiet moments, so listeners don't keep reaching for the volume."
    static let limiter = "A safety net: stops sudden shouts or laughs from distorting."
    static let monitorMix = "What you hear in headphones plugged into the mic. Slide left for more of your own voice, right for more of your computer."
    static let headphones = "Volume of the headphones plugged into the mic."
    static let noise = "Removes background noise such as fans, keyboards and traffic. Works on Motiv8 Mic: choose it as your microphone in Zoom, OBS or Audacity."
    static let reduction = "How much noise to remove. Higher removes more, but too much can make your voice sound thin."
    static let input = "How loud your voice is reaching the computer right now."
    static let mute = "Silences the mic in every app. Press again to talk."

    // Mode
    static let autoLevel = "The mic adjusts its own volume and tone as you talk. Best if you just want to sound good."
    static let manual = "You set gain, EQ and compression yourself."
    static func mode(_ auto: Bool) -> String { auto ? autoLevel : manual }

    // Scene editor switches
    static let setGain = "Tick to make this scene set the gain. Leave it off to keep the gain where it is."
    static let setHeadphones = "Tick to make this scene set the headphone volume. Leave it off to keep it as it is."

    // Device
    static let panelLock = "Stops the touch panel on top of the mic from reacting to taps."
    static let ledMeter = "The lights on the mic bounce with your voice, so you can see your level at a glance."
    static let ledDim = "Turns the mic's lights down so they don't distract you or glow on camera."
    static let identify = "Flashes the lights on this mic, handy when more than one is plugged in."
    static let links = "Lets Stream Deck, Shortcuts and scripts change the mic using motiv8:// links."
    static let openAtLogin = "Starts Motiv8 in the menu bar when you log in."
    static let uninstall = "Removes Motiv8 and the Motiv8 Mic from this Mac. You can keep or delete your scenes."
    static let updates = "Looks for new versions of Motiv8 in the background and offers to install them."

    // Appearance
    static func appearance(_ key: String) -> String {
        switch key {
        case "light": "Always light."
        case "dark": "Always dark."
        default: "Follows your Mac's light or dark setting."
        }
    }

    // Scenes and automations
    static let manualRow = "Adjust the mic by hand. Pauses automations so nothing changes your settings while you work."
    static let newScene = "Save the mic's current settings as a new scene."
    static let automations = "Switches to a scene when a chosen app comes to the front, for example Podcast when you open Audacity."
}

extension FfiPosition: Explained {
    var tip: String {
        switch self {
        case .near: "You talk close to the mic, about a hand's width away."
        case .far: "You sit back from the mic, about an arm's length away. The mic listens harder to make up for it."
        }
    }
}

extension FfiTone: Explained {
    var tip: String {
        switch self {
        case .dark: "Warmer and fuller. Softens a sharp or thin voice."
        case .natural: "Your voice as it is, with no colouring."
        case .bright: "Crisper and clearer. Helps a deep or muffled voice cut through."
        }
    }
}

extension FfiEq: Explained {
    var tip: String {
        switch self {
        case .flat: "No EQ: the mic's sound, untouched."
        case .highPass: "High pass cuts deep rumble such as desk bumps, air conditioning and traffic. Your voice stays the same."
        case .presenceBoost: "Lifts the part of your voice that carries words, so speech sounds clearer and closer."
        case .highPassAndPresenceBoost: "Cuts the rumble and lifts clarity. A good choice for talking."
        }
    }
}

extension FfiCompressor: Explained {
    var tip: String {
        switch self {
        case .off: "No compression. Loud and quiet parts stay exactly as you say them."
        case .light: "Gently evens out loud and quiet parts. Hardly noticeable."
        case .medium: "Keeps your level steady. Good for podcasts and streams."
        case .heavy: "Holds everything at one level, like radio. Can sound squashed if you get loud."
        }
    }
}

extension NoiseKind: Explained {
    var tip: String {
        switch self {
        case .preset(.off): "No noise removal. Your mic exactly as it sounds."
        case .preset(.light): "Takes the edge off fans and hum. Your voice stays untouched."
        case .preset(.medium): "Removes most steady background noise. Right for most rooms."
        case .preset(.strong): "Removes as much noise as possible. In very loud rooms it can thin your voice."
        case .preset, .custom: "Choose your own amount with the slider."
        }
    }
}

extension MuteBehaviour: Explained {
    var tip: String { hint }
}
