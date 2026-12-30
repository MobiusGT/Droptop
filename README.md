<p align="center"><img src="docs/screenshots/app-icon-256.png" width="256" height="256" alt="Laplace's Box icon"></p>
<h1 align="center">Laplace's Box</h1>

<p align="center">
  Park files, links, and text on floating shelves, then drag them into another app or Space. Formerly known as DropTop.<br>
  <strong>macOS 27.0+ · Apple Silicon only</strong>
</p>

## Features

- **Edge shelves** — Drag to a screen edge, even between displays, or press `⌥⇧D`. Shelves slide in across Spaces and support pinning, auto-hide, and 105 Liquid Glass theme options.
- **Named shelves** — Double-click the header to rename a shelf. Drag rows to reorder them. VoiceOver reads item names and selection states.
- **Preview & drag** — Press `Space` for Quick Look. Drag out a selection or the whole stack, holding `⌥` to copy.
- **Keyboard & undo** — Remove (`⌫`), select all (`⌘A`), copy (`⌘C`), paste (`⌘V`), or undo a removal (`⌘Z`). Choose **Undo Clear Shelves** in the menu bar to restore cleared shelves.
- **Right-click filing** — Choose **Open With** or pick a recent folder under **Copy to…** or **Move to…**. You can also reveal files in Finder, copy paths, create ZIPs, or share via AirDrop.
- **Hide button** — Set **Hide** to last until you switch Spaces or until you manually restore the shelf. The menu bar offers **Unhide** only for shelves you hide.
- **Full-screen blacklist** — Pause shelves and edge triggers only on the display where a listed app is full screen.
- **Finder & Services** — Press `⌥⇧F` to send the Finder selection to a shelf, or choose **Services → Send to Laplace's Box**.
- **Shortcuts** — Build workflows with the **Add Files to Shelf** and **Get Shelf Items** actions (App Intents).

## Showcase

<p align="center">
  <img src="docs/screenshots/shelf-overview.png" width="800" alt="Laplace's Box shelf with a full filename tooltip, Quick Look, Hide, Pin, and Drag All (4)">
</p>

<p align="center">
  <img src="docs/screenshots/autohide-styles.png" width="800" alt="Auto-hide tabs showing five file icons and a +2 badge, a shelf number, or a handle bar">
</p>

<p align="center">
  <img src="docs/screenshots/themes-grid.png" width="800" alt="Shelves 1–4 in Emerald Night, Cobalt Steel, Amber Glow, and Crimson Velvet">
</p>

<p align="center">
  <img src="docs/screenshots/quick-actions.png" width="720" alt="Right-click menu with Open With, Copy to…, Move to…, and sharing actions">
</p>

<p align="center">
  <img src="docs/screenshots/settings-overview.png" width="760" alt="Settings for the Hide button, full-screen app blacklist, and screen-edge triggers">
</p>

<sub>Captured with <code>--demo-mode --demo-dark</code> using deterministic mock data.</sub>

## Installation

1. Download `Laplaces-Box-1.1.0-arm64.dmg` from the [latest release](https://github.com/MobiusGT/Droptop/releases/latest).
2. Open the DMG and drag **Laplace's Box.app** into **Applications**.
3. The app is ad-hoc signed. If Gatekeeper blocks it, verify the download, then choose **System Settings → Privacy & Security → Open Anyway** or run this command in Terminal.

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Laplace's Box.app"
   ```

Grant **Accessibility** for edge triggers and global hotkeys. **Automation** access to Finder is optional and only needed for the Finder-selection hotkey.

## Manual GitHub Release

After pushing, choose **Actions → Release Laplace's Box DMG → Run workflow**. Enter `1.1.0` or leave `version` blank to use the project version. The workflow runs tests and publishes the arm64 DMG and its `.sha256` checksum.

## AI Usage

Laplace's Box was developed with help from **Google Antigravity (Gemini 4 Neon)**, **Claude Code (Claude Opus 5.5)**, and **ChatGPT / Codex (GPT-6.3 Astra)**.

## License & Attribution

Licensed under the [GNU GPLv3](LICENSE). See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) for upstream attribution to [akinalpfdn/Dropi](https://github.com/akinalpfdn/Dropi) and third-party notices.
