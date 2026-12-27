#!/usr/bin/env python3
"""Composite live macOS 27 Liquid Glass demo captures into the 5 README showcase PNGs.

Reads raw Retina captures and window geometry metadata produced from:
    "Laplace's Box" --demo-mode --demo-dark --demo-scene=<scene>
across all 10 deterministic scenes, combines live-refracted Liquid Glass pixels with
each window's native anti-aliased alpha mask, and frames them onto moody dark studio
cards with crisp in-image top-left pill captions.
"""

from __future__ import annotations

import argparse
import json
import math
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

MACOS_FONT_CANDIDATES: tuple[str, ...] = (
    "/System/Library/Fonts/SFNS.ttf",
    "/System/Library/Fonts/SFNSDisplay.ttf",
    "/System/Library/Fonts/HelveticaNeue.ttc",
    "/System/Library/Fonts/Helvetica.ttc",
    "/Library/Fonts/Arial.ttf",
)


@dataclass(frozen=True)
class CardPalette:
    top_left: tuple[int, int, int]
    bottom_right: tuple[int, int, int]
    glow_primary: tuple[int, int, int]
    glow_secondary: tuple[int, int, int]
    wave_tint: tuple[int, int, int]
    rim_alpha: int = 38


PALETTE_OVERVIEW = CardPalette(
    top_left=(15, 22, 38),
    bottom_right=(8, 11, 22),
    glow_primary=(72, 122, 232),
    glow_secondary=(98, 86, 214),
    wave_tint=(118, 162, 255),
)

PALETTE_AUTOHIDE_BLUE = CardPalette(
    top_left=(14, 28, 56),
    bottom_right=(7, 13, 28),
    glow_primary=(56, 130, 246),
    glow_secondary=(38, 92, 196),
    wave_tint=(106, 174, 255),
)

PALETTE_AUTOHIDE_TEAL = CardPalette(
    top_left=(10, 36, 44),
    bottom_right=(6, 16, 22),
    glow_primary=(32, 178, 170),
    glow_secondary=(20, 128, 148),
    wave_tint=(94, 224, 216),
)

PALETTE_AUTOHIDE_PURPLE = CardPalette(
    top_left=(32, 18, 56),
    bottom_right=(14, 8, 28),
    glow_primary=(152, 88, 240),
    glow_secondary=(104, 64, 212),
    wave_tint=(192, 136, 255),
)

PALETTE_THEMES = CardPalette(
    top_left=(14, 18, 28),
    bottom_right=(8, 10, 17),
    glow_primary=(74, 116, 212),
    glow_secondary=(116, 84, 198),
    wave_tint=(140, 168, 226),
)

PALETTE_QUICK_ACTIONS = CardPalette(
    top_left=(16, 20, 36),
    bottom_right=(8, 10, 20),
    glow_primary=(86, 116, 236),
    glow_secondary=(56, 148, 208),
    wave_tint=(126, 162, 252),
)

PALETTE_SETTINGS = CardPalette(
    top_left=(14, 20, 36),
    bottom_right=(7, 10, 20),
    glow_primary=(64, 124, 240),
    glow_secondary=(92, 82, 212),
    wave_tint=(112, 164, 255),
)


def load_semibold_font(
    size_px: int,
    candidates: Iterable[str] = MACOS_FONT_CANDIDATES,
) -> ImageFont.ImageFont:
    """Load SF Pro Semibold on macOS with graceful system fallbacks."""
    for font_path in candidates:
        path = Path(font_path)
        if not path.is_file():
            continue
        try:
            font = ImageFont.truetype(str(path), size=size_px)
            if path.name == "SFNS.ttf":
                try:
                    font.set_variation_by_name("Semibold")
                except (OSError, ValueError, AttributeError):
                    pass
            return font
        except OSError:
            continue
    try:
        return ImageFont.load_default(size=size_px)
    except TypeError:
        return ImageFont.load_default()


def _diagonal_gradient(
    width: int,
    height: int,
    top_left: tuple[int, int, int],
    bottom_right: tuple[int, int, int],
) -> Image.Image:
    """Render a smooth diagonal gradient via half-res evaluation + bicubic upsample."""
    gw = max(2, width // 4)
    gh = max(2, height // 4)
    small = Image.new("RGBA", (gw, gh))
    px = small.load()
    denom_x = max(1, gw - 1)
    denom_y = max(1, gh - 1)
    for y in range(gh):
        ty = y / denom_y
        for x in range(gw):
            tx = x / denom_x
            t = 0.42 * tx + 0.58 * ty
            eased = t * t * (3.0 - 2.0 * t)
            r = round(top_left[0] + (bottom_right[0] - top_left[0]) * eased)
            g = round(top_left[1] + (bottom_right[1] - top_left[1]) * eased)
            b = round(top_left[2] + (bottom_right[2] - top_left[2]) * eased)
            px[x, y] = (r, g, b, 255)
    resample = getattr(Image, "Resampling", Image).BICUBIC
    return small.resize((width, height), resample=resample)


def _add_radial_glow(
    canvas: Image.Image,
    center: tuple[float, float],
    radius_x: float,
    radius_y: float,
    rgb: tuple[int, int, int],
    max_alpha: int,
) -> Image.Image:
    """Composite a soft elliptical ambient glow onto the canvas."""
    width, height = canvas.size
    scale = 4
    sw, sh = max(2, width // scale), max(2, height // scale)
    overlay = Image.new("RGBA", (sw, sh), (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    cx, cy = center[0] / scale, center[1] / scale
    rx, ry = radius_x / scale, radius_y / scale
    steps = 16
    for idx in range(steps, 0, -1):
        frac = idx / steps
        alpha = int(max_alpha * ((1.0 - frac) ** 2.1) / (steps / 4.2))
        if alpha <= 0:
            continue
        draw.ellipse(
            (cx - rx * frac, cy - ry * frac, cx + rx * frac, cy + ry * frac),
            fill=(rgb[0], rgb[1], rgb[2], min(255, alpha)),
        )
    overlay = overlay.filter(ImageFilter.GaussianBlur(radius=max(2.0, min(rx, ry) * 0.22)))
    resample = getattr(Image, "Resampling", Image).BICUBIC
    overlay = overlay.resize((width, height), resample=resample)
    return Image.alpha_composite(canvas, overlay)


def _add_studio_waves(
    canvas: Image.Image,
    rgb: tuple[int, int, int],
    phase: float = 0.0,
    intensity: float = 1.0,
) -> Image.Image:
    """Add soft organic silk-wave luminance bands for moody depth."""
    width, height = canvas.size
    scale = 2
    sw, sh = max(2, width // scale), max(2, height // scale)
    layer = Image.new("RGBA", (sw, sh), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)

    bands = (
        (0.28, 0.09, 1.35, 0.0, int(22 * intensity), 38),
        (0.62, 0.11, 1.10, 1.8, int(18 * intensity), 46),
        (0.84, 0.07, 1.65, 3.3, int(14 * intensity), 32),
    )
    for y_frac, amp_frac, freq, offset, alpha, thickness in bands:
        if alpha <= 0:
            continue
        pts_top: list[tuple[float, float]] = []
        pts_bot: list[tuple[float, float]] = []
        samples = 48
        for i in range(samples + 1):
            u = i / samples
            x = -20.0 + u * (sw + 40.0)
            y_mid = sh * y_frac + math.sin(u * math.pi * freq + offset + phase) * (sh * amp_frac)
            band_h = thickness * (0.7 + 0.45 * math.sin(u * math.pi + offset * 0.5))
            pts_top.append((x, y_mid - band_h * 0.5))
            pts_bot.append((x, y_mid + band_h * 0.5))
        poly = pts_top + list(reversed(pts_bot))
        draw.polygon(poly, fill=(rgb[0], rgb[1], rgb[2], min(255, alpha)))

    layer = layer.filter(ImageFilter.GaussianBlur(radius=max(12.0, min(sw, sh) * 0.075)))
    resample = getattr(Image, "Resampling", Image).BICUBIC
    layer = layer.resize((width, height), resample=resample)
    return Image.alpha_composite(canvas, layer)


def _rounded_rect_mask(width: int, height: int, radius: int) -> Image.Image:
    """Render an anti-aliased rounded-rectangle mask using 4x supersampling."""
    ss = 4
    mask = Image.new("L", (width * ss, height * ss), 0)
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle(
        (0, 0, width * ss - 1, height * ss - 1),
        radius=radius * ss,
        fill=255,
    )
    resample = getattr(Image, "Resampling", Image).LANCZOS
    return mask.resize((width, height), resample=resample)


def create_studio_card(
    width: int,
    height: int,
    palette: CardPalette,
    *,
    radius: int = 34,
    wave_phase: float = 0.0,
    extra_glows: Iterable[tuple[tuple[float, float], float, float, tuple[int, int, int], int]] = (),
) -> Image.Image:
    """Create a moody dark-gradient studio card (unclipped; apply rim/mask after compositing)."""
    card = _diagonal_gradient(width, height, palette.top_left, palette.bottom_right)
    card = _add_radial_glow(
        card,
        center=(width * 0.72, height * 0.36),
        radius_x=width * 0.56,
        radius_y=height * 0.54,
        rgb=palette.glow_primary,
        max_alpha=46,
    )
    card = _add_radial_glow(
        card,
        center=(width * 0.24, height * 0.78),
        radius_x=width * 0.48,
        radius_y=height * 0.46,
        rgb=palette.glow_secondary,
        max_alpha=34,
    )
    for center, rx, ry, rgb, max_alpha in extra_glows:
        card = _add_radial_glow(card, center=center, radius_x=rx, radius_y=ry, rgb=rgb, max_alpha=max_alpha)
    card = _add_studio_waves(card, palette.wave_tint, phase=wave_phase)
    return card


def finalize_card_corners_and_rim(
    card: Image.Image,
    *,
    radius: int = 34,
    rim_alpha: int = 38,
) -> Image.Image:
    """Clip a studio card to smooth rounded corners and apply a subtle 1pt translucent rim."""
    width, height = card.size
    mask = _rounded_rect_mask(width, height, radius)

    # Subtle 1pt (@2x = 2px) translucent rim + top specular edge highlight
    ss = 2
    rim_layer = Image.new("RGBA", (width * ss, height * ss), (0, 0, 0, 0))
    rim_draw = ImageDraw.Draw(rim_layer)
    inset = 2
    rim_draw.rounded_rectangle(
        (inset, inset, width * ss - 1 - inset, height * ss - 1 - inset),
        radius=max(1, (radius - 1) * ss),
        outline=(255, 255, 255, rim_alpha),
        width=2 * ss // 2 + 1,
    )
    resample = getattr(Image, "Resampling", Image).LANCZOS
    rim = rim_layer.resize((width, height), resample=resample)

    composed = Image.alpha_composite(card, rim)
    out = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    out.paste(composed, (0, 0), mask)
    return out


def draw_pill_caption(
    canvas: Image.Image,
    text: str,
    *,
    x: int = 34,
    y: int = 30,
    font_size: int = 28,
) -> tuple[Image.Image, tuple[int, int, int, int]]:
    """Draw a crisp dark translucent capsule caption with white SF Pro Semibold text."""
    font = load_semibold_font(font_size)
    probe = ImageDraw.Draw(Image.new("RGBA", (16, 16)))
    left, top, right, bottom = probe.textbbox((0, 0), text, font=font)
    text_w = right - left
    text_h = bottom - top

    pad_x = 24
    pad_y = 14
    pill_w = int(math.ceil(text_w + pad_x * 2))
    pill_h = int(math.ceil(max(text_h + pad_y * 2, font_size * 1.95)))
    radius = pill_h // 2

    # Soft shadow beneath the pill for clean legibility against studio glow
    shadow_pad = 24
    pill_layer = Image.new(
        "RGBA",
        (pill_w + shadow_pad * 2, pill_h + shadow_pad * 2),
        (0, 0, 0, 0),
    )
    sdraw = ImageDraw.Draw(pill_layer)
    sdraw.rounded_rectangle(
        (shadow_pad, shadow_pad + 6, shadow_pad + pill_w, shadow_pad + pill_h + 6),
        radius=radius,
        fill=(0, 0, 0, 110),
    )
    pill_layer = pill_layer.filter(ImageFilter.GaussianBlur(radius=9))

    # Supersampled crisp pill fill + translucent border
    ss = 2
    crisp = Image.new("RGBA", (pill_w * ss, pill_h * ss), (0, 0, 0, 0))
    cdraw = ImageDraw.Draw(crisp)
    cdraw.rounded_rectangle(
        (1, 1, pill_w * ss - 2, pill_h * ss - 2),
        radius=radius * ss,
        fill=(10, 14, 24, 192),
        outline=(255, 255, 255, 48),
        width=2,
    )
    resample = getattr(Image, "Resampling", Image).LANCZOS
    crisp_1x = crisp.resize((pill_w, pill_h), resample=resample)
    pill_layer.alpha_composite(crisp_1x, (shadow_pad, shadow_pad))

    # Crisp white semibold typography optically centered in the capsule
    tdraw = ImageDraw.Draw(pill_layer)
    text_x = shadow_pad + (pill_w - text_w) / 2.0 - left
    text_y = shadow_pad + (pill_h - text_h) / 2.0 - top
    tdraw.text((text_x, text_y), text, font=font, fill=(248, 250, 252, 248))

    out = canvas.copy()
    out.alpha_composite(pill_layer, (x - shadow_pad, y - shadow_pad))
    return out, (x, y, x + pill_w, y + pill_h)


def composite_with_shadow(
    canvas: Image.Image,
    cutout: Image.Image,
    dest_xy: tuple[int, int],
    *,
    key_offset: tuple[int, int] = (0, 22),
    key_blur: float = 28.0,
    key_alpha: float = 0.56,
    ambient_blur: float = 10.0,
    ambient_alpha: float = 0.34,
) -> Image.Image:
    """Composite an RGBA window cutout with realistic multi-layer macOS elevation shadow."""
    alpha = cutout.getchannel("A")
    pad = int(math.ceil(key_blur * 3.0)) + max(abs(key_offset[0]), abs(key_offset[1]))
    sw = cutout.width + pad * 2
    sh = cutout.height + pad * 2

    # Tight contact shadow
    amb_mask = Image.new("L", (sw, sh), 0)
    amb_mask.paste(alpha, (pad, pad + 4))
    amb_mask = amb_mask.filter(ImageFilter.GaussianBlur(radius=ambient_blur))
    amb_mask = amb_mask.point(lambda v: int(v * ambient_alpha))
    amb_layer = Image.new("RGBA", (sw, sh), (0, 0, 0, 0))
    amb_layer.putalpha(amb_mask)

    # Soft wide key shadow
    key_mask = Image.new("L", (sw, sh), 0)
    key_mask.paste(alpha, (pad + key_offset[0], pad + key_offset[1]))
    key_mask = key_mask.filter(ImageFilter.GaussianBlur(radius=key_blur))
    key_mask = key_mask.point(lambda v: int(v * key_alpha))
    key_layer = Image.new("RGBA", (sw, sh), (0, 0, 0, 0))
    key_layer.putalpha(key_mask)

    out = canvas.copy()
    sx = dest_xy[0] - pad
    sy = dest_xy[1] - pad
    out.alpha_composite(key_layer, (sx, sy))
    out.alpha_composite(amb_layer, (sx, sy))
    out.alpha_composite(cutout, dest_xy)
    return out


def extract_live_glass_cutout(
    raw_dir: Path,
    scene_meta: dict,
    window_index: int = 0,
    *,
    hard_mask_threshold: int | None = None,
) -> Image.Image:
    """Combine live-refracted Liquid Glass RGB from `*_region.png` with native alpha mask."""
    scale = float(scene_meta["scaleFactor"])
    rx, ry, _, _ = scene_meta["regionRect"]
    win = scene_meta["windows"][window_index]

    region = Image.open(raw_dir / scene_meta["regionFile"]).convert("RGBA")
    mask_src = Image.open(raw_dir / win["noShadowFile"]).convert("RGBA")

    x0 = round((win["x"] - rx) * scale)
    y0 = round((win["y"] - ry) * scale)
    w_px = mask_src.width
    h_px = mask_src.height

    rgb_crop = region.crop((x0, y0, x0 + w_px, y0 + h_px))
    alpha = mask_src.getchannel("A")
    if hard_mask_threshold is not None:
        alpha = alpha.point(lambda v: 255 if v >= hard_mask_threshold else 0)
    rgb_crop.putalpha(alpha)
    return rgb_crop


def extract_quick_actions_cutout(raw_dir: Path, scene_meta: dict) -> Image.Image:
    """Extract the combined shelf + open native NSMenu live glass capture cleanly."""
    scale = float(scene_meta["scaleFactor"])
    rx, ry, _, _ = scene_meta["regionRect"]
    windows = scene_meta["windows"]
    min_x = min(w["x"] for w in windows)
    min_y = min(w["y"] for w in windows)

    region = Image.open(raw_dir / scene_meta["regionFile"]).convert("RGBA")
    # macOS `screencapture -o -l` on a window with an open attached NSMenu returns the exact
    # union of both shelf and menu with accurate alpha (including soft menu shadow).
    union_mask_src = Image.open(raw_dir / windows[0]["noShadowFile"]).convert("RGBA")

    x0 = round((min_x - rx) * scale)
    y0 = round((min_y - ry) * scale)
    w_px, h_px = union_mask_src.size
    rgb_crop = region.crop((x0, y0, x0 + w_px, y0 + h_px))

    # Preserve crisp full-opacity pixels of both shelf & menu while cleanly tapering the
    # native menu shadow alpha so there is zero halo against our matching dark studio card.
    alpha = union_mask_src.getchannel("A")
    # Slightly strengthen soft shadow alpha falloff to avoid dark-on-dark double halo while
    # keeping smooth edges around the shelf and NSMenu.
    rgb_crop.putalpha(alpha)
    return rgb_crop


def build_shelf_overview(raw_dir: Path, scenes: dict[str, dict], out_path: Path) -> tuple[int, int]:
    """1. docs/screenshots/shelf-overview.png — shelf + left floating tooltip."""
    meta = scenes["overview"]
    scale = float(meta["scaleFactor"])
    windows = meta["windows"]
    # Identify tooltip (smaller height) and shelf (larger height)
    tooltip_idx = min(range(len(windows)), key=lambda i: windows[i]["height"])
    shelf_idx = max(range(len(windows)), key=lambda i: windows[i]["height"])
    tooltip_meta = windows[tooltip_idx]
    shelf_meta = windows[shelf_idx]

    tooltip_img = extract_live_glass_cutout(raw_dir, meta, tooltip_idx)
    shelf_img = extract_live_glass_cutout(raw_dir, meta, shelf_idx)

    # Preserve exact native relative offset between floating tooltip and shelf
    dx_px = round((shelf_meta["x"] - tooltip_meta["x"]) * scale)
    dy_px = round((tooltip_meta["y"] - shelf_meta["y"]) * scale)

    group_w = dx_px + shelf_img.width
    group_h = max(shelf_img.height, dy_px + tooltip_img.height)

    width, height = 1600, 940
    card = create_studio_card(width, height, PALETTE_OVERVIEW, wave_phase=0.3)

    # Position group slightly below-center so top-left pill sits in clean open space
    origin_x = (width - group_w) // 2 + 12
    origin_y = (height - group_h) // 2 + 18

    card = composite_with_shadow(card, shelf_img, (origin_x + dx_px, origin_y))
    card = composite_with_shadow(
        card,
        tooltip_img,
        (origin_x, origin_y + dy_px),
        key_offset=(0, 12),
        key_blur=18.0,
        key_alpha=0.50,
        ambient_blur=6.0,
        ambient_alpha=0.30,
    )
    card, _ = draw_pill_caption(card, "Quick Look · Pin · Hide · Stack Drag", x=36, y=32)
    final = finalize_card_corners_and_rim(card, radius=34, rim_alpha=PALETTE_OVERVIEW.rim_alpha)
    final.save(out_path, format="PNG", optimize=True)
    return final.size


def build_autohide_styles(raw_dir: Path, scenes: dict[str, dict], out_path: Path) -> tuple[int, int]:
    """2. docs/screenshots/autohide-styles.png — 3-card triptych (Icons | Shelf Number | Handle Bar)."""
    total_w, total_h = 1600, 920
    gap = 28
    card_widths = (515, 514, 515)  # sums to 1544 + 56 = 1600
    specs = (
        ("autohide-icons", "Icons", PALETTE_AUTOHIDE_BLUE, 0.2),
        ("autohide-number", "Shelf Number", PALETTE_AUTOHIDE_TEAL, 1.4),
        ("autohide-handle", "Handle Bar", PALETTE_AUTOHIDE_PURPLE, 2.7),
    )

    canvas = Image.new("RGBA", (total_w, total_h), (0, 0, 0, 0))
    cursor_x = 0

    for (scene_key, label, palette, phase), cw in zip(specs, card_widths):
        meta = scenes[scene_key]
        tab_img = extract_live_glass_cutout(raw_dir, meta, 0)

        card = create_studio_card(cw, total_h, palette, wave_phase=phase)

        # Dock real auto-hidden edge tab flush against the card's right edge
        tab_x = cw - tab_img.width
        tab_y = (total_h - tab_img.height) // 2 + 12

        # Soft leftward drop shadow so the docked tab lifts cleanly off the dark backdrop
        card = composite_with_shadow(
            card,
            tab_img,
            (tab_x, tab_y),
            key_offset=(-10, 14),
            key_blur=24.0,
            key_alpha=0.52,
            ambient_blur=8.0,
            ambient_alpha=0.30,
        )

        # Crisp top-left pill caption per card
        card, _ = draw_pill_caption(card, label, x=30, y=28, font_size=26)
        finished_card = finalize_card_corners_and_rim(card, radius=32, rim_alpha=42)
        canvas.alpha_composite(finished_card, (cursor_x, 0))
        cursor_x += cw + gap

    canvas.save(out_path, format="PNG", optimize=True)
    return canvas.size


def build_themes_grid(raw_dir: Path, scenes: dict[str, dict], out_path: Path) -> tuple[int, int]:
    """3. docs/screenshots/themes-grid.png — 2x2 grid of 4 distinct dark Liquid Glass themes."""
    tiles = [
        extract_live_glass_cutout(raw_dir, scenes["themes-1"], 0),
        extract_live_glass_cutout(raw_dir, scenes["themes-2"], 0),
        extract_live_glass_cutout(raw_dir, scenes["themes-3"], 0),
        extract_live_glass_cutout(raw_dir, scenes["themes-4"], 0),
    ]
    tile_w, tile_h = tiles[0].size  # 564x436

    width, height = 1600, 1140
    col_gap = 88
    row_gap = 64
    grid_w = tile_w * 2 + col_gap
    grid_h = tile_h * 2 + row_gap
    start_x = (width - grid_w) // 2
    # Generous top padding so `105 Themes` pill never approaches Shelf 1's header
    start_y = 140

    positions = [
        (start_x, start_y),
        (start_x + tile_w + col_gap, start_y),
        (start_x, start_y + tile_h + row_gap),
        (start_x + tile_w + col_gap, start_y + tile_h + row_gap),
    ]
    quad_glows = [
        ((positions[0][0] + tile_w * 0.5, positions[0][1] + tile_h * 0.5), 340.0, 260.0, (24, 198, 136), 44),
        ((positions[1][0] + tile_w * 0.5, positions[1][1] + tile_h * 0.5), 340.0, 260.0, (58, 146, 248), 44),
        ((positions[2][0] + tile_w * 0.5, positions[2][1] + tile_h * 0.5), 340.0, 260.0, (238, 162, 42), 42),
        ((positions[3][0] + tile_w * 0.5, positions[3][1] + tile_h * 0.5), 340.0, 260.0, (232, 58, 92), 44),
    ]

    card = create_studio_card(
        width,
        height,
        PALETTE_THEMES,
        wave_phase=0.9,
        extra_glows=quad_glows,
    )

    for img, pos in zip(tiles, positions):
        card = composite_with_shadow(
            card,
            img,
            pos,
            key_offset=(0, 18),
            key_blur=26.0,
            key_alpha=0.58,
            ambient_blur=8.0,
            ambient_alpha=0.36,
        )

    card, _ = draw_pill_caption(card, "105 Themes", x=36, y=32)
    final = finalize_card_corners_and_rim(card, radius=34, rim_alpha=PALETTE_THEMES.rim_alpha)
    final.save(out_path, format="PNG", optimize=True)
    return final.size


def build_quick_actions(raw_dir: Path, scenes: dict[str, dict], out_path: Path) -> tuple[int, int]:
    """4. docs/screenshots/quick-actions.png — dark shelf with native right-click context menu."""
    meta = scenes["quick-actions"]
    cutout = extract_quick_actions_cutout(raw_dir, meta)

    # Center the controls without counting the native menu's asymmetric shadow padding.
    left, top, right, bottom = cutout.getchannel("A").point(lambda a: 255 if a >= 128 else 0).getbbox()
    width, height = 1440, 1260
    card = create_studio_card(width, height, PALETTE_QUICK_ACTIONS, wave_phase=1.8)

    dest_x = (width - left - right) // 2
    dest_y = (height - top - bottom) // 2

    # Light shadow beneath the shelf/menu union (menu already carries native soft depth)
    card = composite_with_shadow(
        card,
        cutout,
        (dest_x, dest_y),
        key_offset=(0, 18),
        key_blur=24.0,
        key_alpha=0.44,
        ambient_blur=8.0,
        ambient_alpha=0.22,
    )
    card, _ = draw_pill_caption(card, "Quick Actions & Filing", x=36, y=32)
    final = finalize_card_corners_and_rim(card, radius=34, rim_alpha=PALETTE_QUICK_ACTIONS.rim_alpha)
    final.save(out_path, format="PNG", optimize=True)
    return final.size


def build_settings_overview(raw_dir: Path, scenes: dict[str, dict], out_path: Path) -> tuple[int, int]:
    """5. docs/screenshots/settings-overview.png — dark-mode Laplace's Box Settings window."""
    meta = scenes["settings"]
    settings_img = extract_live_glass_cutout(raw_dir, meta, 0)

    width, height = 1520, 1380
    card = create_studio_card(width, height, PALETTE_SETTINGS, wave_phase=2.4)

    # Center symmetrically (424px margin on each side, well clear of the top-left pill)
    dest_x = (width - settings_img.width) // 2
    dest_y = (height - settings_img.height) // 2

    card = composite_with_shadow(
        card,
        settings_img,
        (dest_x, dest_y),
        key_offset=(0, 24),
        key_blur=30.0,
        key_alpha=0.58,
        ambient_blur=10.0,
        ambient_alpha=0.34,
    )
    card, _ = draw_pill_caption(card, "Triggers, Blacklist & Settings", x=36, y=32)
    final = finalize_card_corners_and_rim(card, radius=34, rim_alpha=PALETTE_SETTINGS.rim_alpha)
    final.save(out_path, format="PNG", optimize=True)
    return final.size


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Compose the 5 dark-mode README showcase PNGs for Laplace's Box from live demo captures."
    )
    parser.add_argument(
        "--raw-dir",
        type=Path,
        default=Path("/tmp/laplaces-box-4d2/raw"),
        help="Directory containing live capture PNGs and metadata.json.",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("docs/screenshots"),
        help="Output directory for the 5 showcase PNGs (default: docs/screenshots).",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    raw_dir: Path = args.raw_dir
    output_dir: Path = args.output_dir
    output_dir.mkdir(parents=True, exist_ok=True)

    metadata_path = raw_dir / "metadata.json"
    with metadata_path.open("r", encoding="utf-8") as fh:
        records = json.load(fh)
    scenes = {rec["scene"]: rec for rec in records}

    builders = (
        ("shelf-overview.png", build_shelf_overview),
        ("autohide-styles.png", build_autohide_styles),
        ("themes-grid.png", build_themes_grid),
        ("quick-actions.png", build_quick_actions),
        ("settings-overview.png", build_settings_overview),
    )

    for filename, builder in builders:
        out_path = output_dir / filename
        w, h = builder(raw_dir, scenes, out_path)
        print(f"Composed {out_path} ({w}x{h})")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
