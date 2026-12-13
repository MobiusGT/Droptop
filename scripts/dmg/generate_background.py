#!/usr/bin/env python3
"""Generate crisp dark-mode macOS DMG background visuals for Laplace's Box.

Produces synchronized @1x (640x400) and @2x (1280x800) PNG background images
with a drag-to-Applications arrow and concise instruction aligned precisely to
the icon coordinates defined in `scripts/dmg/dmgbuild_settings.py`.

When `--tiff` is passed on macOS, also combines the @1x and @2x PNGs into a
multi-representation Retina TIFF via `tiffutil -cathidpicheck`.
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
from pathlib import Path
from typing import Iterable

from PIL import Image, ImageDraw, ImageFilter, ImageFont

# Logical canvas and icon layout geometry (must match dmgbuild_settings.py)
CANVAS_WIDTH = 640
CANVAS_HEIGHT = 400
APP_ICON_POS = (176, 190)
APPLICATIONS_ICON_POS = (464, 190)
ICON_SIZE = 112

# Dark-mode macOS palette (deep slate gradient + crisp neutral/cool highlights)
BG_TOP_RGB = (22, 24, 30)
BG_BOTTOM_RGB = (13, 15, 20)
GLOW_BLUE_RGB = (96, 165, 250)
ARROW_STROKE_RGBA = (226, 232, 240, 224)
ARROW_HALO_RGBA = (96, 165, 250, 56)
TITLE_TEXT_RGBA = (241, 245, 249, 235)
HINT_TEXT_RGBA = (196, 204, 218, 225)
SUBTLE_RULE_RGBA = (255, 255, 255, 18)

MACOS_FONT_CANDIDATES: tuple[str, ...] = (
    "/System/Library/Fonts/SFNS.ttf",
    "/System/Library/Fonts/SFNSDisplay.ttf",
    "/System/Library/Fonts/Supplemental/SF-Pro-Display-Medium.otf",
    "/System/Library/Fonts/HelveticaNeue.ttc",
    "/System/Library/Fonts/Helvetica.ttc",
    "/Library/Fonts/Arial.ttf",
)


def load_font(size_px: int, candidates: Iterable[str] = MACOS_FONT_CANDIDATES) -> ImageFont.ImageFont:
    """Load a clean macOS system font with graceful fallback."""
    for font_path in candidates:
        path = Path(font_path)
        if not path.is_file():
            continue
        try:
            return ImageFont.truetype(str(path), size=size_px)
        except OSError:
            continue

    try:
        return ImageFont.load_default(size=size_px)
    except TypeError:
        return ImageFont.load_default()


def _create_vertical_gradient(width: int, height: int) -> Image.Image:
    """Render a smooth dark-mode vertical slate gradient."""
    base = Image.new("RGBA", (width, height))
    pixels = base.load()
    denom = max(1, height - 1)
    for y in range(height):
        t = y / denom
        # Gentle ease-in-out curve for a subtle studio gradient
        eased = t * t * (3.0 - 2.0 * t)
        r = round(BG_TOP_RGB[0] + (BG_BOTTOM_RGB[0] - BG_TOP_RGB[0]) * eased)
        g = round(BG_TOP_RGB[1] + (BG_BOTTOM_RGB[1] - BG_TOP_RGB[1]) * eased)
        b = round(BG_TOP_RGB[2] + (BG_BOTTOM_RGB[2] - BG_TOP_RGB[2]) * eased)
        row_color = (r, g, b, 255)
        for x in range(width):
            pixels[x, y] = row_color
    return base


def _add_radial_glow(
    canvas: Image.Image,
    center: tuple[float, float],
    radius: float,
    rgb: tuple[int, int, int],
    max_alpha: int,
) -> Image.Image:
    """Composite a soft radial ambient highlight onto the canvas."""
    width, height = canvas.size
    overlay = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)

    cx, cy = center
    steps = 18
    for idx in range(steps, 0, -1):
        frac = idx / steps
        r = radius * frac
        # Smooth cubic falloff
        alpha = int(max_alpha * ((1.0 - frac) ** 2.2) / (steps / 5.5))
        if alpha <= 0:
            continue
        bbox = (cx - r, cy - r, cx + r, cy + r)
        draw.ellipse(bbox, fill=(rgb[0], rgb[1], rgb[2], min(255, alpha)))

    overlay = overlay.filter(ImageFilter.GaussianBlur(radius=max(1.0, radius * 0.18)))
    return Image.alpha_composite(canvas, overlay)


def _draw_drag_arrow(canvas: Image.Image, scale: int) -> Image.Image:
    """Draw a clean, anti-aliased horizontal drag-to-Applications arrow."""
    width, height = canvas.size
    cx = (APP_ICON_POS[0] + APPLICATIONS_ICON_POS[0]) / 2.0 * scale
    cy = APP_ICON_POS[1] * scale

    # Arrow sits centered in the 176pt clear gap between the two 112pt icons
    half_len = 36.0 * scale
    x_start = cx - half_len
    x_end = cx + half_len
    head_len = 14.0 * scale
    head_half_h = 12.5 * scale
    stroke_w = max(2, round(3.0 * scale))

    # Subtle ambient glow directly beneath the arrow
    halo = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    halo_draw = ImageDraw.Draw(halo)
    halo_draw.line([(x_start, cy), (x_end, cy)], fill=ARROW_HALO_RGBA, width=stroke_w * 4)
    halo = halo.filter(ImageFilter.GaussianBlur(radius=6.0 * scale))
    canvas = Image.alpha_composite(canvas, halo)

    # Crisp vector-style arrow layer
    arrow_layer = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    draw = ImageDraw.Draw(arrow_layer)

    # Shaft (stopping slightly before tip for a clean mitered chevron join)
    shaft_end = x_end - (stroke_w * 0.4)
    draw.line([(x_start, cy), (shaft_end, cy)], fill=ARROW_STROKE_RGBA, width=stroke_w)

    # Rounded start cap
    cap_r = stroke_w / 2.0
    draw.ellipse(
        (x_start - cap_r, cy - cap_r, x_start + cap_r, cy + cap_r),
        fill=ARROW_STROKE_RGBA,
    )

    # Chevron arrowhead lines with rounded joins
    upper_pt = (x_end - head_len, cy - head_half_h)
    lower_pt = (x_end - head_len, cy + head_half_h)
    tip_pt = (x_end, cy)

    draw.line([upper_pt, tip_pt], fill=ARROW_STROKE_RGBA, width=stroke_w)
    draw.line([lower_pt, tip_pt], fill=ARROW_STROKE_RGBA, width=stroke_w)
    for pt in (upper_pt, lower_pt, tip_pt):
        draw.ellipse(
            (pt[0] - cap_r, pt[1] - cap_r, pt[0] + cap_r, pt[1] + cap_r),
            fill=ARROW_STROKE_RGBA,
        )

    # Three subtle trailing motion dots behind the shaft for directional affordance
    dot_r = 1.6 * scale
    for offset_idx, alpha_scale in enumerate((0.45, 0.28, 0.14), start=1):
        dot_x = x_start - (10.0 * scale * offset_idx)
        dot_alpha = int(ARROW_STROKE_RGBA[3] * alpha_scale)
        dot_color = (*ARROW_STROKE_RGBA[:3], dot_alpha)
        draw.ellipse(
            (dot_x - dot_r, cy - dot_r, dot_x + dot_r, cy + dot_r),
            fill=dot_color,
        )

    return Image.alpha_composite(canvas, arrow_layer)


def _draw_centered_text(
    draw: ImageDraw.ImageDraw,
    text: str,
    center_x: float,
    center_y: float,
    font: ImageFont.ImageFont,
    fill: tuple[int, int, int, int],
) -> None:
    """Draw text visually centered at (center_x, center_y)."""
    left, top, right, bottom = draw.textbbox((0, 0), text, font=font)
    text_w = right - left
    text_h = bottom - top
    draw.text(
        (center_x - text_w / 2.0 - left, center_y - text_h / 2.0 - top),
        text,
        font=font,
        fill=fill,
    )


def render_background_2x(app_name: str = "Laplace's Box") -> Image.Image:
    """Render the full-resolution @2x (1280x800) dark-mode DMG background."""
    scale = 2
    width = CANVAS_WIDTH * scale
    height = CANVAS_HEIGHT * scale

    canvas = _create_vertical_gradient(width, height)

    # Soft studio lighting behind the icon corridor and upper header
    canvas = _add_radial_glow(
        canvas,
        center=(width * 0.5, height * 0.16),
        radius=260.0 * scale,
        rgb=GLOW_BLUE_RGB,
        max_alpha=34,
    )
    canvas = _add_radial_glow(
        canvas,
        center=(APP_ICON_POS[0] * scale, APP_ICON_POS[1] * scale),
        radius=105.0 * scale,
        rgb=GLOW_BLUE_RGB,
        max_alpha=24,
    )
    canvas = _add_radial_glow(
        canvas,
        center=(APPLICATIONS_ICON_POS[0] * scale, APPLICATIONS_ICON_POS[1] * scale),
        radius=105.0 * scale,
        rgb=(148, 163, 184),
        max_alpha=18,
    )

    # Subtle frosted pill backdrop spanning the two drop targets for visual grounding
    card_layer = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    card_draw = ImageDraw.Draw(card_layer)
    card_margin_x = 64 * scale
    card_top = 92 * scale
    card_bottom = 292 * scale
    card_radius = 22 * scale
    card_draw.rounded_rectangle(
        (card_margin_x, card_top, width - card_margin_x, card_bottom),
        radius=card_radius,
        fill=(255, 255, 255, 9),
        outline=SUBTLE_RULE_RGBA,
        width=max(1, round(1.0 * scale)),
    )
    canvas = Image.alpha_composite(canvas, card_layer)

    # Center arrow aligned vertically with the app and Applications icons
    canvas = _draw_drag_arrow(canvas, scale=scale)

    # Typography layer
    text_layer = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    text_draw = ImageDraw.Draw(text_layer)

    title_font = load_font(size_px=round(18 * scale))
    hint_font = load_font(size_px=round(14 * scale))

    _draw_centered_text(
        text_draw,
        text=app_name,
        center_x=width / 2.0,
        center_y=48.0 * scale,
        font=title_font,
        fill=TITLE_TEXT_RGBA,
    )

    instruction = f"Drag {app_name} to Applications"
    _draw_centered_text(
        text_draw,
        text=instruction,
        center_x=width / 2.0,
        center_y=342.0 * scale,
        font=hint_font,
        fill=HINT_TEXT_RGBA,
    )

    canvas = Image.alpha_composite(canvas, text_layer)
    return canvas.convert("RGB")


def build_retina_tiff(path_1x: Path, path_2x: Path, tiff_path: Path) -> bool:
    """Combine @1x and @2x PNGs into a Retina multi-page TIFF using macOS tiffutil."""
    tiffutil = shutil.which("tiffutil")
    if not tiffutil:
        return False

    tiff_path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [tiffutil, "-cathidpicheck", str(path_1x), str(path_2x), "-out", str(tiff_path)],
        check=True,
    )
    return True


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Generate @1x (640x400) and @2x (1280x800) DMG background images for Laplace's Box."
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("build/dmg"),
        help="Directory where background.png and background@2x.png will be written (default: build/dmg).",
    )
    parser.add_argument(
        "--app-name",
        default="Laplace's Box",
        help="Application display name used in the header and drag instruction (default: Laplace's Box).",
    )
    parser.add_argument(
        "--tiff",
        action="store_true",
        help="Also generate a combined Retina background.tiff via macOS tiffutil when available.",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    output_dir: Path = args.output_dir
    output_dir.mkdir(parents=True, exist_ok=True)

    path_1x = output_dir / "background.png"
    path_2x = output_dir / "background@2x.png"

    image_2x = render_background_2x(app_name=args.app_name)
    image_2x.save(path_2x, format="PNG", optimize=True)

    resample = getattr(Image, "Resampling", Image).LANCZOS
    image_1x = image_2x.resize((CANVAS_WIDTH, CANVAS_HEIGHT), resample=resample)
    image_1x.save(path_1x, format="PNG", optimize=True)

    print(f"Generated {path_1x} ({CANVAS_WIDTH}x{CANVAS_HEIGHT})")
    print(f"Generated {path_2x} ({CANVAS_WIDTH * 2}x{CANVAS_HEIGHT * 2})")

    if args.tiff:
        tiff_path = output_dir / "background.tiff"
        if build_retina_tiff(path_1x, path_2x, tiff_path):
            print(f"Generated Retina TIFF {tiff_path}")
        else:
            print("Warning: tiffutil not found; skipping Retina TIFF generation.")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
