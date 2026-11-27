---
name: Motiv8
description: Native control app for the Shure MV7, set like a tour poster.
colors:
  live: "#2FE06B"
  live-light: "#12A150"
  muted: "#FF4433"
  muted-light: "#EE3424"
  pick: "#FFE23A"
  pick-light: "#FFD60A"
  signal: "#2FE06B"
  signal-light: "#12A150"
  link: "#5FE893"
  link-light: "#0B7A3B"
  ground: "#17191F"
  ground-light: "#F1F2F5"
  surface: "#1D2027"
  well: "#121419"
  well-light: "#E6E8EE"
  knob: "#343946"
  seam: "#2D313C"
  seam-light: "#D7DAE2"
  led-off: "#272B35"
  ink: "#F4F5F8"
  ink-light: "#0C0D11"
  ink-2: "#A3A9B7"
  ink-3: "#80879A"
  ink-3-light: "#6B7184"
  live-ink: "#0C0D11"
typography:
  headliner:
    fontFamily: "Big Shoulders, sans-serif"
    fontSize: "76px"
    fontWeight: 900
    lineHeight: 0.82
    letterSpacing: "-1px"
  page-title:
    fontFamily: "Big Shoulders, sans-serif"
    fontSize: "52px"
    fontWeight: 900
    letterSpacing: "-0.5px"
  readout:
    fontFamily: "Big Shoulders, sans-serif"
    fontSize: "40px"
    fontWeight: 900
  scene-name:
    fontFamily: "Big Shoulders, sans-serif"
    fontSize: "20px"
    fontWeight: 700
    letterSpacing: "0.3px"
  section:
    fontFamily: "Archivo, sans-serif"
    fontSize: "14px"
    fontWeight: 600
  body:
    fontFamily: "Archivo, sans-serif"
    fontSize: "13px"
    fontWeight: 400
  label:
    fontFamily: "Archivo, sans-serif"
    fontSize: "11px"
    fontWeight: 400
rounded:
  tight: "4px"
  control: "6px"
  tile: "10px"
spacing:
  gap: "8px"
  field: "14px"
  inset: "16px"
  page: "40px"
components:
  button-primary:
    backgroundColor: "{colors.live}"
    textColor: "{colors.live-ink}"
    rounded: "{rounded.control}"
    padding: "8px 14px"
  button-secondary:
    textColor: "{colors.ink-2}"
    rounded: "{rounded.control}"
    padding: "8px 14px"
  segmented:
    backgroundColor: "{colors.well}"
    rounded: "{rounded.control}"
    padding: "2px"
  segment-selected:
    backgroundColor: "{colors.knob}"
    textColor: "{colors.ink}"
    rounded: "{rounded.tight}"
  scene-row-selected:
    backgroundColor: "{colors.pick}"
    textColor: "{colors.ink-light}"
    rounded: "{rounded.tight}"
    padding: "9px 10px"
  headliner-live:
    backgroundColor: "{colors.live}"
    textColor: "{colors.live-ink}"
    padding: "14px 16px"
  headliner-muted:
    backgroundColor: "{colors.muted}"
    textColor: "{colors.live-ink}"
    padding: "14px 16px"
---

# Design System: Motiv8

## Overview

The mic's state is the headliner. Motiv8 borrows the grammar of a tour poster: a full-width band of flat ink carries one huge condensed word (LIVE or MUTED), and everything else is set in a calm grotesk on a cool graphite or paper ground. Scenes read like tour dates. The world lends type, palette and that one signature move; layout and controls stay native macOS so the app is operable at a glance mid-session.

Dark mode is the studio default (soft graphite, never jet black); light mode is a cool paper. Both share the same inks.

## Colors

### Primary
- **MV7 Green (`live`)**: the LIVE band, primary buttons, slider fill, checkboxes. One colour that means "on air and fine".

### Secondary
- **Fluoro Red (`muted`)**: the MUTED band and nothing else outside errors. Red only ever means muted.
- **Riso Yellow (`pick`)**: the selected scene. Selection, never status.

### Tertiary
- **Signal Green (`signal`)**: connection dot and the lit LED ladder.

### Neutral
- `ground`, `surface`, `well`, `knob`, `seam` build depth by tone and hairlines; `ink`, `ink-2`, `ink-3` are text in falling emphasis (`ink-3` stays at or above 4.5:1 on `ground`).

### Named Rules
- **One colour, one meaning.** Green is live, red is muted, yellow is selected. No colour is reused for a second meaning.
- **State never rides on colour alone.** The band's word changes (LIVE / MUTED) and the meter dims when muted.

## Typography

Big Shoulders (condensed, heavy) is the poster voice: headliner, page titles, readouts, scene names. Archivo is the working UI face for everything users read in sentences or labels. Both are bundled (OFL).

### Hierarchy
- Headliner 76 / page title 52 / readout 40-44 / scene name 18-20 in Big Shoulders.
- Section 14 semibold, body 13, detail 12, label 11 in Archivo. Labels are sentence case; no tracked-caps eyebrows.

## Layout

Popover is 360 pt: top bar, headliner band, readouts row split by a hairline, controls, monitor mix, scenes list, footer. The main window is a 52 pt toolbar (traffic lights, M8 mark, bordered mic box, page switches), the headliner as a full-width strip, then a page body: Scenes uses a 300 pt list column plus an editor in two columns (Voice 384 pt, Monitoring).

## Elevation & Depth

Flat. Depth comes from tonal steps (`well` below `ground` below `knob`) and 1 px `seam` hairlines, not shadows. The only shadows are the slider thumb (2 pt blur) and floating surfaces (popover, HUD).

## Shapes

Square-cut: 4 pt inside controls, 6 pt for controls and boxes, 10 pt for the HUD. No pills, no capsules.

## Components

### Buttons
Primary is a filled green rectangle; secondary a hairline box with `ink-2` text. Band buttons (Mute/Unmute) are white-outlined on the coloured band.

### Inputs / Fields
Segmented control (sunken `well` with a raised `knob` segment) for every choice of 2-4 options. Square checkboxes in green. Sliders: 2 pt rail, square thumb, tick marks, continuous drag that snaps to hardware steps.

### Navigation
Toolbar page switches are icon + label; the active one sits on a `knob` box with a hairline.

### Headliner (signature)
Full-width ink band with the state word in Big Shoulders 72-76 and mode detail beneath. Green for LIVE, red flood for MUTED. Appears in the popover, as the main window's strip, and as the mute HUD.

### LED Ladder (signature)
Segmented level meter echoing the MV7's own panel: green segments, the top 15% hot (red on ground, yellow on the band).

## Do's and Don'ts

### Do:
- Do keep the headliner the loudest thing on screen.
- Do use segmented controls for mode, position, tone, EQ and compressor.
- Do write labels and errors in plain language ("Auto Level controls this. Switch to Manual first.").

### Don't:
- Don't use pills or capsule buttons.
- Don't use serif or italic display type.
- Don't use amber-on-graphite or any second accent for status.
- Don't add kicker/eyebrow labels above headings.
- Don't use pure black grounds.
