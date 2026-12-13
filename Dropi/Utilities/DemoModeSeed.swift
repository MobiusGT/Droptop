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

    static func parse(
        arguments: [String],
        environment: [String: String]
    ) -> DemoModeConfiguration {
        let forceDark = arguments.contains(demoDarkArgument)
            || isTruthy(environment[demoDarkEnvKey])
        let enabled = forceDark
            || arguments.contains(demoModeArgument)
            || isTruthy(environment[demoModeEnvKey])
        return DemoModeConfiguration(
            isEnabled: enabled,
            forceDarkMode: forceDark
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
