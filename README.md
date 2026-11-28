# Motiv8

A native, premium macOS companion app for the **Shure MV7** microphone, built as a modern replacement for the discontinued ShurePlus MOTIV desktop app.

> Motiv8 is an independent project. It is not affiliated with or endorsed by Shure Inc. "Shure", "MV7" and "MOTIV" are trademarks of Shure Inc.

**Status:** feature-complete v0.1 (Phases 0-8), including Motiv8 Mic noise cancellation. Releases are one signed, notarized installer package (app plus the Motiv8 Mic audio driver) with Sparkle updates; see `scripts/release.sh`. For development, `scripts/install-driver.sh` installs the driver locally.

## Highlights (planned for v1)

- Menu-bar popover for mute, gain, Auto Level and monitor mix, plus a full window for EQ, dynamics and presets
- Scene presets (Podcast, Live Streaming, Video Recording, Meetings, Voice-over) and per-app automatic presets
- Global mute hotkey (toggle, push-to-talk, push-to-mute) with an on-screen HUD
- Live input level meter, Identify mic, headphone volume
- Shortcuts actions, a `motiv8` CLI and `motiv8://` URLs
- Zero telemetry

## Requirements

- macOS 26 (Golden Gate) or later, Apple Silicon or Intel
- Xcode 26+, Rust (stable) with `aarch64-apple-darwin` and `x86_64-apple-darwin` targets
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Layout

```
crates/motiv8-core     Protocol engine and device model (Rust)
crates/motiv8-ffi      UniFFI bridge to Swift
crates/motiv8-cli      motiv8 command-line tool
crates/uniffi-bindgen  Host-only binding generator
apps/Motiv8            SwiftUI app (XcodeGen project.yml)
scripts/build-core.sh  Builds Motiv8Core.xcframework + Swift bindings
docs/                  Reverse-engineering notes and plan
```

## Build

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
cargo test --workspace
./scripts/build-core.sh
cd apps/Motiv8 && xcodegen generate && open Motiv8.xcodeproj
```

The Xcode target rebuilds the Rust core automatically before each build.

## Licence

MIT, see [LICENSE](LICENSE).
