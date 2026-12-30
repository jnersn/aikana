# Aikana logo assets

Mark: a sun over a horizon with shortening bars beneath it, in white on an apricot tile.

| Colour | Hex | Use |
|---|---|---|
| Apricot, light | `#E27C46` | Top of the tile's gradient |
| Apricot, deep | `#A8381F` | Bottom of the tile's gradient |
| Apricot, flat | `#DE7743` | Where a gradient does not fit: theme colour, the mark on its own |
| Espresso | `#3E2822` | Background of the readme banner and the link preview |
| White | `#FFFFFF` | The mark, and the name on dark or apricot |
| Ink | `#2B1B17` | The name on light |
| Shadow | `#4A100C` at 43% | The mark's shadow on a tile |

The tile's gradient is linear, straight from top to bottom.

The mark is drawn in a 100 x 100 box and fills 84 x 70 of it, centred. On a tile the horizon bar spans 67% of the tile's width and lies on the tile's centre line. The two lower bars are at 94% and 88% opacity. The sun's two lower corners are rounded with a radius of 2.2 in that box; the menu bar glyphs keep them sharp, where the difference does not show.

On a tile the mark has a crisp shadow, 1.8 to the right and 3.4 down in the mark's own box, drawn only outside the mark so it never shows through the lower bars. Rounded tiles also have a thin inner rim, white at 18%. The mark on its own and the menu bar glyphs are flat.

## logo/

- `aikana-mark-white.svg`, `aikana-mark-apricot.svg`: the mark alone, transparent background.
- `aikana-icon.svg`: the mark on a rounded tile, full bleed.
- `aikana-lockup-on-dark.svg`, `aikana-lockup-on-light.svg`: tile and the name. The name is Sora SemiBold converted to outlines, so no font is needed. Sora is under the SIL Open Font License.
- `png/`: the same at 1024 px (lockups at 4x).

## macos/

- `AppIcon.appiconset`: all ten macOS sizes, drawn on the macOS 11 to 15 icon grid (824 px tile on a 1024 px canvas, with the standard soft shadow). The app uses a copy in `Aikana/Assets.xcassets`.
- `MenuBar/MenuBar-fine|attention|failed.imageset`: one-colour template glyphs at 18 pt for the three menu bar states.
- `source/app-icon.svg`: the SVG the app icons were rendered from.

## web/

- `favicon.ico` (16, 32, 48), `favicon.svg`
- `apple-touch-icon.png` (180, square, no transparency)
- `icon-192.png`, `icon-512.png`, `icon-maskable-512.png`, `site.webmanifest`. The mark is smaller on the maskable icon (58%), to stay inside the area every mask shows.
- `og-image.png` (1200 x 630) for link previews
- `head.html`: the tags to paste into the page head. Replace `YOUR-DOMAIN`.
- `source/`: the SVGs the PNGs were rendered from.
