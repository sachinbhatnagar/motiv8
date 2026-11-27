---
version: 1
slug: "apps-motiv8-sources-popoverview-swift"
primary_target: "apps/Motiv8/Sources/PopoverView.swift"
related_targets: []
---

# Surface: menu-bar popover

Mode: Operate. Audience: MV7 owners mid-session (recording, streaming, calls). Job: read mic state at a glance, mute, switch mode, nudge monitor mix, fire a scene. Constraints: PRODUCT.md hardware truths; native SwiftUI controls; 360 pt wide popover; dark and light; must beat Shure's official UI.

## Direction contract

THESIS: The mic's state is the headliner, set like a tour poster's top line; refuses the category default of a grey card stack with an accent dial.
OWN-WORLD: Three risograph inks (blue live, fluoro red muted, yellow selection) on cool ink-black; heavy condensed grotesk for readouts, plain grotesk for UI; square-cut corners, hairline seams, no pills, no shadows.
STORY: User glances, sees LIVE or MUTED and the mode in one line, acts in one click, leaves.
FIRST VIEWPORT: Device line on top; full-width headliner band (state word + mode) carrying the mute action; gain and input meter as monumental numerals with an LED ladder; segmented mode control; position/tone; monitor mix slider; scenes as a tour-dates list; footer with Open, Settings and an isolated Quit.
FORM: Tour-poster typography, candidate 6 of 7 by resonance. seed:54747b5af191b2fa
FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
