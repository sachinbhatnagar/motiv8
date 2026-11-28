# Motiv8 - Architecture and Build Plan

Motiv8 is a native, premium macOS companion app for the Shure MV7, replacing the discontinued ShurePlus MOTIV.
Protocol facts come from `docs/01-motiv-reverse-engineering.md`. Decisions below were settled in the 2026-11-27 brainstorm.

## 1. Decisions

| Area | Decision |
|---|---|
| Devices | MV7 only, multiple simultaneous MV7s. MV88+ dropped (2026-11-28): no unit to test against. |
| Platform | macOS 26 (Golden Gate)+, universal binary (arm64 + x86_64). |
| Stack | Rust core library + SwiftUI app, bridged with UniFFI. |
| Form | Menu-bar popover for everyday controls, plus an optional full window. Dock icon optional. |
| Design | Premium "Liquid Glass + pro-audio" hybrid. Hi-fi Pencil mockups approved before any UI code. No Shure logos or trademarks. |
| Parity | Gain, mute, Manual/Auto Level (position x tone), EQ, compressor, limiter, monitor mix, panel lock, LED meter/dim, presets, sample-rate mismatch warning, launch at login. |
| New in v1 | Global mute hotkey (toggle / push-to-talk / push-to-mute) with HUD. Live input meter. Per-app auto presets (sticky). Shortcuts (App Intents), `motiv8` CLI, `motiv8://` URLs. Scene presets. Identify mic. Headphone volume. |
| Presets | JSON in `~/Library/Application Support/Motiv8`. Scene import/export removed (2026-11-28). MOTIV import dropped (2026-11-27): MOTIV never exported presets to files and only kept them in Chromium IndexedDB; no real data to test against. |
| Noise cancellation | In v1 (2026-11-28). "Motiv8 Mic" virtual input: DeepFilterNet 3 (Rust, tract, embedded model) on the MV7 signal. Strength per scene: Off / Light (12 dB) / Medium (24 dB) / Strong (36 dB; unlimited damaged the voice in testing). Always passes the MV7 through, so apps stay pointed at it. |
| Out of v1 | Firmware flashing (show versions only). |
| Privacy | Zero telemetry. Only network use is Sparkle update checks. |
| Release | MIT, GitHub, notarized `.pkg` (app + Motiv8 Mic driver) + Sparkle package updates. Developer ID Application and Installer certs needed. |
| Quality | TDD. Simulated MV7 built from real transcripts. Hardware-in-the-loop (HIL) suite behind a feature flag. |

## 2. Architecture

```
Motiv8.app (SwiftUI, macOS 26)
  MenuBarExtra popover | Main window | Mute HUD panel | Onboarding
  AppModel (@Observable)  <-- DeviceEvent stream
  Services: HotkeyService, AppWatcher (NSWorkspace), LevelMeter (AVAudioEngine tap),
            LoginItem (SMAppService), Updater (Sparkle), Intents (App Intents)
        |  UniFFI (Swift bindings, async + callback interface)
motiv8-ffi (Rust cdylib/staticlib, XCFramework)
        |
motiv8-core (Rust)
  transport/   hidapi, reader thread, line framing, request correlation
  protocol/    command encode, reply parse, DSP block tables (per model)
  device/      Mv7 model, state cache, boot sequence, capability gating by interfaceId
  manager/     hot-plug discovery, multi-device registry keyed by serialNum
  presets/     schema, store, scenes, MOTIV importer
  sim/         SimulatedMv7 (transcript-driven) for tests and UI previews
motiv8-cli (Rust bin)   status | get | set | preset apply | identify | watch
```

### 2a. Transport (the important bit)

- Open the interface with usage page `0xFF00` (VID `0x14ED`, PID `0x1012`) in shared mode.
- One dedicated **reader thread** per device: reads 64-byte reports, strips `\0`, splits on `\n`, emits `Line`s.
- A **writer** serialises commands with a minimum 50 ms gap (2 s after a `dspMode` change), mirroring MOTIV's pacing.
- **Correlation**: every request registers what it expects (a key such as `inputGain`, a block ID, or "next non-key line" for `getSN`/`identify`). Matching lines complete the request. Everything else becomes a **push event** (touch-panel changes) and updates the state cache.
- Timeouts plus bounded retry, as in MOTIV (`isBooting` retry for `bootDSP C`, `Locked` handling).
- Error lines (`not valid`, `no such command`, `[failed]`) map to typed errors.

### 2b. Device model

- `Mv7State` is a typed struct (gain dB, mute, mode enum `Manual | Auto{position, tone}`, eq, compressor, limiter, monitor_mix 0..26, lock, meter/dim, headphone volume, versions, sample rates).
- DSP blocks come from a Rust table generated at build time (block ID, enum encoding). Values are verified against the live device in the HIL suite, and Shure's JSON is not vendored.
- Capability gating uses `interfaceId` (meter/dim >= 0.1.0, etc.).
- EQ, compressor and limiter only apply in Manual mode. The UI disables them in Auto Level (as MOTIV does).

### 2c. Presets and scenes

- `Preset { id, name, model, values: Mv7Settings, created, updated }`. Apply order: everything else, then `dspMode` (+2 s), then `inputGain` last.
- Per-app rules: `bundleId -> presetId`, sticky until another rule fires.
- MOTIV import: dropped. MOTIV has no preset file export; presets live only in its RxDB/PouchDB IndexedDB store.
- Scene starting values (tuned on the user's voice in Phase 5):

| Scene | Mode | EQ | Comp | Limiter | Monitor mix |
|---|---|---|---|---|---|
| Podcast | Manual | Presence boost | Medium | On | 13 (mid) |
| Live Streaming | Auto Near/Natural | - | - | - | 18 (toward playback) |
| Video Recording | Auto Far/Natural | - | - | - | 13 |
| Meetings | Auto Near/Bright | - | - | - | 10 |
| Voice-over | Manual | Flat | Heavy | On | 8 (toward mic) |

### 2d. Swift app

- `AppModel` subscribes to core events through a UniFFI callback interface and republishes them on the main actor.
- Level meter: `AVAudioEngine` input tap on the MV7's CoreAudio device. Only active while the popover or window is visible. Needs microphone permission.
- Global hotkey: `KeyboardShortcuts`-style Carbon hotkey registration (no Accessibility permission needed for hotkeys). Push-to-talk uses key down/up.
- Mute HUD: borderless `NSPanel` with a glass material, auto-fades.
- Sample-rate mismatch: banner with "Open Audio MIDI Setup".

## 3. Phases

Each phase ends with its exit criteria met and a commit. HIL = run with the MV7 attached.

**Phase 0 - Repo bootstrap.** Cargo workspace (`core`, `ffi`, `cli`), Xcode project, `README`, MIT `LICENSE`, CI (fmt, clippy, tests on macOS runner). Exit: CI green on an empty skeleton.

**Phase 1 - Protocol core (TDD).** Line framing, reply parser, command encoder, correlation engine, `SimulatedMv7` seeded with the 2026-11-27 transcripts. Exit: simulator suite covers every command in RE doc section 6 and 9.

**Phase 2 - Hardware transport + CLI.** hidapi transport, hot-plug manager, multi-device registry, `motiv8 status|get|set|watch|identify`. Exit: HIL suite passes reads, a reversible write (dim on/off), and push events from touching the panel.

**Phase 3 - Design (Pencil).** Design system (glass + pro-audio tokens, type, motion), app icon, then screens: popover, main window (Device, Sound, Presets, Automations, Settings), EQ visualiser, mute HUD, onboarding, empty/disconnected states, light and dark. Exit: user approves every screen.

**Phase 4 - FFI + SwiftUI shell.** UniFFI XCFramework build script, `AppModel`, MenuBarExtra popover, main window wired to the simulator for previews and the real device at runtime. Exit: full MOTIV parity working on the hardware.

**Phase 5 - Presets and scenes.** Store, CRUD UI, export/import, MOTIV import, scenes tuned on the user's voice. Exit: round-trip export/import plus MOTIV import of a real export.

**Phase 6 - New features.** Hotkey + HUD (toggle/PTT/PTM), live meter, per-app automations, App Intents, URL scheme. Exit: each feature has a HIL or UI test, and Shortcuts actions run.

**Phase 7 - Polish and release.** Accessibility (VoiceOver, keyboard), localisation scaffolding, launch at login, Sparkle, Developer ID signing, notarization, DMG. Exit: notarized DMG installs clean on a fresh macOS 26 user.

**Phase 8 - Noise cancellation (v1).**
- Core: `noise` level on scenes (serde default Off); C ABI `m8dn_*` in motiv8-ffi wrapping DeepFilterNet's `DfTract` (480-sample hops at 48 kHz, attenuation limit per level).
- Driver `Motiv8Mic.driver` (AudioServerPlugIn, C): hidden output device "Motiv8 Bridge" and input device "Motiv8 Mic" on one shared 48 kHz clock and ring buffer. Silence when nothing writes.
- App: `NoiseBridge` captures the MV7, resamples to 48 kHz on a worker thread, denoises, renders into the Bridge. Shipped in a signed `.pkg` with the app (2026-11-28): the installer asks for the admin password once and restarts coreaudiod; no install UI in the app. Model loaded from an app resource, dependencies built for size (app 33 MB, package 17 MB).
- Exit: Motiv8 Mic selectable in Zoom/OBS, levels audibly change Off to Strong, CPU under 3%, added latency under 60 ms.

**Later:** optional firmware flashing.

## 4. Risks

| Risk | Mitigation |
|---|---|
| Write path (`setBlock`) differs on current firmware | Verify every block in the Phase 2 HIL suite, starting with reversible toggles. |
| Monitor-mix 64-bit words or gain range differ by firmware | Read back after each write and assert. Derive ranges live. |
| Touch-panel pushes are rate-heavy | Coalesce in the core, throttle UI updates to the display refresh rate. |
| Shared HID access conflicts with MOTIV running | Detect a running MOTIV and offer to quit it. |
| Mic permission friction for the meter | Ask only when the meter is first shown. The meter is optional. |
| Trademark | Name "Motiv8", no Shure logos. "Works with Shure MV7" wording only. |
