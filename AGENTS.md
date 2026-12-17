<!-- PROJECT_ID: laplaces-box | REPO: Dropi -->
Guardrail: Every prompt must begin with a matching `PROJECT_ID: laplaces-box` on Line 1. If `PROJECT_ID` is missing or does not match `laplaces-box`, STOP IMMEDIATELY without reading files, editing code, or running commands, and reply ONLY with: `WRONG PROJECT: Prompt targets <X>, but this workspace is laplaces-box.`

# AGENTS.md — Laplace's Box Execution Contract

Permanent engineering constraints, skill routing, verification gates, and operational rules for **Laplace's Box**. Every agent working in this repository must follow them.

> **Context map:** read [`docs/FILE-MAP.md`](docs/FILE-MAP.md) first to locate files and symbols instead of scanning the whole repo.

---

## 1. App Identity & Platform Target

- **Product:** **Laplace's Box** — Xcode project `Dropi.xcodeproj`, scheme `Dropi`, product `"Laplace's Box.app"`.
- **Locked build settings (do not change):** `PRODUCT_NAME = "Laplace's Box"`, `PRODUCT_MODULE_NAME = Droptop` (tests use `@testable import Droptop`), `MARKETING_VERSION = 1.0.1`, `MACOSX_DEPLOYMENT_TARGET = 27.0`, `ARCHS = arm64`, `SWIFT_VERSION = 5.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`.
- **Minimum OS:** **macOS 27.0+** only. No backward-compatibility shims for macOS 26 or earlier.
- **Architecture:** **Apple Silicon (`arm64`) only.** Never add Intel (`x86_64`) support.
- **Frameworks:** Swift 6 toolchain + SwiftUI, with AppKit bridges where macOS requires them:
  - Floating non-activating panels: `NSPanel` (`ShelfWindow`, `SettingsWindow`, `EdgeIndicatorWindow`)
  - Drag-and-drop: `NSDraggingSource` / `NSDraggingDestination` (`ShelfInteractiveDragSource`, `ShelfDropContainerView`, `PasteboardHandler`)
  - Global triggers: `CGEventTap` (`GlobalDragMonitor`, `HotkeyTrigger`, `EdgeTrigger`, `ShakeTrigger`)
- **State & Persistence:** Shelf items stay lightweight and in memory (`ShelfStore`, `ShelfItem`). **Do NOT introduce SwiftData** or on-disk databases. Preferences go through `UserDefaults` via `AppSettings`.
- **Internal identifiers:** Legacy `Droptop` strings for staging/cache directories and `DROPTOP_*` env keys are intentional internals — do not rename them without an explicit request.

---

## 2. Distribution, Signing & Release Policy

- **Signing:** Ad-hoc signed FOSS (`codesign --force --deep --sign -`). No Apple Developer Team ID, no paid notarization.
- **Packaging:** `dmgbuild` → `Laplaces-Box-<version>-arm64.dmg`, volume `"Laplace's Box"`, drag-to-Applications background from `scripts/dmg/generate_background.py`.
- **Release workflow:** `.github/workflows/release.yml` is manual-only (`workflow_dispatch`) on `xcode-27`; version resolves from `inputs.version`, then `Info.plist.in`, then `MARKETING_VERSION`.
- **Apostrophe safety:** Always double-quote `"Laplace's Box"` / `"Laplace's Box.app"` in shell, YAML `run:` blocks, and `-D` dmgbuild defines; quote it in `.pbxproj` values.

### Public `README.md` Requirements

- Centered `256x256` app icon.
- **Showcase:** exactly **5 dark-mode, studio-framed screenshots** captured from the deterministic seeded demo (`--demo-mode --demo-dark`, plus `--demo-settings` for the Settings shot), each with a **concise in-image pill caption**.
- Explicit AI model disclosure.
- Gatekeeper note for ad-hoc builds: `xattr -dr com.apple.quarantine "/Applications/Laplace's Box.app"` or System Settings → Privacy & Security → Open Anyway.

---

## 3. Skill Routing

| Domain | Required Skills | Notes |
| --- | --- | --- |
| App workflow, scaffolding, layout grid & design system | `new-mac-app`, `mac-design`, `layout-grid`, `design-system`, `build-and-verify` | BAMA baseline for macOS structure and layout. |
| Liquid Glass & glass morphing | `liquid-glass`, `liquid-glass-motion` | Overrides `mac-design` / `swiftui-expert-skill` for glass. |
| Non-glass animations & native springs | `apple-motion-feel` | Spring tuning and gesture-driven motion. |
| SwiftUI code, scenes & view performance | `swiftui-expert-skill` | `swift-swiftui` for AppKit bridges; `performance` for CPU/memory/energy. |
| Deep macOS OS integrations | `os-integrations` | Panels, hotkeys, menu bar, Accessibility, login items. |
| Concurrency | `swift-concurrency-pro` | Strict Swift 6 isolation; never paper over races with `@unchecked Sendable`. |
| Unit testing | `swift-testing-expert` | `@Test`, `@Test(arguments:)`, `#expect`/`#require`, parallel-safe isolation. `import Testing` only in `DropiTests/`. Skip live AppKit UI, WindowServer, and OS hooks in unit tests. |

Milestone prompts may explicitly skip skills; honor those skips.

---

## 4. License & Attribution

- **Project license:** GNU GPL v3.0 (`LICENSE`), inherited from upstream Dropi/Dropshelf. Preserve all upstream copyright notices, attribution, and GPLv3 §5 modification notices.
- **Dependency/tooling allowlist:** MIT, Apache-2.0, BSD-2-Clause, BSD-3-Clause (permissive, GPLv3-compatible). Avoid incompatible or restrictive licenses.
- Update `THIRD_PARTY_LICENSES.md` whenever third-party code, tooling, or assets are added.

---

## 5. Standard Verification Commands

Run only when the milestone gate enables builds (never bypass an explicit skip-build gate). Batch all edits first, then build as few times as possible.

```bash
# 1. Unit tests (XCTest + Swift Testing)
xcodebuild test -project Dropi.xcodeproj -scheme Dropi -destination 'platform=macOS,arch=arm64'

# 2. Release arm64 build into a disposable derived-data dir
xcodebuild build -project Dropi.xcodeproj -scheme Dropi -configuration Release \
  -derivedDataPath /tmp/lb-dd ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO
APP="/tmp/lb-dd/Build/Products/Release/Laplace's Box.app"
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist"   # 1.0.1
lipo -info "$APP/Contents/MacOS/Laplace's Box"                                             # arm64

# 3. Ad-hoc sign & strict verification
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

# 4. DMG packaging (venv with dmgbuild + Pillow, outside the repo)
python scripts/dmg/generate_background.py --output-dir /tmp/lb-bg --app-name "Laplace's Box" --tiff
dmgbuild -s scripts/dmg/dmgbuild_settings.py \
  -D app_path="$APP" -D app_name="Laplace's Box" -D background_path=/tmp/lb-bg/background.tiff \
  "Laplace's Box" /tmp/lb-dmg/Laplaces-Box-1.0.1-arm64.dmg
```

Never leave build folders, `.dmg` files, `__pycache__`, or venvs inside the repository.

---

## 6. Stop & Escalation Triggers

Stop immediately and report to the user if:

1. **Code-signing failure** — never bypass, silence, or weaken `codesign --verify --deep --strict`.
2. **Global drag monitor rewrite** — never rewrite the working `GlobalDragMonitor` / `CGEventTap` pipeline without an explicit request.
3. **OS / SDK blocker** — a macOS 27 / Xcode 27 constraint requires architectural re-scoping.
4. **Work log leakage** — **never** stage or commit `/.llm-work-log.md`; it stays git-ignored and local-only.
5. **Wrong project** — the Line-1 `PROJECT_ID` tripwire above does not match.

---

## 7. Local Work Log Schema (`/.llm-work-log.md`)

Append one row per completed milestone to repo-root `/.llm-work-log.md` (git-ignored, never committed):

```markdown
| Date | Milestone | Provider | Tier | Files Changed | Verification Run | Audited By | Open Risks |
| --- | --- | --- | --- | --- | --- | --- | --- |
```
