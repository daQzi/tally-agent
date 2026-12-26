---
version: alpha
name: Flight Deck
description: "A precise instrument over a dark stage: a near-black, violet-shadowed canvas holds one hairline hero visual and a huge tabular countdown, while a white sheet with 28pt corners rises over it carrying dense two-line rows. Colour means state only: a filled green, amber or red capsule glued to the time that matters; one soft violet marks the selected tab."
colors:
  primary: "#FFFFFF"
  accent: "#8E7CF8"
  light:
    canvas: "#F5F5F7"
    sheet: "#FFFFFF"
    hairline: "#E6E6EA"
    ink: "#111114"
    secondary: "#6B6B73"
    tertiary: "#A3A3AB"
    tab-well: "#ECECF0"
    state-ok: "#1DB954"
    state-caution: "#F5A623"
    state-alert: "#E5383B"
    state-info: "#2F7BF6"
    selected: "#8E7CF8"
  dark:
    canvas: "#1C1C1E"
    stage-shadow: "#262436"
    panel: "#2A2A2E"
    hairline: "#3A3A3F"
    ink: "#FFFFFF"
    secondary: "#B5B4C2"
    tertiary: "#77768A"
    tab-well: "#3A3A3F"
    state-ok: "#1DB954"
    state-caution: "#F5A623"
    state-alert: "#E5383B"
    state-info: "#2F7BF6"
    selected: "#8E7CF8"
typography:
  countdown: { fontFamily: SF Pro, fontSize: 52px, fontWeight: 700, lineHeight: 1.0, letterSpacing: -1.2px }
  figure: { fontFamily: SF Pro, fontSize: 48px, fontWeight: 700, lineHeight: 1.0, letterSpacing: -1.0px }
  title: { fontFamily: SF Pro, fontSize: 24px, fontWeight: 700, lineHeight: 1.15, letterSpacing: -0.4px }
  sheet-title: { fontFamily: SF Pro, fontSize: 18px, fontWeight: 700, lineHeight: 1.2, letterSpacing: -0.2px }
  row-value: { fontFamily: SF Pro, fontSize: 15px, fontWeight: 600, lineHeight: 1.2, letterSpacing: 0px }
  body: { fontFamily: SF Pro, fontSize: 14px, fontWeight: 400, lineHeight: 1.4, letterSpacing: 0px }
  meta: { fontFamily: SF Pro, fontSize: 12px, fontWeight: 500, lineHeight: 1.3, letterSpacing: 0px }
  eyebrow: { fontFamily: SF Pro, fontSize: 10px, fontWeight: 500, lineHeight: 1.2, letterSpacing: 0.6px }
  pill: { fontFamily: SF Pro, fontSize: 12px, fontWeight: 600, lineHeight: 1.0, letterSpacing: 0px }
  axis: { fontFamily: SF Pro, fontSize: 9px, fontWeight: 500, lineHeight: 1.0, letterSpacing: 0.3px }
  tab: { fontFamily: SF Pro, fontSize: 10px, fontWeight: 600, lineHeight: 1.0, letterSpacing: 0px }
rounded:
  block: 2px
  panel: 16px
  stat-panel: 18px
  sheet: 28px
  tab-bar: 9999px
  tab-well: 9999px
  pill: 9999px
  icon-button: 9999px
spacing:
  margin: 16px
  sheet-padding: 16px
  row-height: 52px
  panel-padding: 14px
  section-gap: 24px
  pill-height: 24px
  icon-button: 36px
  tab-height: 64px
---

## Project overrides

- **Scope**: Applied across Tally Agent (iOS, Android, macOS, Windows) while preserving 100% of existing product capabilities (full-bleed pure-black remote desktop video canvas, PTY/ConPTY remote terminal, remote file manager, Epay Pro checkout & redemption paywall, voice reply pipeline, Agent hook feed, and macOS/Windows floating capsule).
- **Dark-led hybrid across platforms**: Mobile screens pair the Flight Deck dark cockpit stage (`#1C1C1E` → `#262436`) with a 28pt white reading sheet (`#FFFFFF`, or `#2A2A2E` panel in dark appearance) and a 64pt floating capsule tab bar whose selected tab well uses soft violet `#8E7CF8`. Desktop (macOS/Windows) inherits the same hairline surfaces, tabular typography, and state-only accents so windows integrate cleanly beside IDEs and terminals.
- **60fps Motion pairings** (from `stringers.io/motion/`, implemented in pure SwiftUI / Compose Canvas + spring physics with Reduce Motion fallbacks):
  - `hold-to-confirm-fill-button`: destructive / high-impact triggers (Disconnect Host, Logout, Privacy / Terminate actions).
  - `send-paper-plane-micro-flight`: Agent reply send action.
  - `edge-magnetic-quick-island`: remote desktop landscape floating quick rail & macOS side-docked capsule polish.
  - `dynamic-pill-toast-notification`: mobile status toast pill & macOS capsule alert peek reveal.
  - `listening-aurora-edge-glow` + `deep-sapphire-sonar-pulse`: mobile voice recording state.
  - `swipe-to-action-spring-row`: Agent message feed quick triage (swipe right to resolve, swipe left to open terminal / reply).

# Design System: Flight Deck (iOS)

All dimensions are iOS points (front matter writes px; 1px = 1pt). Reference device: iPhone 17 Pro, 402pt wide.

## 1. Visual Theme & Atmosphere

Flight Deck is a cockpit instrument at night. The **stage** is near-black `#1C1C1E` lifting to violet-leaning `#262436` at the top, never pure black. It holds one hero instrument: a hairline polar dial with a white arc, a stem timeline, or an elevation curve with a hatched no-go zone, all labelled in tiny uppercase grey.

A **white sheet** rises over it (28pt top corners, grabber) carrying dense two-line rows: an uppercase tertiary label, then `CODE time ···· ▸ CODE time` in tabular Semibold. Analysis screens stay fully dark and use `#2A2A2E` panels instead of a sheet.

Colour is state only: a filled capsule on a row, a glowing live dot, the last tick of a bar. Violet `#8E7CF8` marks the selected tab and nothing else. The only large type is a tabular countdown (`1m 55s`) or one count figure.

**Key Characteristics:**
- Dark stage `#1C1C1E`→`#262436` + white sheet, 28pt top radius, shadow only on its edge
- One hero instrument per screen in 1pt white / `#3A3A3F` hairlines
- Live point: 12pt green dot, 2pt white ring, 24pt glow (30%→0%)
- Filled green/amber/red state capsules, 24pt; blue is dot + text only
- Two-line rows on 0.5pt hairlines, dotted leader, no per-row cards
- Times, codes, durations, counts in `.monospacedDigit()`; codes uppercase
- Floating capsule tab bar (white or `#2A2A2E`), violet selected item

## 2. Color Palette & Roles

### Ink
- **Dark**: ink `#FFFFFF` (titles, countdown, arcs), secondary `#B5B4C2` (units, sub-lines), tertiary `#77768A` (eyebrows, axes, dial ticks).
- **Light**: ink `#111114` (row values, sheet titles), secondary `#6B6B73` (meta), tertiary `#A3A3AB` (label lines, dates, counters).

### Surfaces
- **Stage** `#1C1C1E`, top glow `#262436` (linear to 45% height). **Panel** `#2A2A2E`, 0.5pt `#3A3A3F` border.
- **Sheet** `#FFFFFF`; light-only canvas `#F5F5F7`; divider `#E6E6EA`. Dark hairline `#3A3A3F` for rings, grids, separators.

### Accent discipline
- OK `#1DB954`, Caution `#F5A623`, Alert `#E5383B`, Info `#2F7BF6` (neutral transition, dot only). Violet `#8E7CF8`: selected tab only.
- Mode: **dark-led hybrid**: dark stage, light reading sheet; `light` tokens cover sheet-only screens.

Contrast: white on `#1C1C1E` 16.8:1; `#6B6B73` on white 5.3:1. Amber pill label `#111114`.

## 3. Typography & Hierarchy

| Role | Font | Size | Weight | Tracking | Use |
|---|---|---|---|---|---|
| Countdown | SF Pro | 52 | 700 | -1.2 | Stage footer; units 22pt secondary |
| Figure | SF Pro | 48 | 700 | -1.0 | Single total; unit 18pt secondary |
| Title | SF Pro | 24 | 700 | -0.4 | Screen title |
| Sheet Title | SF Pro | 18 | 700 | -0.2 | Group heads |
| Row Value | SF Pro | 15 | 600 | 0 | `CODE time` lines, panel figures |
| Body | SF Pro | 14 | 400 | 0 | Paragraphs, timeline events |
| Meta | SF Pro | 12 | 500 | 0 | Counters, sub-lines |
| Eyebrow | SF Pro | 10 | 500 | +0.6 | UPPERCASE label lines |
| Pill | SF Pro | 12 | 600 | 0 | State capsules |
| Axis | SF Pro | 9 | 500 | +0.3 | Chart ticks |
| Tab | SF Pro | 10 | 600 | 0 | Tab labels |

Principles: hierarchy is weight and size, never colour. Eyebrows are the only all-caps text, always tertiary, fields joined by ` · `; use a true minus. Chinese: PingFang SC Semibold for titles, Regular for rows; keep codes, times and numbers in Latin tabular digits so the column rhythm survives; do not uppercase or track Chinese eyebrows.

## 4. Component & Surface Craft

- **Header**: eyebrow 4pt above Title; top-right 36pt circle button, 0.5pt hairline ring, 18pt line glyph.
- **Polar dial**: ~330pt, 0.5pt rings at 30/60°, 1pt outer ring ticked every 10°, labels every 30°, cardinals 11pt 700. Path: 2.5pt white arc, past segment dotted `#77768A`, 8pt hollow nodes with 13pt Semibold times.
- **Stage footer**: eyebrow + state pill + 17pt time left; Countdown right.
- **Sheet**: 28pt top radius, shadow `black 24% / r24 / y-6`, 36×4 grabber; Sheet Title left, Meta tertiary right.
- **Row**: 52pt min; eyebrow line, then Row Value with a 1pt dotted leader (4pt pitch, `#A3A3AB`) to `▸ CODE time`; state trailing; 0.5pt `#E6E6EA` separator.
- **State pill**: 24pt capsule, 10pt h padding, 14pt white dot-glyph + 6pt + label. Quiet variant: 14pt coloured dot + Meta secondary, no fill.
- **Stat panel**: `#2A2A2E`, 18pt radius; 4-column strip, 0.5pt dividers, eyebrow over value.
- **Timeline**: 44pt time column, 1.5pt rail; past nodes 8pt filled ink, current 14pt green ring, future hollow tertiary on a dotted rail with greyed text.
- **Key-value rows**: 44pt, Body secondary left, Row Value right.
- **Tab bar**: floating 64pt capsule, 16pt margins, shadow `black 10% / r20 / y6`; 4 items, 22pt filled glyph + label; selected in a 96×48 tab-well capsule, violet; others ink.

## 5. Layout, Spacing & Rhythm

- Margin 16pt; sheet/panel padding 14–16pt; groups 24pt apart.
- Stage fills the top ~60% on hero screens; title block 8pt below status bar, chart 16pt below it.
- Right-aligned meta shares the baseline of the left heading.
- Bottom content inset ≥ 100pt for the floating tab bar; the last row may scroll under it.
- 4pt grid; numbers right-aligned to one trailing edge.

## 6. Data, Media & Interactive States

- **Stem timeline**: 1pt white stems, 7pt hollow ring + 12pt Semibold value; "now" stem gets the green glow dot. Excluded zones: 45° hatch, 1pt `#3A3A3F` at 6pt pitch.
- **Curve**: 2pt white line, 16%→0% fill, green live dot, future dotted.
- **Block bars**: 14×6pt blocks, 2pt radius, 2pt gap; inactive `#3A3A3F`, selected column white, count above.
- **Tick bars**: 1.5pt ticks at 3.5pt pitch `#77768A`, last 1–2 in state colour; tabular count right.
- **Scatter disc**: 64pt hairline circle, 3pt white dots. **Summary chip**: green capsule + glyph + percentage.
- **Countdown**: white; on state change digits roll (`.numericText()`) and tint to the state colour.
- **Pressed**: row fill `#F5F5F7` / `#3A3A3F`, buttons scale 0.97. **Selected**: tab well only.
- **Empty**: Sheet Title + one secondary line over an empty hairline instrument; no illustration.

## 7. Do's & Don'ts

**Do**
- One hero instrument on the stage; every list on the sheet or a panel.
- Glue one state pill to the time that matters in each row.
- Tabular digits for every time, code, duration and count.
- Draw instruments in white hairlines; only the live dot glows.

**Don't**
- Never use purple-to-blue hero gradients; the stage is near-black with a faint violet lift.
- Never colour text that has no state; no brand-tinted titles or links.
- Never use proportional digits in time columns.
- Never use grouped inset "Settings" tables for the main list.
- Never put glass on every card; one translucent layer at most.
- Don't use pure black or shadows beyond the sheet edge and tab bar.
