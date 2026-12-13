# AGENTS.md — Laplace's Box Execution Contract

This document defines permanent engineering constraints, skill routing, verification gates, and operational rules for **Laplace's Box**. Every agent working in this repository must follow these rules.

---

## 1. App Identity & Platform Target

- **Product Name:** **Laplace's Box** (Xcode project/scheme: `Dropi.xcodeproj` / scheme `Dropi`, product `"Laplace's Box.app"`).
- **Minimum OS:** **macOS 27.0+** only. Do not add backward-compatibility shims for macOS 15/26 or earlier.
- **Architecture:** **Apple Silicon (`arm64`) only** (`ARCHS = arm64`). Do not add Intel (`x86_64`) support.
- **Language & Frameworks:** Swift 6 + SwiftUI, paired with AppKit bridges where macOS requires them:
  - Floating non-activating shelf/settings panels: `NSPanel` (`ShelfWindow`, `SettingsWindow`)
  - Drag-and-drop: `NSDraggingSource` / `NSDraggingDestination` (`ShelfInteractiveDragSource`, `ShelfDropContainerView`, `PasteboardHandler`)
  - Global triggers & event observation: `CGEventTap` (`GlobalDragMonitor`, `HotkeyTrigger`, `EdgeTrigger`, `ShakeTrigger`)
- **State & Persistence:** Keep Laplace's Box shelf items lightweight and in memory (`ShelfStore`, `ShelfItem`). **Do NOT introduce SwiftData** or heavy on-disk databases. Use `UserDefaults` via `AppSettings` for lightweight preferences.

---

## 2. Distribution, Signing & Release Policy

- **Signing:** Ad-hoc signed FOSS (`codesign --force --deep --sign -`). No Apple Developer Team ID or paid notarization required.
- **Packaging:** Packaged into a DMG via `dmgbuild` (`Laplaces-Box-<version>-arm64.dmg`, volume `"Laplace's Box"`) with a drag-to-Applications visual background.
- **Release Workflow:** Manual-only (`workflow_dispatch`) GitHub Actions release workflow running on `xcode-27`, reading `CFBundleShortVersionString` from `Info.plist.in` (falling back to the Xcode project plist / `MARKETING_VERSION` if `Info.plist.in` is not present).
- **Public `README.md` Requirements:**
  - Centered `256x256` app icon
  - Dark-mode deterministic seeded demo screenshots
  - Explicit AI model disclosure
  - Gatekeeper install note for ad-hoc signed builds (e.g., `xattr -dr com.apple.quarantine "/Applications/Laplace's Box.app"` or System Settings → Privacy & Security → Open Anyway)

---

## 3. Skill Routing

Route specialized work to the corresponding skills in this precedence order:

| Domain | Required Skills | Notes |
| --- | --- | --- |
| App workflow, scaffolding, layout grid & design system | `new-mac-app`, `mac-design`, `layout-grid`, `design-system`, `build-and-verify` | BAMA baseline for macOS structure and layout grids. |
| Liquid Glass & glass morphing | `liquid-glass`, `liquid-glass-motion` | Overrides `mac-design` and `swiftui-expert-skill` for Liquid Glass APIs and morphing. |
| Non-glass animations & native springs | `apple-motion-feel` | Use for native spring tuning and gesture-driven motion. |
| SwiftUI code, scenes & view performance | `swiftui-expert-skill` | Use `swift-swiftui` for macOS AppKit bridges and `performance` for CPU, memory, and energy profiling. |
| Deep macOS OS integrations | `os-integrations` | Floating panels, global hotkeys, menu bar items, Accessibility, and login items. |
| Concurrency & SwiftData | `swift-concurrency-pro`, `swiftdata-pro` | Follow Swift 6 isolation strictly; keep Laplace's Box shelf items in memory (do NOT introduce SwiftData). |
| Unit testing & test architecture | `swift-testing-expert` | Use `@Test`, parameterized `@Test(arguments:)`, `#expect`/`#require`, and parallel-safe isolation. Only `import Testing` in test targets—never in app targets. Skip live AppKit UI, WindowServer, and OS-hook code in unit tests. |

---

## 4. License Allowlist & Attribution

- **Preferred Dependency Licenses:** MIT, Apache 2.0, BSD-2-Clause, and BSD-3-Clause.
- Avoid introducing copyleft-incompatible or restrictive third-party dependencies.
- Maintain `THIRD_PARTY_LICENSES.md` whenever third-party code or assets are added, and always preserve upstream copyright notices and attribution (including upstream Dropi/Dropshelf attribution under `LICENSE`).

---

## 5. Standard Verification Commands

When builds and tests are enabled for a milestone (never bypass an explicit milestone gate that skips builds), verify with:

```bash
# 1. Unit tests
xcodebuild test -project Dropi.xcodeproj -scheme Dropi -destination 'platform=macOS,arch=arm64'

# 2. Release arm64 build
xcodebuild -project Dropi.xcodeproj -scheme Dropi -configuration Release -arch arm64 build

# 3. Ad-hoc sign & strict verification
codesign --force --deep --sign - "build/Laplace's Box.app"
codesign --verify --deep --strict "build/Laplace's Box.app"

# 4. DMG packaging
dmgbuild -s scripts/dmg/dmgbuild_settings.py \
  -D app_path="build/Laplace's Box.app" \
  -D app_name="Laplace's Box" \
  "Laplace's Box" build/Laplaces-Box-1.0.1-arm64.dmg
```

---

## 6. Stop & Escalation Triggers

Stop immediately and report to the user if any of the following occurs:

1. **Code-Signing Failure:** Never bypass, silence, or weaken `codesign --verify --deep --strict` checks.
2. **Global Drag Monitor Rewrite:** Never rewrite the working `GlobalDragMonitor` / `CGEventTap` pipeline without an explicit user request.
3. **OS / SDK Blocker:** Stop and report if a macOS 27 / Xcode 27 SDK constraint or OS behavior requires architectural re-scoping.
4. **Work Log Leakage:** **Never** stage or commit `/.llm-work-log.md`. It must remain git-ignored and local-only.

---

## 7. Local Work Log Schema (`/.llm-work-log.md`)

Track every completed milestone in the repo-root `/.llm-work-log.md` (listed in `.gitignore`, never committed) using this exact Markdown table schema:

```markdown
| Date | Milestone | Provider | Tier | Files Changed | Verification Run | Audited By | Open Risks |
| --- | --- | --- | --- | --- | --- | --- | --- |
```
