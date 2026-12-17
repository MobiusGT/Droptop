import AppKit
import Foundation

// MARK: - Launch Configuration (Pure Nonisolated)

/// Parsed launch configuration for Laplace's Box's deterministic demo / snapshot mode.
nonisolated struct DemoModeConfiguration: Equatable, Hashable, Sendable {
    static let demoModeArgument = "--demo-mode"
    static let demoDarkArgument = "--demo-dark"
    static let demoModeEnvKey = "DROPTOP_DEMO_MODE"
    static let demoDarkEnvKey = "DROPTOP_DEMO_DARK"

    let isEnabled: Bool
    let forceDarkMode: Bool
    /// Optional deterministic README capture preset parsed from `--demo-scene=<scene>` or
    /// `LAPLACES_BOX_DEMO_SCENE`. Always `nil` on normal launches.
    let scene: DemoModeScene?

    init(isEnabled: Bool, forceDarkMode: Bool, scene: DemoModeScene? = nil) {
        self.isEnabled = isEnabled
        self.forceDarkMode = forceDarkMode
        self.scene = scene
    }

    static func parse(
        arguments: [String],
        environment: [String: String]
    ) -> DemoModeConfiguration {
        let forceDark = arguments.contains(demoDarkArgument)
            || isTruthy(environment[demoDarkEnvKey])
        let scene = DemoModeScene.parse(arguments: arguments, environment: environment)
        let enabled = forceDark
            || scene != nil
            || arguments.contains(demoModeArgument)
            || isTruthy(environment[demoModeEnvKey])
        return DemoModeConfiguration(
            isEnabled: enabled,
            forceDarkMode: forceDark,
            scene: scene
        )
    }

    static var current: DemoModeConfiguration {
        parse(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment
        )
    }

    private static func isTruthy(_ value: String?) -> Bool {
        guard let value else { return false }
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on":
            return true
        default:
            return false
        }
    }
}

// MARK: - README Capture Scene Presets (Pure Nonisolated)

/// Deterministic `--demo-scene=<scene>` presets for the 5 README showcase shots.
/// Only honored while demo mode is enabled; a scene implies `--demo-mode`.
nonisolated enum DemoModeScene: String, Sendable, CaseIterable {
    case overview
    case autohideIcons = "autohide-icons"
    case autohideNumber = "autohide-number"
    case autohideHandle = "autohide-handle"
    case themes1 = "themes-1"
    case themes2 = "themes-2"
    case themes3 = "themes-3"
    case themes4 = "themes-4"
    case quickActions = "quick-actions"
    case settings

    static let argumentPrefix = "--demo-scene="
    static let argumentName = "--demo-scene"
    static let envKey = "LAPLACES_BOX_DEMO_SCENE"

    /// Parses `--demo-scene=<value>` (or `--demo-scene <value>`), falling back to `LAPLACES_BOX_DEMO_SCENE`.
    /// Unknown values resolve to `nil` so a typo never alters normal launch behavior.
    static func parse(arguments: [String], environment: [String: String]) -> DemoModeScene? {
        var rawValue: String?
        for (index, argument) in arguments.enumerated() {
            if argument.hasPrefix(argumentPrefix) {
                rawValue = String(argument.dropFirst(argumentPrefix.count))
                break
            }
            if argument == argumentName, index + 1 < arguments.count {
                rawValue = arguments[index + 1]
                break
            }
        }
        if rawValue == nil {
            rawValue = environment[envKey]
        }
        guard let normalized = rawValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !normalized.isEmpty else {
            return nil
        }
        return DemoModeScene(rawValue: normalized)
    }

    /// `settings` shows only the Settings window, with no overlapping shelf.
    var presentsShelf: Bool {
        self != .settings
    }

    /// Docked auto-hidden edge tab style forced for the `autohide-*` scenes.
    var autoHideTabStyle: AutoHideTabStyle? {
        switch self {
        case .autohideIcons: return .fileIcons
        case .autohideNumber: return .shelfNumber
        case .autohideHandle: return .minimalColor
        default: return nil
        }
    }

    /// Ephemeral shelf number shown for the `themes-*` 2×2 grid shots.
    var demoShelfNumber: Int? {
        switch self {
        case .themes1: return 1
        case .themes2: return 2
        case .themes3: return 3
        case .themes4: return 4
        default: return nil
        }
    }

    /// Row index whose chrome is forced hovered (`overview`) or whose context menu opens (`quick-actions`).
    var focusedRowIndex: Int? {
        switch self {
        case .overview, .quickActions: return 1
        default: return nil
        }
    }
}

// MARK: - Pure Nonisolated Deterministic Seed Catalog

/// Pure descriptor for a deterministic mock shelf item used in demo/screenshot launches.
nonisolated struct DemoSeedEntry: Equatable, Hashable, Sendable {
    nonisolated enum Kind: Equatable, Hashable, Sendable {
        case file(filename: String, data: Data)
        case webURL(urlString: String, title: String)
    }

    let id: UUID
    let displayName: String
    let kind: Kind
}

/// Deterministic, non-personal, non-copyrighted mock seed catalog for README screenshots and demo launches.
nonisolated enum DemoModeSeedCatalog {
    nonisolated struct MaterializedEntry: Equatable, Hashable, Sendable {
        let entry: DemoSeedEntry
        let fileURL: URL?
    }

    /// Minimal valid `%PDF-1.4` single-page blank document containing zero personal metadata.
    static let samplePDFData = Data(
        """
        %PDF-1.4
        1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
        2 0 obj<</Type/Pages/Count 1/Kids[3 0 R]>>endobj
        3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]>>endobj
        xref
        0 4
        0000000000 65535 f \r
        0000000009 00000 n \r
        0000000054 00000 n \r
        0000000105 00000 n \r
        trailer<</Size 4/Root 1 0 R>>
        startxref
        171
        %%EOF
        """.utf8
    )

    /// CRC-verified 4×4 dark-indigo RGBA PNG image (75 bytes, zero external dependencies).
    static let samplePNGData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x04,
        0x08, 0x06, 0x00, 0x00, 0x00, 0xA9, 0xF1, 0x9E, 0x7E, 0x00, 0x00, 0x00,
        0x12, 0x49, 0x44, 0x41, 0x54, 0x78, 0xDA, 0x63, 0x30, 0xF3, 0x5B, 0xF1,
        0x1F, 0x19, 0x33, 0x90, 0x2E, 0x00, 0x00, 0x86, 0x38, 0x22, 0xB1, 0x91,
        0x8A, 0xC9, 0xCD, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82
    ])

    static let sampleReleaseNotesMarkdown = """
    # Laplace's Box Release Notes

    - Floating drag-and-drop shelves for macOS
    - Multi-item drag-out with Option-drag copy
    - Quick Look preview, ZIP compression, and native Share
    """

    static func entries() -> [DemoSeedEntry] {
        [
            DemoSeedEntry(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
                displayName: "Project-Brief.pdf",
                kind: .file(filename: "Project-Brief.pdf", data: samplePDFData)
            ),
            DemoSeedEntry(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
                displayName: "App-Mockup.png",
                kind: .file(filename: "App-Mockup.png", data: samplePNGData)
            ),
            DemoSeedEntry(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!,
                displayName: "Release-Notes.md",
                kind: .file(filename: "Release-Notes.md", data: Data(sampleReleaseNotesMarkdown.utf8))
            ),
            DemoSeedEntry(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!,
                displayName: "Laplace's Box Docs",
                kind: .webURL(urlString: "https://example.com/laplaces-box/docs", title: "Laplace's Box Docs")
            )
        ]
    }

    static func materializeFiles(
        from entries: [DemoSeedEntry],
        in baseDirectory: URL
    ) throws -> [MaterializedEntry] {
        let fm = FileManager.default
        let demoDirectory = baseDirectory.appendingPathComponent("DemoSeed", isDirectory: true)
        try fm.createDirectory(
            at: demoDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        var result: [MaterializedEntry] = []
        result.reserveCapacity(entries.count)

        for entry in entries {
            switch entry.kind {
            case .file(let filename, let data):
                let fileURL = demoDirectory.appendingPathComponent(filename, isDirectory: false)
                try data.write(to: fileURL, options: .atomic)
                result.append(MaterializedEntry(entry: entry, fileURL: fileURL))

            case .webURL:
                result.append(MaterializedEntry(entry: entry, fileURL: nil))
            }
        }

        return result
    }
}

// MARK: - ShelfItem Bridge (@MainActor)

extension DemoModeSeedCatalog {
    @MainActor
    static func makeShelfItems(in stagingDirectory: URL) -> [ShelfItem] {
        guard let materialized = try? materializeFiles(from: entries(), in: stagingDirectory) else {
            return []
        }

        return materialized.compactMap { item in
            switch item.entry.kind {
            case .file:
                guard let fileURL = item.fileURL else { return nil }
                return ShelfItem(
                    id: item.entry.id,
                    kind: .file(url: fileURL, isTemporaryCopy: true)
                )

            case .webURL(let urlString, let title):
                guard let url = URL(string: urlString) else { return nil }
                return ShelfItem(
                    id: item.entry.id,
                    kind: .webURL(url: url, title: title)
                )
            }
        }
    }
}

// MARK: - Scene Seed Catalog (Pure Nonisolated)

/// Pure descriptor for a deterministic mock shelf item used by a `--demo-scene` preset.
nonisolated struct DemoSceneSeedItem: Equatable, Hashable, Sendable {
    nonisolated enum Kind: Equatable, Hashable, Sendable {
        case file(filename: String, data: Data)
        case folder(name: String, childFilenames: [String])
        case text(plain: String, title: String)
        case webURL(urlString: String, title: String)
    }

    let id: UUID
    let displayName: String
    let kind: Kind
}

/// Deterministic, non-personal per-scene catalogs. Scenes without a bespoke catalog reuse the
/// default 4-item `DemoModeSeedCatalog.entries()` unchanged.
nonisolated enum DemoSceneSeedCatalog {
    nonisolated struct MaterializedItem: Equatable, Hashable, Sendable {
        let item: DemoSceneSeedItem
        let url: URL?
    }

    static let longFilename = "Annual_Product_Architecture_Spec_2026_v3.pdf"

    static let sampleMeetingNotes = """
    Weekly sync
    - Finalize shelf themes
    - Review drag-out polish
    """

    static let sampleCSV = """
    quarter,downloads,shelves_created
    Q1,1200,5400
    Q2,1850,8100
    Q3,2400,10950
    """

    static let sampleSnippet = "Drop anything here — files, links, or text."

    static func items(for scene: DemoModeScene) -> [DemoSceneSeedItem] {
        switch scene {
        case .overview:
            return [
                fileItem(scene: 1, index: 1, "Project-Brief.pdf", DemoModeSeedCatalog.samplePDFData),
                fileItem(scene: 1, index: 2, longFilename, DemoModeSeedCatalog.samplePDFData),
                fileItem(scene: 1, index: 3, "App-Mockup.png", DemoModeSeedCatalog.samplePNGData),
                fileItem(
                    scene: 1, index: 4, "Release-Notes.md",
                    Data(DemoModeSeedCatalog.sampleReleaseNotesMarkdown.utf8)
                )
            ]

        case .autohideIcons:
            return defaultItems() + [
                fileItem(scene: 2, index: 5, "Meeting-Notes.txt", Data(sampleMeetingNotes.utf8)),
                fileItem(scene: 2, index: 6, "Metrics-2026.csv", Data(sampleCSV.utf8)),
                DemoSceneSeedItem(
                    id: seedID(scene: 2, index: 7),
                    displayName: "Wireframes",
                    kind: .folder(name: "Wireframes", childFilenames: ["Home.txt", "Settings.txt"])
                )
            ]

        case .themes1:
            return [
                fileItem(scene: 5, index: 1, "Meeting-Notes.txt", Data(sampleMeetingNotes.utf8)),
                DemoSceneSeedItem(
                    id: seedID(scene: 5, index: 2),
                    displayName: "Brand Assets",
                    kind: .folder(name: "Brand Assets", childFilenames: ["Palette.txt", "Typography.txt"])
                )
            ]

        case .themes2:
            return [
                fileItem(scene: 6, index: 1, "Project-Brief.pdf", DemoModeSeedCatalog.samplePDFData),
                DemoSceneSeedItem(
                    id: seedID(scene: 6, index: 2),
                    displayName: "Laplace's Box Docs",
                    kind: .webURL(urlString: "https://example.com/laplaces-box/docs", title: "Laplace's Box Docs")
                )
            ]

        case .themes3:
            return [
                fileItem(scene: 7, index: 1, "Quarterly-Report.pdf", DemoModeSeedCatalog.samplePDFData),
                fileItem(scene: 7, index: 2, "Metrics-2026.csv", Data(sampleCSV.utf8))
            ]

        case .themes4:
            return [
                DemoSceneSeedItem(
                    id: seedID(scene: 8, index: 1),
                    displayName: "Tagline Snippet",
                    kind: .text(plain: sampleSnippet, title: "Tagline Snippet")
                ),
                fileItem(scene: 8, index: 2, "App-Mockup.png", DemoModeSeedCatalog.samplePNGData)
            ]

        case .autohideNumber, .autohideHandle, .quickActions:
            return defaultItems()

        case .settings:
            return []
        }
    }

    /// Stable ID of the row targeted by `overview` hover/tooltip or `quick-actions` context menu.
    static func focusedItemID(for scene: DemoModeScene) -> UUID? {
        guard let index = scene.focusedRowIndex else { return nil }
        let sceneItems = items(for: scene)
        guard sceneItems.indices.contains(index) else { return nil }
        return sceneItems[index].id
    }

    static func materialize(
        _ items: [DemoSceneSeedItem],
        in baseDirectory: URL
    ) throws -> [MaterializedItem] {
        let fm = FileManager.default
        let demoDirectory = baseDirectory.appendingPathComponent("DemoSeed", isDirectory: true)
        try fm.createDirectory(
            at: demoDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        return try items.map { item in
            switch item.kind {
            case .file(let filename, let data):
                let fileURL = demoDirectory.appendingPathComponent(filename, isDirectory: false)
                try data.write(to: fileURL, options: .atomic)
                return MaterializedItem(item: item, url: fileURL)

            case .folder(let name, let childFilenames):
                let folderURL = demoDirectory.appendingPathComponent(name, isDirectory: true)
                try fm.createDirectory(
                    at: folderURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                for child in childFilenames {
                    let childURL = folderURL.appendingPathComponent(child, isDirectory: false)
                    try Data("Laplace's Box demo placeholder\n".utf8).write(to: childURL, options: .atomic)
                }
                return MaterializedItem(item: item, url: folderURL)

            case .text, .webURL:
                return MaterializedItem(item: item, url: nil)
            }
        }
    }

    private static func defaultItems() -> [DemoSceneSeedItem] {
        DemoModeSeedCatalog.entries().map { entry in
            switch entry.kind {
            case .file(let filename, let data):
                return DemoSceneSeedItem(id: entry.id, displayName: entry.displayName, kind: .file(filename: filename, data: data))
            case .webURL(let urlString, let title):
                return DemoSceneSeedItem(id: entry.id, displayName: entry.displayName, kind: .webURL(urlString: urlString, title: title))
            }
        }
    }

    private static func fileItem(scene: Int, index: Int, _ filename: String, _ data: Data) -> DemoSceneSeedItem {
        DemoSceneSeedItem(
            id: seedID(scene: scene, index: index),
            displayName: filename,
            kind: .file(filename: filename, data: data)
        )
    }

    /// Deterministic scene-scoped UUIDs (`00000000-0000-4000-8000-0000000SSSII`).
    private static func seedID(scene: Int, index: Int) -> UUID {
        let suffix = String(format: "%07d%05d", scene, index)
        return UUID(uuidString: "00000000-0000-4000-8000-\(suffix)")!
    }
}

// MARK: - Scene ShelfItem Bridge & Capture Hooks (@MainActor)

extension DemoModeScene {
    /// Distinct dark theme for each `themes-*` grid tile (emerald, cobalt, amber, crimson).
    @MainActor
    var themeOverride: ShelfTheme? {
        switch self {
        case .themes1: return .emeraldNight
        case .themes2: return .cobaltSteel
        case .themes3: return .amberGlow
        case .themes4: return .crimsonVelvet
        default: return nil
        }
    }
}

extension DemoSceneSeedCatalog {
    @MainActor
    static func makeShelfItems(for scene: DemoModeScene, in stagingDirectory: URL) -> [ShelfItem] {
        guard let materialized = try? materialize(items(for: scene), in: stagingDirectory) else {
            return []
        }

        return materialized.compactMap { entry in
            switch entry.item.kind {
            case .file:
                guard let url = entry.url else { return nil }
                return ShelfItem(id: entry.item.id, kind: .file(url: url, isTemporaryCopy: true))

            case .folder:
                guard let url = entry.url else { return nil }
                return ShelfItem(id: entry.item.id, kind: .folder(url: url, isTemporaryCopy: true))

            case .text(let plain, let title):
                return ShelfItem(id: entry.item.id, kind: .text(plain: plain, rtfData: nil, title: title))

            case .webURL(let urlString, let title):
                guard let url = URL(string: urlString) else { return nil }
                return ShelfItem(id: entry.item.id, kind: .webURL(url: url, title: title))
            }
        }
    }
}

/// Ephemeral capture-only presentation state for `--demo-scene` presets. Every value stays `nil`
/// unless `ShelfManager.presentDemoShelf` sets it during a demo launch, so normal runtime is unaffected.
@MainActor
enum DemoScenePresentation {
    /// Row rendered with forced hover chrome (Quick Look + Remove visible) for `overview`.
    static var forcedHoverItemID: UUID?
    /// Row whose context-menu overlay registers itself as the capture anchor.
    static var anchorItemID: UUID?
    /// Weakly-held context-menu overlay view of the anchor row.
    static weak var anchorView: NSView?

    static func prepare(for scene: DemoModeScene?) {
        anchorView = nil
        guard let scene else {
            forcedHoverItemID = nil
            anchorItemID = nil
            return
        }
        let focusedID = DemoSceneSeedCatalog.focusedItemID(for: scene)
        anchorItemID = focusedID
        forcedHoverItemID = (scene == .overview) ? focusedID : nil
    }

    static func registerAnchorIfNeeded(_ view: NSView, itemID: UUID?) {
        guard let anchorItemID, let itemID, anchorItemID == itemID else { return }
        anchorView = view
    }

    /// Screen-space rect of the anchor row, if it is on screen.
    static func anchorRowScreenRect() -> NSRect? {
        guard let view = anchorView, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}
