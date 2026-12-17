---
version: alpha
name: Brushed Reel
description: "A product-design iOS style: a cool silver-white brushed-aluminium faceplate fills the screen under one flat black readout strip. Light grotesk timecode glows white on the strip, small engraved labels sit on the metal, round inset buttons replace chips, and a single signal-red dot marks the one live thing. A large engraved reel is the signature object."
colors:
  primary: "#E8392B"
  light:
    plate-top: "#F4F5F6"
    plate-bottom: "#DADDE0"
    plate-mid: "#E7E9EB"
    engrave-dark: "#9EA3A8"
    engrave-light: "#FFFFFF"
    strip: "#141515"
    strip-raised: "#232526"
    strip-dim: "#3A3C3E"
    readout: "#F5F5F2"
    readout-dim: "#7C7F82"
    ink: "#1E2022"
    label: "#4A4E52"
    secondary: "#7D8287"
    tertiary: "#A7ACB1"
    led-off: "#2E3032"
  dark:
    plate-top: "#3A3D40"
    plate-bottom: "#26282A"
    plate-mid: "#303235"
    engrave-dark: "#17191A"
    engrave-light: "#4A4E52"
    strip: "#0B0B0C"
    strip-raised: "#1A1B1C"
    strip-dim: "#2E3032"
    readout: "#F5F5F2"
    readout-dim: "#6E7174"
    ink: "#ECEEEF"
    label: "#C4C8CC"
    secondary: "#9499A0"
    tertiary: "#6C7176"
    led-off: "#26282A"
typography:
  timecode-hero: { fontFamily: SF Pro, fontSize: 64px, fontWeight: 300, lineHeight: 1.0, letterSpacing: -1px }
  timecode: { fontFamily: SF Pro, fontSize: 34px, fontWeight: 300, lineHeight: 1.0, letterSpacing: -0.4px }
  page-title: { fontFamily: SF Pro, fontSize: 30px, fontWeight: 300, lineHeight: 1.1, letterSpacing: -0.5px }
  row-title: { fontFamily: SF Pro, fontSize: 18px, fontWeight: 400, lineHeight: 1.2, letterSpacing: -0.2px }
  body: { fontFamily: SF Pro, fontSize: 16px, fontWeight: 400, lineHeight: 1.4 }
  strip-label: { fontFamily: SF Pro, fontSize: 13px, fontWeight: 500, lineHeight: 1.0, letterSpacing: 1.2px }
  engraved-label: { fontFamily: SF Pro, fontSize: 12px, fontWeight: 400, lineHeight: 1.0, letterSpacing: 0.2px }
  chip-digits: { fontFamily: SF Pro, fontSize: 13px, fontWeight: 500, lineHeight: 1.0, letterSpacing: 0.4px }
  micro: { fontFamily: SF Pro, fontSize: 10px, fontWeight: 500, lineHeight: 1.0, letterSpacing: 1.4px }
  engraved-wordmark: { fontFamily: SF Pro, fontSize: 44px, fontWeight: 800, lineHeight: 1.0, letterSpacing: 3px }
rounded:
  none: 0px
  chip: 3px
  plate: 10px
  strip: 0px
  knob: 9999px
  full: 9999px
spacing:
  margin: 22px
  strip-padding: 22px
  knob: 44px
  knob-gap: 30px
  row-height: 68px
  section-gap: 28px
  hairline: 1px
---

# Design System: Brushed Reel (iOS)

All dimensions are iOS points (front matter writes `px`; 1px = 1pt). Reference device: 402pt-wide iPhone. The screens named below are examples; carry the treatment to any product.

## 1. Visual Theme & Atmosphere

Brushed Reel is a piece of 1960s studio hardware rendered as an app. The screen is two materials and nothing else: **a flat black readout strip** (`#141515`) along the top — behind the status bar, edge to edge, square-cornered — and **a cool brushed-aluminium faceplate** below it, a vertical silver-white gradient (`#F4F5F6` → `#DADDE0`) overlaid with fine horizontal hairline grain. There are no cards floating on the metal; things are *cut into* it. Panels are recessed plates with a dark top edge and a bright bottom edge; buttons are round knobs inset into a well; separators are engraved hairlines (a 1pt dark line with a 1pt white line directly under it).

The black strip is the instrument's display. Everything on it is a readout: a big **light-weight grotesk timecode** in near-white (`0.00.06`), small letter-spaced capitals in white or dim grey, tiny numbered chips, and LED dot columns. The strip is where the eye goes first and where live state lives.

Then there is **one signal-red dot** (`#E8392B`). On every screen exactly one thing is red: the record dot, the current LED, the active strip label. Red is a light, never a surface.

The signature object is **the reel**: a huge engraved circle with three trapezoidal cut-outs, a hub, and small screw holes, drawn in metal tones with the cut-outs showing black tape and a lighter inner sleeve. It occupies the lower half of hero screens and appears small as a thumbnail elsewhere.

**Key Characteristics:**
- Two materials: black readout strip on top, brushed silver faceplate below — no third surface colour
- Light (300) grotesk timecode, tabular digits, white on black
- Exactly one red (`#E8392B`) element per screen, always small and round or a short word
- Engraved labels: 12pt regular in `#4A4E52` over the metal, with a 0.5pt white highlight below
- Round inset knobs (44pt) with a radial top-left highlight instead of pills or chips
- Engraved hairline pairs instead of plain dividers
- Big reel with three cut-outs as the hero object

## 2. Color Palette & Roles

### Signal
- **Record Red** (`#E8392B`): the record dot, the live LED, one active strip word. One per screen. Same in dark mode.

### Faceplate (Light)
- **Plate Top** (`#F4F5F6`) → **Plate Bottom** (`#DADDE0`): the vertical gradient of the whole metal area.
- **Grain**: horizontal 1pt lines every 2–3pt in white at 25–40% / grey at 4–8%, random length — never visible as stripes, only as sheen.
- **Engrave Dark** (`#9EA3A8`) + **Engrave Light** (`#FFFFFF`): the paired lines of every cut, groove, and recess.

### Readout Strip
- **Strip** (`#141515`): the display. **Strip Raised** (`#232526`): chips and meter wells. **Strip Dim** (`#3A3C3E`): inactive chips. **LED Off** (`#2E3032`).
- **Readout** (`#F5F5F2`) active text; **Readout Dim** (`#7C7F82`) inactive text.

### Text on metal
- **Ink** (`#1E2022`): titles and values. **Label** (`#4A4E52`): engraved labels and row titles. **Secondary** (`#7D8287`). **Tertiary** (`#A7ACB1`).

### Dark mode
The faceplate becomes gunmetal (`#3A3D40` → `#26282A`), the strip goes deeper (`#0B0B0C`); engraving swaps to a dark low line with a faint light top line. Red stays.

## 3. Typography Rules

One family: **SF Pro** (default design). Weights 300 (timecode, titles), 400 (labels, rows), 500 (letter-spaced micro caps). No bold except the engraved wordmark, which is drawn as an embossed shape rather than read as text.

| Role | Size | Weight | Colour | Tracking | Notes |
|------|------|--------|--------|----------|-------|
| Timecode Hero | 64pt | 300 | Readout | −1pt | Tabular digits; one per screen |
| Timecode | 34pt | 300 | Readout | −0.4pt | Strip readout, `H.MM.SS` format with dots |
| Page Title | 30pt | 300 | Ink | −0.5pt | On metal, sentence case |
| Row Title | 18pt | 400 | Ink | −0.2pt | Recording names |
| Body | 16pt | 400 | Label | 0 | Note text |
| Strip Label | 13pt | 500 | Readout / Dim / Red | +1.2pt | ALL CAPS words (REC, NEXT, LOOP) |
| Engraved Label | 12pt | 400 | Label | +0.2pt | Title case above knobs |
| Chip Digits | 13pt | 500 | Strip on Readout / Dim | +0.4pt | `01`, `02` tape chips |
| Micro | 10pt | 500 | Secondary / Readout Dim | +1.4pt | ALL CAPS section marks ("TAPE", "IN  OUT") |

**Principles:** light weight = display; caps + tracking = hardware labelling; digits are always tabular; nothing on metal is ever white text.

## 4. Component Stylings

**Readout Strip** — full width, square corners, starts just below the status bar (a thin band of faceplate shows above it so the dark status-bar glyphs sit on metal), 22pt inner padding. Holds the timecode, the red dot (14–18pt circle) 14pt to its right, a strip-label row under it, tape chips, and an LED meter at the trailing edge.

**Tape Chips** — 22×20pt, 3pt radius. Active: Readout fill with Strip digits. Inactive: Strip Dim fill with Readout Dim digits. Preceded by the micro label `TAPE`.

**LED Meter** — a vertical column of 5pt dots, 4pt gap; lit dots Readout, unlit LED Off, the top lit dot Red if it is the screen's red. A 1pt horizontal hairline crosses it at the 0 dB mark.

**Inset Knob** — 44pt circle: outer recess ring (Engrave Dark top / Engrave Light bottom gradient, 1.5pt), face radial gradient `#FFFFFF` at top-leading → `#C9CDD1` at bottom-trailing, soft 2pt drop shadow `#000` at 18%. Engraved label 8pt above. Pressed: face gradient reverses.

**Engraved Plate (row container)** — 10pt radius recess: fill Plate Mid at 60%, 1pt inner stroke gradient (Engrave Dark at top → Engrave Light at bottom). Contains: leading inset knob (32pt) · tape box (`TAPE 01` micro caps in a 1pt Label outline) · row title · trailing black duration chip (Strip fill, Readout tabular 13pt, 3pt radius).

**Engraved Hairline** — 1pt Engrave Dark + 1pt Engrave Light directly beneath.

**Reel** — a circle stroked 1pt Engrave Dark, metal radial gradient; three trapezoidal cut-outs at 120° each showing black tape (`#141515`) on the outer half and a light sleeve (`#C7CCD0`) on the inner; central hub 22% of diameter with an engraved ring; three 2% screw holes. Engraved wordmark sits in the upper third.

**Bars on metal** — engraved weekly bars: 10pt wide, 3pt radius, recessed track (Engrave Dark at 25%) with a Label-filled value; the current bar is the only Ink-filled one (red is reserved for the strip).

**Navigation** — a bottom faceplate bar of five round inset knobs (32pt) with engraved 10pt labels; the current tab knob carries a tiny Readout LED dot above it. No tinted capsule, no blur.

## 5. Layout Principles

- **Strip first**: every screen opens with the black strip, 200–300pt tall on hero screens, 150–190pt on index screens.
- **Margins**: 22pt both sides on metal and strip.
- **Knob rows**: 5 knobs, distributed edge to edge within the margins; labels centred above.
- **Rows**: 68pt engraved plates, 10pt apart.
- **Section marks**: Micro caps label + engraved hairline, 28pt above a group.
- The reel is allowed to bleed past the bottom/side edges on hero screens.

## 6. Depth & Elevation

Depth is *machined*, not floating. Recess = dark top edge + light bottom edge. Raise = light top edge + soft 2pt shadow. The strip is flat — no shadows on it. Max shadow: radius 3, opacity 0.2, y 1.5. No glass, no blur, no coloured shadows.

## 7. Do's and Don'ts

**Do:** keep one red dot; use 300 weight for numbers; engrave every divider; put live state on the black strip; use tabular digits; let the reel be huge.

**Don't:** use cards with drop shadows; use a coloured accent other than red; use bold display type; put white text on metal; round the strip corners; add a second red element; use pill buttons or chips on metal.
