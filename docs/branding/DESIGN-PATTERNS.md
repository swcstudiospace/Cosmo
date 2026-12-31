# Cosmo — Design Patterns

The design system for Cosmo's branding. These patterns are the contract every
Cosmo asset follows; [BRANDING.md](BRANDING.md) is the asset inventory that
applies them.

## 1. Palette — bubblegum pink

Five tokens. No other colours appear in brand assets except the Avatar's own
colours and white.

| Token | Hex | Role |
| --- | --- | --- |
| `primary` | `#FF6FB5` | The brand colour. Header bands, strokes, gradient base. |
| `light` | `#FFC7DE` | Fills, chips, gradient mid-tones, dot grids. |
| `deep` | `#D6337F` | Emphasis: titles, arrows, the terminal phase, rules and captions. |
| `mist` | `#FFF0F7` | Ground. Page and diagram backgrounds, disc behind the Avatar badge. |
| `ink` | `#2B0A1E` | Primary text. A near-black plum, never pure black. |

Secondary text uses a muted ink (`#5A2340`). Gradients run `mist → light →
primary`, light at the top or left, deepening toward the bottom or right.

## 2. Typography

- **Typeface:** Noto Sans (system sans fallback: DejaVu Sans).
- **Wordmark:** `COSMO`, bold, letter-tracked, in `ink`, over a `deep` rule.
- **Tagline:** `THE SUPER INTELLIGENCE`, bold, tracked capitals, in `deep`.
- **Diagram titles:** bold `ink`, 46 units on the 1600-unit canvas; subtitles
  in `deep`; box titles in `deep`; body text in muted ink.

## 3. The Avatar patterns

The Avatar is the brand. Three patterns govern its use:

**The Badge** (icon). A circle crop of the Avatar — face and bunny hood — centred on
a `mist` disc with a `deep` ring, over the palette gradient. Used wherever a
square icon is required. The crop is a crop of the master, never a redraw.

**The Standee** (banner). The Avatar bust cut-out stands on the banner's
baseline at the right, over the gradient, with a soft ink shadow. The text
block keeps a clear zone to its left: no text may run under the figure.

**The Corner Mark** (diagrams). The Avatar bust sits in a **reserved clear
zone** in the bottom-right corner of every diagram: a 320×320-unit zone
(dashed `deep` outline) holding the bust and the `COSMO` caption. Diagram
content never enters the clear zone — layouts are planned around it, the way
the tool-surface diagram leaves its bottom-right cell empty. The zone is part
of the diagram template, not an afterthought pasted on top.

## 4. Diagram pattern

Every diagram follows one template (1600×1000):

- `mist` ground with a faint `light` dot grid.
- Title top-left in `ink`, subtitle beneath in `deep`.
- Nodes are white rounded rectangles (16-unit radius) with a 3-unit `primary`
  stroke; titles in `deep`, body in muted ink.
- Header bands are solid `primary` with white text.
- Arrows are 3-unit `deep` with filled arrowheads; a dashed arrow means a
  return or conditional path.
- The terminal state of a lifecycle is filled `deep` with white text.
- The clear zone (Pattern 3) is reserved before any content is placed.

Diagrams state facts, not aspirations: counts and rosters printed on a diagram
are the verified live figures at the date printed on it.

## 5. Production notes

- Assets are composed programmatically (Python + Pillow) from
  `assets/avatar.png`. The master's keyed edges carry green-screen spill in
  their fringe; the production pipeline despills (green-dominant pixels are
  pulled to their red channel) and hardens the alpha before compositing. The
  subject itself is never altered.
- SVG masters reference the corner-mark PNG relatively
  (`../assets/avatar-bust.png`). PNG renders are produced with CairoSVG from a
  copy with the image inlined as a data URI, because CairoSVG does not load
  local-file hrefs. When regenerating a diagram, re-render its PNG in the same
  change — the PNG is the canonical appearance.
- New diagrams start from the template in §4 and the palette in §1. If a
  diagram needs a colour outside the palette, the palette is wrong for the
  job — escalate, don't improvise.
