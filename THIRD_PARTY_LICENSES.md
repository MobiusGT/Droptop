# Third-Party Licenses & Upstream Attribution

**Laplace's Box** is free and open-source software licensed under the **GNU General Public License v3.0** (see [`LICENSE`](LICENSE)).

This document records upstream project attribution, confirms runtime dependency status, and lists third-party build, packaging, and CI tooling referenced by this repository.

---

## 1. Upstream Project Attribution

### Dropi
- **Author:** `akinalpfdn`
- **Repository:** <https://github.com/akinalpfdn/Dropi>
- **License:** GNU General Public License v3.0 (GPL-3.0) — verbatim license text preserved in [`LICENSE`](LICENSE)
- **Attribution & Modifications:**
  - Laplace's Box is a modified fork and derivative work of **Dropi**, originally created by `akinalpfdn`.
  - Original project architecture, core macOS AppKit/SwiftUI floating shelf concepts, and base asset foundations originate from upstream Dropi.
  - Per GPLv3 Section 5(a)–(c), Laplace's Box carries prominent modification notices, preserves all upstream copyright and license notices, and remains licensed as a whole under the GNU General Public License v3.0.

---

## 2. Bundled Runtime & Swift Package Dependencies

**None.**

- `Dropi.xcodeproj/project.pbxproj` contains **zero** Swift Package Manager (`packageProductDependencies`), CocoaPods, Carthage, or vendored third-party runtime libraries.
- `Laplace's Box.app` links exclusively against Apple's macOS system frameworks (SwiftUI, AppKit, Foundation, Combine, CoreGraphics, QuickLookUI, QuickLookThumbnailing, UniformTypeIdentifiers, ServiceManagement, and Carbon HIToolbox).

---

## 3. Build, Packaging & CI Tooling (Not Bundled in `Laplace's Box.app`)

The following open-source tools are invoked only during release packaging and GitHub Actions CI workflows. None of their code is compiled into or distributed inside `Laplace's Box.app`.

| Tool | Purpose | Upstream Repository | License | Allowlist Status |
| --- | --- | --- | --- | --- |
| **dmgbuild** | Builds the compressed (`UDZO`) drag-to-Applications `.dmg` installer via `scripts/dmg/dmgbuild_settings.py` | <https://github.com/dmgbuild/dmgbuild> | MIT License | Compliant (MIT) |
| **Pillow** | Generates `@1x` (`640x400`) and `@2x` (`1280x800`) dark-mode DMG background PNGs via `scripts/dmg/generate_background.py` | <https://github.com/python-pillow/Pillow> | MIT-CMU License (permissive HPND-derived) | Compliant (MIT-family permissive) |
| **actions/checkout** | Checks out repository source inside `.github/workflows/release.yml` (`actions/checkout@v7`) | <https://github.com/actions/checkout> | MIT License | Compliant (MIT) |
| **GitHub CLI (`gh`)** | Creates the GitHub Release and uploads `.dmg` and `.sha256` release artifacts | <https://github.com/cli/cli> | MIT License | Compliant (MIT) |

---

## 4. Dependency License Policy

Per [`AGENTS.md`](AGENTS.md), any future third-party dependencies added to Laplace's Box must adhere to the repository's preferred permissive license allowlist (**MIT**, **Apache-2.0**, **BSD-2-Clause**, or **BSD-3-Clause**) and remain compatible with Laplace's Box's GNU General Public License v3.0 distribution terms. Whenever a third-party dependency or asset is introduced, this file must be updated alongside it.
