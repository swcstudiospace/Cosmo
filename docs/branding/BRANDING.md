# Cosmo — Brand Kit

Branding assets for **Cosmo, the Super Intelligence** (Spectrum Web Co).
Every asset in this kit is built from the actual exported Avatar — composited,
never redrawn or regenerated. The design system behind the kit is documented in
[DESIGN-PATTERNS.md](DESIGN-PATTERNS.md).

## Assets

| Asset | File | Size | Use |
| --- | --- | --- | --- |
| Avatar (master export) | `assets/avatar.png` | 1600×1600, transparent | The source of truth. Every other asset derives from it. |
| Avatar bust (corner mark) | `assets/avatar-bust.png` | 1000×1000, transparent | The diagram corner mark and small-space branding. |
| Icon | `assets/icon-1024.png` | 1024×1024 | App / organisation icon, large. |
| Icon | `assets/icon-512.png` | 512×512 | App / organisation icon, standard. |
| Banner | `assets/banner-1280x640.png` | 1280×640 | GitHub social preview (see below) and presentation headers. |
| Banner, README variant | `assets/banner-readme-1280x320.png` | 1280×320 | Top-of-README header image. |

## Diagrams

Colour-matched diagrams in the bubblegum-pink system, each carrying the Avatar
in the reserved bottom-right clear zone. SVG is the master; PNG is the
reference render at 2400px wide.

| Diagram | Master | Render | Shows |
| --- | --- | --- | --- |
| Architecture | `diagrams/architecture.svg` | `diagrams/architecture.png` | Hosts, Session Provider, CosmoHost, MCP backends, surfaces, and the Texas data plane (Databend ledger, JetStream flow). |
| Continuum lifecycle | `diagrams/continuum-lifecycle.svg` | `diagrams/continuum-lifecycle.png` | The five node phases and the only transitions that exist between them. |
| Tool surface | `diagrams/tool-surface.svg` | `diagrams/tool-surface.png` | The host-native tool families served by CosmoHost. |

## Using the kit

**GitHub social preview.** Upload `assets/banner-1280x640.png` under
*Repository → Settings → General → Social preview*. This is a settings action;
it cannot be committed to the repo.

**README header.** The README variant is sized for the top of a README:

```markdown
![Cosmo — the Super Intelligence](docs/branding/assets/banner-readme-1280x320.png)
```

**Organisation / app icon.** Use `assets/icon-1024.png` (or the 512 where a
smaller file is required). Do not stretch, recolour, or place the icon on a
non-palette background — the gradient field is part of the mark.

**Diagrams in documents.** Prefer the PNG renders — they are the canonical
appearance. The SVG masters reference `../assets/avatar-bust.png` relatively;
some renderers (including GitHub's SVG pipeline and CairoSVG) do not resolve
external references inside SVG, which is exactly why the PNG render ships
alongside each master.

**The Avatar is never redrawn.** New assets are composed from
`assets/avatar.png` with the palette in DESIGN-PATTERNS.md. If an asset cannot
be composed from the master, it does not ship until the Avatar itself is
re-exported by the owner.
