#!/usr/bin/env python3
"""Builds App/AppIcon.png and App/AppIcon.icns from App/AppIcon-source.jpg.

The source is artwork of the icon on a gray backdrop. This cuts the rounded
square out just inside its dark outline, fits it to Apple's macOS icon grid
(an 824 px superellipse on a 1024 px transparent canvas), and adds the usual
soft drop shadow.

Needs Pillow and NumPy (Debian/Ubuntu: apt install python3-pil python3-numpy;
macOS: pip3 install pillow numpy). Run from the repository root:

    python3 scripts/make-icon.py
"""
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

SOURCE = Path("App/AppIcon-source.jpg")
PNG = Path("App/AppIcon.png")
ICNS = Path("App/AppIcon.icns")

# Inner edge of the artwork's dark outline in the 2048 px source, measured
# along the straight sides (the art is slightly irregular, so these sit a few
# pixels inside the outline everywhere).
CROP = (335, 308, 1719, 1732)  # left, top, right, bottom

CANVAS = 1024
SHAPE = 824          # Apple's grid: 824 px shape, 100 px margins
EXPONENT = 5.0       # superellipse |x|^n + |y|^n = 1; matches the art's corners
SUPERSAMPLE = 4      # for a smooth, antialiased mask edge


def superellipse_mask(size: int) -> Image.Image:
    n = size * SUPERSAMPLE
    coords = (np.arange(n) + 0.5) / n * 2 - 1
    x, y = np.meshgrid(coords, coords)
    inside = (np.abs(x) ** EXPONENT + np.abs(y) ** EXPONENT) <= 1
    mask = Image.fromarray((inside * 255).astype(np.uint8), "L")
    return mask.resize((size, size), Image.LANCZOS)


def main() -> None:
    if not SOURCE.exists():
        sys.exit(f"missing {SOURCE}")
    art = Image.open(SOURCE).convert("RGB").crop(CROP).resize((SHAPE, SHAPE), Image.LANCZOS)
    mask = superellipse_mask(SHAPE)

    icon = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    offset = (CANVAS - SHAPE) // 2

    # Drop shadow: the shape's silhouette, blurred, nudged down.
    shadow_alpha = Image.new("L", (CANVAS, CANVAS), 0)
    shadow_alpha.paste(mask, (offset, offset + 10))
    shadow_alpha = shadow_alpha.filter(ImageFilter.GaussianBlur(14)).point(lambda v: int(v * 0.35))
    shadow = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 255))
    shadow.putalpha(shadow_alpha)
    icon = Image.alpha_composite(icon, shadow)

    shape = Image.new("RGBA", (SHAPE, SHAPE))
    shape.paste(art, (0, 0))
    shape.putalpha(mask)
    layer = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    layer.paste(shape, (offset, offset))
    icon = Image.alpha_composite(icon, layer)

    icon.save(PNG, optimize=True)
    # Pillow writes every size macOS uses (16 px up to 1024 px, incl. @2x).
    icon.save(ICNS, format="ICNS")
    print(f"wrote {PNG} and {ICNS}")


if __name__ == "__main__":
    main()
