# ShurePlus MOTIV (macOS) - Reverse Engineering Findings

Target: `/Applications/ShurePlus MOTIV.app`, version `1.5.4-556`, bundle `com.shure.motiv.desktop`.
Method: static analysis only (bundle inventory, asar index parsing, webpack source-map recovery, IOKit import table, string tables). Nothing was executed and nothing was sent to the microphone yet.

Legend: **[O]** observed directly in shipped artifacts, **[I]** inferred, **[?]** unknown, needs a live check.

## 1. Why it barely runs on current macOS

- **[O]** Every Mach-O is `x86_64` only. Runs under Rosetta 2, which Apple is phasing out.
- **[O]** `LSMinimumSystemVersion` 10.11, old Electron + Squirrel/ReactiveObjC/Mantle frameworks, TLS 1.0 exceptions.
- **[O]** Ships ~200 MB for what is, for the MV7, a 64-byte HID text protocol.

## 2. Architecture

```
Electron main (Node, TypeScript)      <- MV7 + MV88+ control lives HERE
  node-hid 2.1.1 + usb-detection 4.13.0
  RPC over IPC
Angular renderer (Material UI)        <- UI, presets, analytics (Mixpanel)
  GraphQL (Apollo) to:
SystemAPI/shure-system-api-server     <- Node app packed with vercel/pkg ("@shure/phoenix-server" 12.0.131)
  device-manager/ShureDeviceManager   <- C++ (boost), IOKit HID, DDL.dat (AES-encrypted zip)
                                         used for MVX2U + other Shure gear, NOT for the MV7
```

- **[O]** `app.asar` ships `main.js.map` with full `sourcesContent`: 60 first-party TypeScript files recovered (e.g. `libs/electron/sh-mics/src/lib/microphones.service.ts`).
- **[O]** `SupportedProducts` in the Electron layer: `4113 MV88+`, `4114 MV7`. MVX2U goes through the GraphQL System API instead.
- **[I]** For an MV7-only clone, the whole SystemAPI/DeviceManager tier can be dropped.

## 3. Device discovery

- **[O]** USB vendor `5357` (0x14ED), product `4114` (0x1012), manufacturer string `Shure Inc`.
- **[O]** Filter out the HID interface whose path/product contains `PlaylistControl` (that is the consumer-control/media-keys interface). Keep the vendor HID interface.
- **[O]** Hot-plug: on USB add, wait 500 ms, re-enumerate HID.
- **[O]** Discovery sequence (each retried up to 10x at 500 ms): `su adm`, `pkgVersion`, `dspVersion`, `fwVersion`, `serialNum`, `interfaceId`.

## 4. Transport and framing

- **[O]** Plain HID output/input reports, 64 bytes.
- **[O]** Command = ASCII text, zero-padded to 64 bytes. On Windows a leading `0x00` report ID is prepended; on macOS none.
- **[O]** Request/response: write one report, read one report. Strip `\0` and `\n`.
- **[O]** Replies are `key=value` (e.g. `inputGain=30dB`, `micMute=on`) or `block <ID> <HEX>` for DSP blocks.
- **[O]** Error replies contain `not valid`, `no such command`, `enter 'help' or '?' for help` or `[failed]`. `[No Reply]`, `su=sup`, `su=adm` are ignored.
- **[O]** The device also pushes unsolicited reports (e.g. when the touch panel changes gain or mute). A `dspMode` push triggers a full block re-read.
- **[I]** This is a debug-style command shell (`help`/`?` exists). `su adm` elevates to admin.
- Pacing: 50 ms between commands, 2000 ms after a `dspMode` change.

## 5. Session boot

1. `bootDSP C` - reply contains `dspBooted` on success. Reply `isBooting` means retry (500 ms, up to 60x). Reply `Locked` means send `lock off`, retry, then restore `lock on`.
2. Read all properties (section 6), resend anything missing with response validation.
3. Close the request/response handle and open a long-lived listener for pushes.

## 6. MV7 command surface

### 6a. Plain commands (`<key>` to read, `<key> <value>` to write)

| Key | Values | Notes |
|---|---|---|
| `micMute` | `on` / `off` | Mic mute (touch panel) |
| `inputGain` | dB, numeric | Manual gain; reply `inputGain=NNdB` |
| `dspMode` | `1` = Manual, `2..7` = Auto Level | 2 Near/Natural, 3 Near/Dark, 4 Near/Bright, 5 Far/Natural, 6 Far/Dark, 7 Far/Bright |
| `audioMute` | `on` / `off` | |
| `lock` | `on` / `off` | Touch panel lock |
| `getSampleRate` | reply `CurrentRate`, `inDepth`, `outDepth` | |
| `getSampleRate in` / `out` | reply `inRate` / `outRate` | |
| `rateMismatch` | | Drives "sample rate mismatch" warning |
| `meterMode` | `on` / `off` | LED "live meter" behaviour, needs `interfaceId >= 0.1.0` |
| `dimMode` | `on` / `off` | LED dimming, needs `interfaceId >= 0.1.0` |
| `getSAPSN`, `myCID` | read-only | Gated on newer `interfaceId` |
| `pkgVersion`, `dspVersion`, `fwVersion`, `serialNum`, `interfaceId` | read-only | `interfaceId=1` means `0.0.1` |

### 6b. DSP blocks (`getBlock <ID>` / `setBlock <ID> <ENUM>`)

| ID | Property | Options (GUI = ENUM) |
|---|---|---|
| `19` | `peakRmsCompressorSelect` | 0 Off, 1 Light, 2 Medium, 3 Heavy = `00000000..00000003` |
| `1F` | `limiterSelect` | Off `00000000`, On `00000001` |
| `31` | `sm7EqSelect` | 1 Flat, 2 High pass, 3 Presence boost, 4 HP + Presence = `00000000..00000003` |
| `22` | `monitorMix` | 0..26 slider, 13 = midpoint (mic vs playback). 64-bit gain words, e.g. `000020C5004026E7` |
| `99` | `dspBypass` | Off `0080000000000000`, On `0000000000800000` |
| `02` | `deessbypass` | On `0080000000000000`, Off `0000000000800000` |
| `03` | `bassTameBypass` | same encoding as `02` |
| `32` | `deessSelect` | Setting 1..3 |
| `33` | `bassTameSelect` | Setting 1..2 |
| `34` | `dynamicsModeEQSelect` | Off, Close/Far x Neutral/Dark/Bright = `0..6` |
| `04` | `pgaBoostAuxInputGain` | ignored for MV7 |
| `21` | `alc` | ignored for MV7 |

Full option tables (all 27 monitor-mix words etc.) were extracted to a local scratch `properties.json`; they are Shure data, so Motiv8 should re-derive them from a live device rather than vendor the file.

## 7. App-level features in MOTIV (MV7)

- Manual mode: gain slider, EQ (4 presets with frequency-response graphic), compressor (Off/Light/Medium/Heavy), limiter.
- Auto Level mode: mic position (Near/Far) x tone (Dark/Natural/Bright).
- Monitor mix slider (mic vs playback).
- Mic mute, touch-panel lock, LED live-meter and dim toggles.
- Presets: save/apply/manage/import/export (stored app-side; the device has no preset memory for MV7). Apply order: all props, then `inputGain` last.
- Sample-rate mismatch warning with "Launch Sound Panel" button (opens Audio MIDI Setup).
- Firmware update, tray/menu-bar window, auto-launch at login, preferences, Mixpanel analytics.

## 8. Firmware update

- **[O]** Catalogue: `https://prod.rel-api.shure.services/electron/com.shure.motiv/` and legacy `http://wwb.shure.com/motiv/`. Package is a zip with XML manifest.
- **[O]** MCU flashing uses the Cypress PSoC bootloader protocol over the same HID pipe: packets `0x01 .. 0x17`, 16-bit checksum, commands `0x31..0x3B` (`EnterBootLoader` with security key, `GetFlashSize`, `SendData`, `ProgramRow`, `VerifyRow`, `SetActiveApp`, `GetAppStatus`, `ExitBootLoader`). Multi-app bootloader.
- **[O]** A separate DSP image update path exists (`dsp-update.service.ts`).
- **[?]** Whether Shure's endpoints still serve packages. Firmware flashing is the only bricking risk in the whole project.

## 9. Live verification (2026-11-27, read-only, user's MV7)

Device: pkg `1.2.19`, DSP `0.0.5.22`, FW `0.0.52.0`, `interfaceId=0.3.0`.

- **[O]** Two HID interfaces: IF3 usage page `0xFF00` (vendor, the control pipe) and IF4 page `0x000C` (consumer control, i.e. "PlaylistControl"). Select by usage page `0xFF00`.
- **[O]** `hidapi` write of `0x00` + 64-byte ASCII payload (65 bytes) works on macOS. Replies are 64-byte reports, newline-terminated.
- **[O]** Plain reads work without `bootDSP C` or `su adm`.
- **[O]** One command can produce **several reports** (`getSampleRate` yields `CurrentRate`, `outDepth`, `inDepth`; `help` yields a multi-line listing). The transport must be a line stream with a reader task, not strict one-write-one-read.
- **[O]** `help` lists the full command set:
  `audioMute micMute volume inputGain fwVersion serialNum dspMode dspVersion bootDSP getSampleRate getBlock setBlock pkgVersion lock myCID dimMode meterMode rateMismatch deviceType interfaceId identify getSN getSAPSN`.
  Never used by MOTIV: `volume`, `deviceType`, `identify`, `getSN`. No `su` command exists on this firmware.
- **[O]** Hidden command replies: `volume=-5dB` ([I] headphone output level), `deviceType=04F37A8C-FD5A-11E3-ACBA-0015C5F3F612` (model GUID, usable for detection), `getSN` returns a bare 20-hex-digit string (no `key=`), `myCID=XXXXXXXX-...` (redacted), `getSAPSN=` (empty), `rateMismatch=off`.
- **[O]** `identify` replies `OK`. Mute/lock/dim/meter state identical before and after. LEDs blink (confirmed by eye by the user).
- **[O]** Not every reply is `key=value` (`getSN`, `identify`): the parser must correlate by pending command, not only by key.

## 10. Write path (Phase 2 hardware-in-the-loop, 2026-11-27)

All verified on the user's MV7 (pkg 1.2.19); every test restored the mic, confirmed by a before/after `motiv8 status` diff.

- **[O]** Writes echo the new value: `micMute on` -> `micMute=on`, `setBlock 31 00000002` -> `block 31 00000002`. Writing the current value is accepted.
- **[O]** All six Auto Level `dspMode` values, every EQ/compressor option, the limiter, monitor mix, headphone volume, LED dim/meter and panel lock round-trip.
- **[O]** `inputGain` while in Auto Level replies **`Locked`**: Auto Level owns the gain. Manual mode (`dspMode 1`) unlocks it.
- **[O]** Gain grid: **0..36 dB in 1.5 dB steps**. Off-grid values round **down** (`26` -> `25.50dB`, `33.7` -> `33dB`), out-of-range values clamp (`37` -> `36dB`, `-1` -> `0dB`). A value that rounds to the *current* gain without being exactly it replies `[Failed]` (e.g. `28` at 27 dB). A `dB` suffix is rejected. Replies use `27dB` / `25.50dB`.
- **[O]** Headphone `volume`: **-20..0 dB**, 1 dB steps, clamped, decimals truncated (`-5.5` -> `-5dB`).
- **[O]** Malformed values reply `[Failed]` (e.g. `dimMode maybe`).
- **[O]** `bootDSP C` replies `dspBooted`. **Touch-panel pushes only arrive after `bootDSP C`**: before it, mute taps produce nothing; after it, the control interface pushes `micMute=on` / `micMute=off`. The consumer-control interface (page `0x000C`) stayed silent.
- **[?]** Swiping the touch panel visibly changes the LEDs but pushed nothing, and `inputGain`, `volume` and block `22` read back unchanged (Auto Level mode). What the swipe adjusts in Auto Level is unknown. If it changes something unreported, the app should re-poll a few values while visible.

## 11. Open questions (remaining)

1. What a panel swipe changes in Auto Level vs Manual mode, and whether Manual-mode gain swipes are pushed.
2. Meaning of blocks `21` (ALC, `3B9E252E` in Far/Natural) and `34` (tracks Auto Level position/tone) for display purposes.
3. Whether `meterMode`/`dimMode` pushes exist (no panel control for them observed).
