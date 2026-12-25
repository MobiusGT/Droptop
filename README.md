<p align="center"><img src="docs/screenshots/app-icon-256.png" width="256" height="256" alt="Laplace's Box icon"></p>
<h1 align="center">Laplace's Box</h1>

<p align="center">
  Native floating drag-and-drop edge shelves for macOS.<br>
  <strong>macOS 27.0+ · Apple Silicon only</strong>
</p>

## Features

- **Screen-Edge & Multi-Display Triggering** — Drag files, folders, images, URLs, or text to any screen edge, including shared multi-display edges with dwell detection.
- **macOS 27 Liquid Glass & 105 Themes** — Native Liquid Glass shelf chrome with 105 built-in themes and adaptive visual polish.
- **Spaces & Full-Screen Support** — Non-activating floating shelves follow you across Spaces and full-screen apps without stealing focus.
- **Stack Drag-Out & Option-Drag Copy** — Drag single items, selections, or whole stacks back out, and hold `⌥` (Option) to copy instead of move.
- **Spacebar Quick Look** — Press `Space` on any shelf item for instant native Quick Look previews.
- **Per-Shelf Pin & Auto-Close** — Pin shelves to keep them open or let them auto-close cleanly after dragging items out.
- **Right-Click Quick Actions** — Reveal in Finder, Copy Path, create async ZIP archives, or Share / AirDrop directly from the shelf.
- **Launch at Login & Global Hotkey** — Start automatically at login and summon shelves anytime with a configurable global hotkey (default `⌥⇧D`).

## Showcase

<p align="center">
  <img src="docs/screenshots/shelf-overview.png" width="800" alt="Laplace's Box dark-mode shelf with floating filename tooltip, Quick Look hover actions, Pin toggle, and Drag All stack pill">
</p>

<p align="center">
  <img src="docs/screenshots/autohide-styles.png" width="800" alt="Laplace's Box auto-hide edge tab styles: Icons, Shelf Number, and Handle Bar">
</p>

<p align="center">
  <img src="docs/screenshots/themes-grid.png" width="800" alt="Laplace's Box 105 themes showcase across four dark Liquid Glass shelves">
</p>

<p align="center">
  <img src="docs/screenshots/quick-actions.png" width="720" alt="Laplace's Box right-click Quick Actions context menu over a shelf item">
</p>

<p align="center">
  <img src="docs/screenshots/settings-overview.png" width="760" alt="Laplace's Box dark-mode Settings window with edge triggers and appearance options">
</p>

<sub>Screenshots captured in dark mode using deterministic <code>--demo-mode --demo-dark</code> mock data.</sub>

## Installation

1. Open `Laplaces-Box-<version>-arm64.dmg` and drag **Laplace's Box.app** into **Applications**.
2. Because Laplace's Box is distributed as ad-hoc signed FOSS, clear the Gatekeeper quarantine attribute before first launch:

```bash
xattr -dr com.apple.quarantine "/Applications/Laplace's Box.app"
```

3. Grant Accessibility permission in **System Settings → Privacy & Security → Accessibility** so global drag detection and hotkeys work across apps.

## Manual GitHub Release

`.dmg` releases (`Laplaces-Box-<version>-arm64.dmg` + `.sha256`) are built on demand via **Actions → Release Laplace's Box DMG → Run workflow**.
Provide an optional `version` input, or leave it blank to use `CFBundleShortVersionString` / `MARKETING_VERSION`.

## AI Usage Disclosure

Laplace's Box was developed with AI assistance using **Google Antigravity** (**Gemini 4 Neon**, High / XHigh / Medium tiers) and **Claude Code** (**Claude Opus 5.5**, Low / Medium tiers), as recorded in the project's local work log.

## License & Attribution

Licensed under the [GNU GPLv3](LICENSE). See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) for upstream attribution to [akinalpfdn/Dropi](https://github.com/akinalpfdn/Dropi) and third-party notices.
