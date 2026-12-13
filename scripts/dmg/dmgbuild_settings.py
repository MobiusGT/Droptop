"""dmgbuild settings for packaging Laplace's Box.app into a drag-to-Applications DMG.

Invoke with dmgbuild and optional -D overrides, for example:
    dmgbuild -s scripts/dmg/dmgbuild_settings.py \
        -D app_path="build/Laplace's Box.app" \
        -D app_name="Laplace's Box" \
        -D background_path=build/dmg/background.tiff \
        "Laplace's Box" build/Laplaces-Box-1.0.1-arm64.dmg
"""

from __future__ import annotations

import os

# `defines` is injected by dmgbuild when executing this settings module.
_defines = globals().get("defines", {})

app_name = str(_defines.get("app_name", "Laplace's Box")).strip() or "Laplace's Box"
app_bundle_name = app_name if app_name.endswith(".app") else f"{app_name}.app"
app_path = str(_defines.get("app_path", os.path.join("build", app_bundle_name)))

# Resolve background image from -D background_path or standard generated outputs.
_bg_override = str(_defines.get("background_path", "")).strip()
if _bg_override:
    background = _bg_override
else:
    _default_candidates = (
        os.path.join("build", "dmg", "background.tiff"),
        os.path.join("build", "dmg", "background.png"),
    )
    background = next((p for p in _default_candidates if os.path.exists(p)), None)

# Disk image format and compression (UDZO = zlib-compressed read-only image).
format = "UDZO"
size = None

# DMG contents: bundle Laplace's Box.app alongside an /Applications symlink.
files = [(app_path, app_bundle_name)]
symlinks = {"Applications": "/Applications"}

# Optional volume badge icon when a compiled .icns exists in the app bundle.
_icns_path = os.path.join(app_path, "Contents", "Resources", "AppIcon.icns")
if os.path.isfile(_icns_path):
    badge_icon = _icns_path

# Finder window geometry (matches 640x400 @1x / 1280x800 @2x background canvas).
window_rect = ((200, 120), (640, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
sidebar_width = 180

# Icon view appearance and coordinates aligned to scripts/dmg/generate_background.py.
show_icon_preview = False
include_icon_view_settings = "auto"
include_list_view_settings = "auto"
arrange_by = None
grid_offset = (0, 0)
grid_spacing = 100
scroll_position = (0, 0)
label_pos = "bottom"
text_size = 13
icon_size = 112

icon_locations = {
    app_bundle_name: (176, 190),
    "Applications": (464, 190),
}
