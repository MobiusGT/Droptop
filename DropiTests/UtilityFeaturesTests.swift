import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Droptop

// MARK: - Shelf ZIP Archive Naming & Preparation

@Suite("Shelf ZIP Archive Naming and Preparation")
nonisolated struct ShelfArchivePlannerTests {
    nonisolated struct BaseNameCase: Sendable, CustomTestStringConvertible {
        let label: String
        let rawName: String
        let stripExtension: Bool
        let expected: String

        var testDescription: String { label }
    }

    nonisolated struct CollisionCase: Sendable, CustomTestStringConvertible {
        let label: String
        let baseName: String
        let existingFilenames: Set<String>
        let expectedFilename: String

        var testDescription: String { label }
    }

    nonisolated struct ZipArgsCase: Sendable, CustomTestStringConvertible {
        let label: String
        let archivePath: String
        let sourceName: String
        let expectedArgs: [String]

        var testDescription: String { label }
    }

    nonisolated struct CopyPathCase: Sendable, CustomTestStringConvertible {
        let label: String
        let fileURL: URL?
        let webURL: URL?
        let expected: String?

        var testDescription: String { label }
    }

    @Test(
        "Sanitizes ZIP archive base names cleanly across files, dotted folders, dotfiles, and invalid characters",
        arguments: [
            BaseNameCase(
                label: "Regular PDF file strips extension",
                rawName: "Project-Brief.pdf",
                stripExtension: true,
                expected: "Project-Brief"
            ),
            BaseNameCase(
                label: "Folder with version dots preserves full folder name",
                rawName: "Release.v2.1",
                stripExtension: false,
                expected: "Release.v2.1"
            ),
            BaseNameCase(
                label: "Existing .zip archive strips .zip suffix",
                rawName: "Backup.zip",
                stripExtension: true,
                expected: "Backup"
            ),
            BaseNameCase(
                label: "Double .ZIP suffix strips cleanly case-insensitively",
                rawName: "Logs.zip.ZIP",
                stripExtension: true,
                expected: "Logs"
            ),
            BaseNameCase(
                label: "Hidden dotfile strips leading dot so archive is visible",
                rawName: ".env",
                stripExtension: true,
                expected: "env"
            ),
            BaseNameCase(
                label: "Invalid filename characters collapse into spaces",
                rawName: "Draft:Q4/Notes?.txt",
                stripExtension: true,
                expected: "Draft Q4 Notes"
            ),
            BaseNameCase(
                label: "Whitespace-only name falls back to Archive",
                rawName: "   \n\t  ",
                stripExtension: true,
                expected: "Archive"
            )
        ]
    )
    func sanitizesArchiveBaseName(_ scenario: BaseNameCase) {
        let actual = ShelfArchivePlanner.sanitizedArchiveBaseName(
            for: scenario.rawName,
            stripPathExtension: scenario.stripExtension
        )
        #expect(actual == scenario.expected)
    }

    @Test(
        "Resolves collision-safe .zip output filenames deterministically",
        arguments: [
            CollisionCase(
                label: "No collision uses base name directly",
                baseName: "Report",
                existingFilenames: [],
                expectedFilename: "Report.zip"
            ),
            CollisionCase(
                label: "Single collision increments to suffix 2",
                baseName: "Report",
                existingFilenames: ["Report.zip"],
                expectedFilename: "Report 2.zip"
            ),
            CollisionCase(
                label: "Multiple collisions increment to first free suffix",
                baseName: "Report",
                existingFilenames: ["Report.zip", "Report 2.zip", "Report 3.zip"],
                expectedFilename: "Report 4.zip"
            ),
            CollisionCase(
                label: "Gap in existing numbering fills first open slot",
                baseName: "Report",
                existingFilenames: ["Report.zip", "Report 3.zip"],
                expectedFilename: "Report 2.zip"
            ),
            CollisionCase(
                label: "Trailing .zip on base name does not double-suffix",
                baseName: "Bundle.zip",
                existingFilenames: ["Bundle.zip"],
                expectedFilename: "Bundle 2.zip"
            )
        ]
    )
    func resolvesCollisionSafeArchiveURL(_ scenario: CollisionCase) {
        let directory = URL(fileURLWithPath: "/tmp/droptop-zip-tests", isDirectory: true)
        let resolved = ShelfArchivePlanner.collisionSafeArchiveURL(
            baseName: scenario.baseName,
            in: directory,
            fileExists: { url in
                scenario.existingFilenames.contains(url.lastPathComponent)
            }
        )
        #expect(resolved.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL)
        #expect(resolved.lastPathComponent == scenario.expectedFilename)
    }

    @Test("Prepares archive plan next to writable user files and falls back to staging for read-only, temporary, or payload items")
    func preparesArchivePlansBySourceAndWritability() {
        let stagingDir = URL(fileURLWithPath: "/tmp/droptop-staging", isDirectory: true)
        let userFile = URL(fileURLWithPath: "/tmp/workspace/Design-Spec.pdf")
        let dottedFolder = URL(fileURLWithPath: "/tmp/workspace/Assets.v3", isDirectory: true)
        let tempFile = URL(fileURLWithPath: "/tmp/droptop-staging/Temp-Note.txt")

        // 1. Writable user file writes next to source with collision avoidance.
        let writablePlan = ShelfArchivePlanner.preparePlan(
            for: ShelfArchiveInput(
                source: .fileURL(userFile, isDirectory: false, isTemporaryCopy: false),
                fallbackStagingDirectory: stagingDir
            ),
            isDirectoryWritable: { _ in true },
            fileExists: { $0.lastPathComponent == "Design-Spec.zip" }
        )
        #expect(writablePlan.isTemporaryArchive == false)
        #expect(writablePlan.destinationDirectory.path == "/tmp/workspace")
        #expect(writablePlan.destinationURL.lastPathComponent == "Design-Spec 2.zip")

        // 2. Read-only source directory falls back cleanly to staging directory.
        let readOnlyPlan = ShelfArchivePlanner.preparePlan(
            for: ShelfArchiveInput(
                source: .fileURL(userFile, isDirectory: false, isTemporaryCopy: false),
                fallbackStagingDirectory: stagingDir
            ),
            isDirectoryWritable: { _ in false },
            fileExists: { _ in false }
        )
        #expect(readOnlyPlan.isTemporaryArchive == true)
        #expect(readOnlyPlan.destinationDirectory.path == "/tmp/droptop-staging")
        #expect(readOnlyPlan.destinationURL.lastPathComponent == "Design-Spec.zip")

        // 3. Temporary staged copy targets staging directory even if writable.
        let tempPlan = ShelfArchivePlanner.preparePlan(
            for: ShelfArchiveInput(
                source: .fileURL(tempFile, isDirectory: false, isTemporaryCopy: true),
                fallbackStagingDirectory: stagingDir
            ),
            isDirectoryWritable: { _ in true },
            fileExists: { _ in false }
        )
        #expect(tempPlan.isTemporaryArchive == true)
        #expect(tempPlan.destinationDirectory.path == "/tmp/droptop-staging")
        #expect(tempPlan.destinationURL.lastPathComponent == "Temp-Note.zip")

        // 4. Folder with dots preserves its version suffix in archive base name.
        let folderPlan = ShelfArchivePlanner.preparePlan(
            for: ShelfArchiveInput(
                source: .fileURL(dottedFolder, isDirectory: true, isTemporaryCopy: false),
                fallbackStagingDirectory: stagingDir
            ),
            isDirectoryWritable: { _ in true },
            fileExists: { _ in false }
        )
        #expect(folderPlan.isTemporaryArchive == false)
        #expect(folderPlan.destinationURL.lastPathComponent == "Assets.v3.zip")

        // 5. Exported in-memory payload always targets staging directory.
        let payloadPlan = ShelfArchivePlanner.preparePlan(
            for: ShelfArchiveInput(
                source: .exportedPayload(data: Data("hello".utf8), suggestedFilename: "Snippet.txt"),
                fallbackStagingDirectory: stagingDir
            ),
            isDirectoryWritable: { _ in true },
            fileExists: { _ in false }
        )
        #expect(payloadPlan.isTemporaryArchive == true)
        #expect(payloadPlan.destinationDirectory.path == "/tmp/droptop-staging")
        #expect(payloadPlan.destinationURL.lastPathComponent == "Snippet.zip")
    }

    @Test(
        "Builds safe /usr/bin/zip arguments including leading-dash filenames",
        arguments: [
            ZipArgsCase(
                label: "Standard filename",
                archivePath: "/tmp/out/Report.zip",
                sourceName: "Report.pdf",
                expectedArgs: ["-r", "-q", "-y", "/tmp/out/Report.zip", "Report.pdf"]
            ),
            ZipArgsCase(
                label: "Leading-dash filename is prefixed with ./",
                archivePath: "/tmp/out/notes.zip",
                sourceName: "-notes.txt",
                expectedArgs: ["-r", "-q", "-y", "/tmp/out/notes.zip", "./-notes.txt"]
            )
        ]
    )
    func buildsSafeZipArguments(_ scenario: ZipArgsCase) {
        let args = ShelfArchivePlanner.zipArguments(
            archivePath: scenario.archivePath,
            sourceName: scenario.sourceName
        )
        #expect(args == scenario.expectedArgs)
    }

    @Test(
        "Resolves copyable path string for file URLs, web URLs, and non-path items",
        arguments: [
            CopyPathCase(
                label: "File URL returns POSIX path",
                fileURL: URL(fileURLWithPath: "/tmp/Project-Brief.pdf"),
                webURL: nil,
                expected: "/tmp/Project-Brief.pdf"
            ),
            CopyPathCase(
                label: "Web URL returns absolute URL string",
                fileURL: nil,
                webURL: URL(string: "https://example.com/laplaces-box/docs"),
                expected: "https://example.com/laplaces-box/docs"
            ),
            CopyPathCase(
                label: "Neither file nor URL yields nil",
                fileURL: nil,
                webURL: nil,
                expected: nil
            )
        ]
    )
    func resolvesCopyablePathString(_ scenario: CopyPathCase) {
        let resolved = ShelfArchivePlanner.copyablePathString(
            fileURL: scenario.fileURL,
            webURL: scenario.webURL
        )
        #expect(resolved == scenario.expected)
    }
}

// MARK: - Global Hotkey Shortcut Persistence, Formatting & Cursor Clamping

@Suite("Global Hotkey Shortcut Persistence and Formatting")
nonisolated struct HotkeyShortcutTests {
    nonisolated struct RoundTripCase: Sendable, CustomTestStringConvertible {
        let label: String
        let keyCode: UInt16
        let modifiers: NSEvent.ModifierFlags
        let expectedDisplay: String
        let expectedCarbonModifiers: UInt32

        var testDescription: String { label }
    }

    nonisolated enum StoredDefaultsValue: Sendable {
        case missing
        case int(Int)
        case string(String)
        case bool(Bool)

        func apply(forKey key: String, in defaults: UserDefaults) {
            switch self {
            case .missing:
                break
            case .int(let value):
                defaults.set(value, forKey: key)
            case .string(let value):
                defaults.set(value, forKey: key)
            case .bool(let value):
                defaults.set(value, forKey: key)
            }
        }
    }

    nonisolated struct FallbackCase: Sendable, CustomTestStringConvertible {
        let label: String
        let rawKeyCode: StoredDefaultsValue
        let rawModifiers: StoredDefaultsValue

        var testDescription: String { label }
    }

    nonisolated struct CursorClampCase: Sendable, CustomTestStringConvertible {
        let label: String
        let display: DisplayDescriptor
        let cursor: CGPoint
        let shelfSize: CGSize
        let margin: CGFloat
        let expectedFrame: CGRect

        var testDescription: String { label }
    }

    @Test("Default global hotkey shortcut is Option+Shift+D")
    func defaultShortcutIsOptionShiftD() {
        let shortcut = HotkeyShortcut.defaultShortcut
        #expect(shortcut.keyCode == 2)
        #expect(shortcut.modifierFlags == [.option, .shift])
        #expect(shortcut.displayString == "⌥⇧D")
        #expect(shortcut.accessibilityLabel == "Option+Shift+D")
        #expect(shortcut.carbonModifiers == UInt32(optionKey | shiftKey))
        #expect(shortcut.isValid == true)
        #expect(shortcut.isDefault == true)
    }

    @Test(
        "Serializes, deserializes, and formats custom shortcuts in isolated UserDefaults suites",
        arguments: [
            RoundTripCase(
                label: "Option+Shift+D default",
                keyCode: 2,
                modifiers: [.option, .shift],
                expectedDisplay: "⌥⇧D",
                expectedCarbonModifiers: UInt32(optionKey | shiftKey)
            ),
            RoundTripCase(
                label: "Command+Shift+Space",
                keyCode: 49,
                modifiers: [.command, .shift],
                expectedDisplay: "⇧⌘Space",
                expectedCarbonModifiers: UInt32(cmdKey | shiftKey)
            ),
            RoundTripCase(
                label: "Control+Option+K",
                keyCode: 40,
                modifiers: [.control, .option],
                expectedDisplay: "⌃⌥K",
                expectedCarbonModifiers: UInt32(controlKey | optionKey)
            ),
            RoundTripCase(
                label: "Control+Command+F5",
                keyCode: 96,
                modifiers: [.control, .command],
                expectedDisplay: "⌃⌘F5",
                expectedCarbonModifiers: UInt32(controlKey | cmdKey)
            )
        ]
    )
    func roundTripsShortcutInIsolatedUserDefaults(_ scenario: RoundTripCase) throws {
        let suiteName = "com.local.Droptop.HotkeyRoundTrip.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let shortcut = HotkeyShortcut(keyCode: scenario.keyCode, modifiers: scenario.modifiers)
        #expect(shortcut.isValid == true)
        #expect(shortcut.displayString == scenario.expectedDisplay)
        #expect(shortcut.carbonModifiers == scenario.expectedCarbonModifiers)

        HotkeyShortcut.save(shortcut, to: defaults)
        let loaded = HotkeyShortcut.load(from: defaults)
        #expect(loaded == shortcut)
        #expect(loaded.displayString == scenario.expectedDisplay)

        HotkeyShortcut.reset(in: defaults)
        #expect(HotkeyShortcut.load(from: defaults) == .defaultShortcut)
    }

    @Test(
        "Falls back cleanly to Option+Shift+D on missing, corrupt, or invalid persisted values",
        arguments: [
            FallbackCase(label: "Empty defaults", rawKeyCode: .missing, rawModifiers: .missing),
            FallbackCase(label: "Missing modifiers key", rawKeyCode: .int(49), rawModifiers: .missing),
            FallbackCase(label: "Corrupt string values", rawKeyCode: .string("D"), rawModifiers: .string("OptionShift")),
            FallbackCase(label: "Boolean values rejected", rawKeyCode: .bool(true), rawModifiers: .bool(true)),
            FallbackCase(label: "Zero modifier mask rejected", rawKeyCode: .int(2), rawModifiers: .int(0)),
            FallbackCase(label: "Negative keyCode rejected", rawKeyCode: .int(-1), rawModifiers: .int(Int(NSEvent.ModifierFlags.command.rawValue))),
            FallbackCase(label: "Out-of-range keyCode rejected", rawKeyCode: .int(999), rawModifiers: .int(Int(NSEvent.ModifierFlags.command.rawValue))),
            FallbackCase(label: "Modifier-only keyCode (Command=55) rejected", rawKeyCode: .int(55), rawModifiers: .int(Int(NSEvent.ModifierFlags.command.rawValue)))
        ]
    )
    func fallsBackToDefaultOnInvalidPersistedValues(_ scenario: FallbackCase) throws {
        let suiteName = "com.local.Droptop.HotkeyFallback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        scenario.rawKeyCode.apply(forKey: HotkeyShortcut.keyCodeDefaultsKey, in: defaults)
        scenario.rawModifiers.apply(forKey: HotkeyShortcut.modifiersDefaultsKey, in: defaults)

        let resolved = HotkeyShortcut.load(from: defaults)
        #expect(resolved == .defaultShortcut)
        #expect(resolved.displayString == "⌥⇧D")
    }

    @Test(
        "Clamps cursor-summoned shelf frames strictly inside triggering display visibleFrame",
        arguments: [
            CursorClampCase(
                label: "Mid-screen cursor centers shelf directly under pointer",
                display: DisplayDescriptor(
                    id: 1,
                    frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                    visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 985),
                    isPrimary: true
                ),
                cursor: CGPoint(x: 960, y: 540),
                shelfSize: CGSize(width: 282, height: 204),
                margin: 8,
                expectedFrame: CGRect(x: 819, y: 438, width: 282, height: 204)
            ),
            CursorClampCase(
                label: "Top-right corner cursor clamps inside right edge and below menu bar",
                display: DisplayDescriptor(
                    id: 1,
                    frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                    visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 985),
                    isPrimary: true
                ),
                cursor: CGPoint(x: 1915, y: 1060),
                shelfSize: CGSize(width: 282, height: 204),
                margin: 8,
                expectedFrame: CGRect(x: 1630, y: 843, width: 282, height: 204)
            ),
            CursorClampCase(
                label: "Bottom-left Dock cursor clamps above Dock and inside left margin",
                display: DisplayDescriptor(
                    id: 1,
                    frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                    visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 985),
                    isPrimary: true
                ),
                cursor: CGPoint(x: 10, y: 20),
                shelfSize: CGSize(width: 282, height: 204),
                margin: 8,
                expectedFrame: CGRect(x: 8, y: 78, width: 282, height: 204)
            ),
            CursorClampCase(
                label: "Negative-X secondary display right seam never bleeds onto primary display",
                display: DisplayDescriptor(
                    id: 2,
                    frame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
                    visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 875),
                    isPrimary: false
                ),
                cursor: CGPoint(x: -15, y: 450),
                shelfSize: CGSize(width: 282, height: 204),
                margin: 8,
                expectedFrame: CGRect(x: -290, y: 348, width: 282, height: 204)
            )
        ]
    )
    func clampsCursorAnchoredShelfFrameInsideVisibleFrame(_ scenario: CursorClampCase) {
        let frame = HotkeyShortcut.cursorAnchoredShelfFrame(
            size: scenario.shelfSize,
            cursorLocation: scenario.cursor,
            in: scenario.display,
            margin: scenario.margin
        )
        #expect(frame == scenario.expectedFrame)
        #expect(frame.minX >= scenario.display.visibleFrame.minX)
        #expect(frame.maxX <= scenario.display.visibleFrame.maxX)
        #expect(frame.minY >= scenario.display.visibleFrame.minY)
        #expect(frame.maxY <= scenario.display.visibleFrame.maxY)
    }
}

// MARK: - Deterministic Demo Mode Seed Catalog

@Suite("Deterministic Demo Mode Seed Catalog")
nonisolated struct DemoModeSeedTests {
    nonisolated struct ConfigParseCase: Sendable, CustomTestStringConvertible {
        let label: String
        let arguments: [String]
        let environment: [String: String]
        let expectedEnabled: Bool
        let expectedForceDark: Bool

        var testDescription: String { label }
    }

    @Test(
        "Parses demo mode and dark presentation flags from launch arguments and environment",
        arguments: [
            ConfigParseCase(
                label: "Default launch disables demo mode",
                arguments: ["Laplace's Box"],
                environment: [:],
                expectedEnabled: false,
                expectedForceDark: false
            ),
            ConfigParseCase(
                label: "--demo-mode enables demo mode without forcing dark",
                arguments: ["Laplace's Box", "--demo-mode"],
                environment: [:],
                expectedEnabled: true,
                expectedForceDark: false
            ),
            ConfigParseCase(
                label: "--demo-mode --demo-dark enables dark demo mode",
                arguments: ["Laplace's Box", "--demo-mode", "--demo-dark"],
                environment: [:],
                expectedEnabled: true,
                expectedForceDark: true
            ),
            ConfigParseCase(
                label: "--demo-dark alone implies demo mode and dark presentation",
                arguments: ["Laplace's Box", "--demo-dark"],
                environment: [:],
                expectedEnabled: true,
                expectedForceDark: true
            ),
            ConfigParseCase(
                label: "DROPTOP_DEMO_MODE=1 enables demo mode",
                arguments: ["Laplace's Box"],
                environment: ["DROPTOP_DEMO_MODE": "1"],
                expectedEnabled: true,
                expectedForceDark: false
            ),
            ConfigParseCase(
                label: "DROPTOP_DEMO_MODE=true and DROPTOP_DEMO_DARK=1 enables dark demo mode",
                arguments: ["Laplace's Box"],
                environment: ["DROPTOP_DEMO_MODE": "true", "DROPTOP_DEMO_DARK": "1"],
                expectedEnabled: true,
                expectedForceDark: true
            ),
            ConfigParseCase(
                label: "DROPTOP_DEMO_MODE=0 keeps demo mode off",
                arguments: ["Laplace's Box"],
                environment: ["DROPTOP_DEMO_MODE": "0", "DROPTOP_DEMO_DARK": "false"],
                expectedEnabled: false,
                expectedForceDark: false
            )
        ]
    )
    func parsesDemoModeConfiguration(_ scenario: ConfigParseCase) {
        let config = DemoModeConfiguration.parse(
            arguments: scenario.arguments,
            environment: scenario.environment
        )
        #expect(config.isEnabled == scenario.expectedEnabled)
        #expect(config.forceDarkMode == scenario.expectedForceDark)
    }

    @Test("Generates a deterministic, non-personal catalog with stable count, IDs, names, and payloads")
    func generatesDeterministicNonPersonalSeedCatalog() throws {
        let firstRun = DemoModeSeedCatalog.entries()
        let secondRun = DemoModeSeedCatalog.entries()

        #expect(firstRun == secondRun)
        #expect(firstRun.count == 4)
        #expect(firstRun.map(\.displayName) == [
            "Project-Brief.pdf",
            "App-Mockup.png",
            "Release-Notes.md",
            "Laplace's Box Docs"
        ])

        let forbiddenFragments = ["/Users/", "/home/", "~/", "@gmail.com", "Desktop/", "Documents/"]

        for entry in firstRun {
            for forbidden in forbiddenFragments {
                #expect(!entry.displayName.contains(forbidden))
            }

            switch entry.kind {
            case .file(let filename, let data):
                #expect(!filename.isEmpty)
                #expect(!filename.contains("/"))
                #expect(!data.isEmpty)
                if filename.hasSuffix(".pdf") {
                    #expect(String(decoding: data.prefix(5), as: UTF8.self) == "%PDF-")
                } else if filename.hasSuffix(".png") {
                    let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
                    #expect(Array(data.prefix(8)) == pngSignature)
                } else if filename.hasSuffix(".md") {
                    let text = try #require(String(data: data, encoding: .utf8))
                    for forbidden in forbiddenFragments {
                        #expect(!text.contains(forbidden))
                    }
                }

            case .webURL(let urlString, let title):
                let parsedURL = try #require(URL(string: urlString))
                #expect(parsedURL.scheme == "https")
                #expect(parsedURL.host == "example.com")
                #expect(urlString == "https://example.com/laplaces-box/docs")
                #expect(title == "Laplace's Box Docs")
                for forbidden in forbiddenFragments {
                    #expect(!urlString.contains(forbidden))
                }
            }
        }
    }

    @Test("Materializes deterministic demo files into an isolated staging directory without touching user paths")
    func materializesDemoFilesInIsolatedDirectory() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Droptop-DemoSeedTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let entries = DemoModeSeedCatalog.entries()
        let materialized = try DemoModeSeedCatalog.materializeFiles(from: entries, in: baseDir)

        #expect(materialized.count == entries.count)
        for item in materialized {
            switch item.entry.kind {
            case .file(let filename, let expectedData):
                let fileURL = try #require(item.fileURL)
                #expect(fileURL.lastPathComponent == filename)
                #expect(fileURL.deletingLastPathComponent().lastPathComponent == "DemoSeed")
                #expect(FileManager.default.fileExists(atPath: fileURL.path))
                let diskData = try Data(contentsOf: fileURL)
                #expect(diskData == expectedData)

            case .webURL:
                #expect(item.fileURL == nil)
            }
        }
    }
}

// MARK: - Shelf Theme Resolution, Saturation & Appearance Mapping

@Suite("Shelf Theme Resolution and Appearance Mapping")
@MainActor
struct ShelfThemeResolutionTests {
    private func srgbHSB(_ color: NSColor) -> (hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat)? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        srgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s, b, a)
    }

    @Test("All 50 explicit Dark themes resolve .darkAqua appearance, untinted NSGlassEffectView, and rich surface/accent palettes")
    func explicitDarkThemesResolveDarkAquaAndRichPalettes() throws {
        #expect(ShelfTheme.darkThemes.count == 50)

        for theme in ShelfTheme.darkThemes {
            let palette = theme.palette(variation: .identity, level: .off)

            #expect(!theme.isLightTheme)
            #expect(theme.preferredColorScheme == .dark)
            #expect(theme.nsAppearance?.name == .darkAqua)
            #expect(!palette.isSystemGlass)
            #expect(!palette.isLightTheme)
            #expect(palette.preferredColorScheme == .dark)
            #expect(palette.nsAppearance?.name == .darkAqua)
            // Keep NSGlassEffectView untinted so macOS 27 never desaturates inactive panels.
            #expect(palette.nsGlassTintColor == nil)

            let surfaceTint = try #require(palette.nsSurfaceTintColor)
            let surfaceHSB = try #require(srgbHSB(surfaceTint))
            #expect(surfaceHSB.alpha >= 0.70)
            #expect(surfaceHSB.brightness <= 0.40)

            let accentHSB = try #require(srgbHSB(palette.nsAccentColor))
            #expect(accentHSB.alpha >= 0.99)
            if theme.colorFamily != .neutral {
                #expect(surfaceHSB.saturation > 0.10)
                #expect(accentHSB.saturation > 0.35)
            }
        }
    }

    @Test("All 50 explicit Light themes resolve .aqua appearance, untinted NSGlassEffectView, and luminous pastel palettes")
    func explicitLightThemesResolveAquaAndLuminousPalettes() throws {
        #expect(ShelfTheme.lightThemes.count == 50)

        for theme in ShelfTheme.lightThemes {
            let palette = theme.palette(variation: .identity, level: .off)

            #expect(theme.isLightTheme)
            #expect(theme.preferredColorScheme == .light)
            #expect(theme.nsAppearance?.name == .aqua)
            #expect(!palette.isSystemGlass)
            #expect(palette.isLightTheme)
            #expect(palette.preferredColorScheme == .light)
            #expect(palette.nsAppearance?.name == .aqua)
            #expect(palette.nsGlassTintColor == nil)

            let surfaceTint = try #require(palette.nsSurfaceTintColor)
            let surfaceHSB = try #require(srgbHSB(surfaceTint))
            #expect(surfaceHSB.alpha >= 0.78)
            #expect(surfaceHSB.brightness >= 0.88)

            let accentHSB = try #require(srgbHSB(palette.nsAccentColor))
            #expect(accentHSB.alpha >= 0.99)
            if theme.colorFamily != .neutral {
                #expect(surfaceHSB.saturation > 0.03)
                #expect(accentHSB.saturation > 0.35)
            }
        }
    }

    @Test(
        "Random Dark and Random Light fallback concrete themes never collapse to monochrome System Glass",
        arguments: [true, false]
    )
    func randomDarkAndLightFallbacksStayThemed(_ isSystemDarkMode: Bool) throws {
        let darkFallback = ShelfTheme.randomDark.fallbackConcreteTheme(isSystemDarkMode: isSystemDarkMode)
        let darkPalette = darkFallback.palette()
        #expect(darkFallback != .systemGlass)
        #expect(!darkFallback.isRandomTheme)
        #expect(!darkFallback.isLightTheme)
        #expect(darkPalette.nsAppearance?.name == .darkAqua)
        #expect(try #require(darkPalette.nsSurfaceTintColor).alphaComponent >= 0.70)

        let lightFallback = ShelfTheme.randomLight.fallbackConcreteTheme(isSystemDarkMode: isSystemDarkMode)
        let lightPalette = lightFallback.palette()
        #expect(lightFallback != .systemGlass)
        #expect(!lightFallback.isRandomTheme)
        #expect(lightFallback.isLightTheme)
        #expect(lightPalette.nsAppearance?.name == .aqua)
        #expect(try #require(lightPalette.nsSurfaceTintColor).alphaComponent >= 0.78)
    }

    @Test("Random Dark and Random Light assign distinct themed shelves with matching appearances across concurrent shelves")
    func randomDarkAndLightAssignDistinctThemedShelves() throws {
        let darkPicker = ShelfThemeRandomPicker()
        var darkAssigned: [ShelfTheme] = []
        for _ in 0..<8 {
            let picked = darkPicker.pickTheme(
                for: .randomDark,
                activeThemes: darkAssigned,
                isSystemDarkMode: false
            )
            #expect(!picked.isRandomTheme)
            #expect(picked != .systemGlass)
            #expect(!picked.isLightTheme)
            let palette = picked.palette()
            #expect(palette.nsAppearance?.name == .darkAqua)
            #expect(palette.nsGlassTintColor == nil)
            #expect(try #require(palette.nsSurfaceTintColor).alphaComponent >= 0.70)
            darkAssigned.append(picked)
        }
        #expect(Set(darkAssigned).count == 8)
        #expect(Set(darkAssigned.map(\.colorFamily)).count == 8)

        let lightPicker = ShelfThemeRandomPicker()
        var lightAssigned: [ShelfTheme] = []
        for _ in 0..<8 {
            let picked = lightPicker.pickTheme(
                for: .randomLight,
                activeThemes: lightAssigned,
                isSystemDarkMode: true
            )
            #expect(!picked.isRandomTheme)
            #expect(picked != .systemGlass)
            #expect(picked.isLightTheme)
            let palette = picked.palette()
            #expect(palette.nsAppearance?.name == .aqua)
            #expect(palette.nsGlassTintColor == nil)
            #expect(try #require(palette.nsSurfaceTintColor).alphaComponent >= 0.78)
            lightAssigned.append(picked)
        }
        #expect(Set(lightAssigned).count == 8)
        #expect(Set(lightAssigned.map(\.colorFamily)).count == 8)
    }

    @Test("Color variation levels preserve explicit surface tints and keep NSGlassEffectView untinted across Dark, Light, and System Glass")
    func colorVariationPreservesAppearanceAndInactiveInvariantSurfaceTints() throws {
        let representativeThemes: [(ShelfTheme, NSAppearance.Name?)] = [
            (.emeraldNight, .darkAqua),
            (.cobaltSteel, .darkAqua),
            (.amberGlow, .darkAqua),
            (.crimsonVelvet, .darkAqua),
            (.skyGlass, .aqua),
            (.mintCream, .aqua),
            (.rosePetal, .aqua),
            (.lavenderCream, .aqua)
        ]

        let sampleVariation = ShelfColorVariation.paletteVariants[0]
        for (theme, expectedAppearance) in representativeThemes {
            for level in ColorVariationLevel.allCases {
                let palette = theme.palette(variation: sampleVariation, level: level)
                #expect(palette.nsAppearance?.name == expectedAppearance)
                #expect(palette.nsGlassTintColor == nil)
                #expect(palette.nsSurfaceTintColor != nil)
            }
        }

        let untintedGlass = ShelfTheme.systemGlass.palette(variation: .identity, level: .off)
        #expect(untintedGlass.isSystemGlass)
        #expect(untintedGlass.nsAppearance == nil)
        #expect(untintedGlass.nsGlassTintColor == nil)
        #expect(untintedGlass.nsSurfaceTintColor == nil)

        let variedGlass = ShelfTheme.systemGlass.palette(variation: sampleVariation, level: .high)
        #expect(variedGlass.isSystemGlass)
        #expect(variedGlass.nsGlassTintColor == nil)
        #expect(try #require(variedGlass.nsSurfaceTintColor).alphaComponent > 0.20)
    }
}
