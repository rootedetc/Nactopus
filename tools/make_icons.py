"""make_icons.py - renders Nactopus PNG icons from ui/assets/nactopus-logo.svg.

Outputs:
  ui/assets/nactopus-logo.png  256x256 RGBA (the full-colour logo)
  ui/icons/nactopus            192x141 RGBA tile, tinted #EDEDFF
  ui/icons/nactopus_click      192x141 RGBA tile, pure white #FFFFFF
  ui/icons/nactopus_disable    192x141 RGBA tile, muted grey #6E7482

The extensionless tile names match the PSA TwoToneButton contract used by
nac-garage (NAME, NAME_click, NAME_disable at 192x141, the drawing filling
about 74% of the tile height).

For the tiles the dark #091119 interior of the crest is masked to
transparent and the #eaf1f5 / #39c6d6 crest pixels are recoloured to the
tint.  That is done on the rendered pixels (rather than by editing the SVG
fills, which would paint the outer shield solid and merge the interior
octopus into it): pixels are classified by their distance to the dark
interior colour versus the light/cyan crest colours, so the shield rim,
octopus and circuit marks stay visible as line art on a transparent tile.
Everything is rendered oversampled and downscaled for clean antialiasing.
"""
import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
SVG_PATH = ROOT / "ui" / "assets" / "nactopus-logo.svg"
LOGO_PNG = ROOT / "ui" / "assets" / "nactopus-logo.png"
ICON_DIR = ROOT / "ui" / "icons"

OVER = 4  # oversampling factor for antialiased edges

TILE_W, TILE_H = 192, 141
CREST = int(round(TILE_H * 0.74))  # crest height in the tile, as in nac-garage

DARK = (0x09, 0x11, 0x19)      # #091119 interior shield / eye details
LIGHT = (0xEA, 0xF1, 0xF5)     # #eaf1f5 shield rim, head and arms
CYAN = (0x39, 0xC6, 0xD6)      # #39c6d6 circuit marks


def hex_rgb(value):
    value = value.lstrip("#")
    return (int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16))


def render_svg(svg_bytes, width, height):
    """Render SVG bytes to a PIL RGBA image via rsvg-convert (stdin -> stdout)."""
    converter = shutil.which("rsvg-convert")
    if not converter:
        raise SystemExit(
            "rsvg-convert not found on PATH; install librsvg "
            "(e.g. `brew install librsvg` on macOS) and re-run.")
    try:
        done = subprocess.run(
            [converter, "-w", str(width), "-h", str(height),
             "-f", "png", "-a", "-"],
            input=svg_bytes, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError as exc:
        raise SystemExit(f"could not run rsvg-convert: {exc}") from exc
    if done.returncode != 0:
        detail = done.stderr.decode("utf-8", "replace").strip()
        raise SystemExit(
            f"rsvg-convert failed (exit {done.returncode})"
            + (f": {detail}" if detail else ""))
    if not done.stdout:
        raise SystemExit("rsvg-convert produced no output")
    try:
        from io import BytesIO
        image = Image.open(BytesIO(done.stdout))
        image.load()
    except Exception as exc:  # PIL raises various error types on bad data
        raise SystemExit(f"rsvg-convert output is not a readable PNG: {exc}") from exc
    return image.convert("RGBA")


def _dist2(a, b):
    return (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2


def make_tile(svg_bytes, tint):
    """192x141 transparent tile: dark interior cut out, crest pixels tinted."""
    size = CREST * OVER
    rendered = render_svg(svg_bytes, size, size)
    pixels = rendered.load()
    masked = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out = masked.load()
    for y in range(size):
        for x in range(size):
            r, g, b, a = pixels[x, y]
            if a == 0:
                continue
            d_dark = _dist2((r, g, b), DARK)
            d_crest = min(_dist2((r, g, b), LIGHT), _dist2((r, g, b), CYAN))
            # Smooth mask: exactly the dark colour -> fully transparent,
            # exactly a crest colour -> fully opaque, antialiased edge
            # pixels in between -> proportionally transparent.  Downscaling
            # then turns the hard edge into a clean antialiased one.
            denom = d_dark + d_crest
            # d_dark/denom is 0 on dark pixels and 1 on crest pixels.
            alpha = int(round(a * d_dark / denom)) if denom else a
            if alpha <= 0:
                continue
            out[x, y] = (tint[0], tint[1], tint[2], alpha)
    crest = masked.resize((CREST, CREST), Image.LANCZOS)
    tile = Image.new("RGBA", (TILE_W, TILE_H), (0, 0, 0, 0))
    tile.paste(crest, ((TILE_W - CREST) // 2, (TILE_H - CREST) // 2))
    return tile


def main():
    if not SVG_PATH.is_file():
        raise SystemExit(f"logo SVG not found: {SVG_PATH}")
    svg_bytes = SVG_PATH.read_bytes()

    LOGO_PNG.parent.mkdir(parents=True, exist_ok=True)
    ICON_DIR.mkdir(parents=True, exist_ok=True)

    logo = render_svg(svg_bytes, 256 * OVER, 256 * OVER).resize(
        (256, 256), Image.LANCZOS)
    logo.save(LOGO_PNG, "PNG", optimize=True)
    print(f"{LOGO_PNG.relative_to(ROOT)} 256x256 RGBA")

    for name, tint_hex in (("nactopus", "EDEDFF"),
                           ("nactopus_click", "FFFFFF"),
                           ("nactopus_disable", "6E7482")):
        tile = make_tile(svg_bytes, hex_rgb(tint_hex))
        target = ICON_DIR / name
        tile.save(target, "PNG", optimize=True)
        print(f"{target.relative_to(ROOT)} "
              f"{TILE_W}x{TILE_H} RGBA tint #{tint_hex}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
