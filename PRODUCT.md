# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

Native SwiftUI app for macOS 26 (Golden Gate) and later, universal binary. Menu-bar popover plus an optional main window.

## Users

Shure MV7 owners: podcasters, streamers, video creators and remote workers. They want fast, reliable control of their mic without a heavy suite. Usage happens mid-session from the menu bar, often while live or on a call, so glances and single actions dominate.

## Product Purpose

Replace the discontinued ShurePlus MOTIV desktop app with a native, premium one. Success means every MOTIV control (gain, mute, Manual/Auto Level, EQ, compressor, limiter, monitor mix, panel lock, LED behaviour, presets, sample-rate warning) plus a global mute hotkey with HUD, scene presets, per-app automatic presets, a live input meter, Identify, headphone volume, and Shortcuts/CLI/URL control.

## Positioning

The only lightweight, native MV7 controller. MOTIV is abandoned and Intel-only; MOTIV Mix is a large multi-device suite. Motiv8 competes on feel with Shure's official UI.

## Operating Context

Used from the menu bar during recording, streaming and calls; the main window is for setup (EQ, dynamics, scenes, automations). The mic's own touch panel can change mute at any time, and the app must reflect it live.

## Capabilities and Constraints

- Hardware truths (docs/01-motiv-reverse-engineering.md): gain 0-36 dB in 1.5 dB steps; gain locked while Auto Level is active; EQ/compressor/limiter apply in Manual mode only; headphone volume -20..0 dB; monitor mix 27 positions (13 = centre); touch-panel pushes require the bootDSP handshake.
- Zero telemetry. MIT open source. Multiple MV7s may be connected at once.
- Not in v1: firmware flashing, noise cancellation.

## Brand Commitments

Name: Motiv8. No Shure logos or trademarks beyond "works with Shure MV7" wording.

## Evidence on Hand

Real device transcripts and hardware-verified behaviour in docs/ and crates/motiv8-core/tests/fixtures/. No users, testimonials or benchmarks exist yet; do not fabricate them.

## Product Principles

1. Instant: the mic's state is readable at a glance.
2. Trustworthy: the UI never drifts out of sync with the hardware.
3. Quiet: nothing competes with a live session for attention.
4. Precise: controls feel studio-grade and map to real hardware steps.
