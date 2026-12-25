import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Finder Selection Policy & AppleEvents Error Mapping

/// Categorized errors produced while querying Finder's current selection via AppleEvents.
nonisolated enum FinderSelectionError: Error, Equatable, Sendable {
    case finderNotRunning
    case automationPermissionDenied(code: Int, message: String?)
    case scriptExecutionFailed(code: Int?, message: String?)

    var isPermissionDenied: Bool {
        if case .automationPermissionDenied = self { return true }
        return false
    }
}

/// Pure, actor-independent outcome of reading Finder's current selection.
nonisolated enum FinderSelectionOutcome: Equatable, Sendable {
    case items([URL])
    case emptySelection
    case failure(FinderSelectionError)
}

/// Pure parsing, deduplication, error mapping, and alert copy for Send Finder Selection.
nonisolated enum FinderSelectionPolicy {
    /// macOS AppleEvents authorization denied (`errAEEventNotPermitted`).
    static let automationPermissionDeniedErrorCode: Int = -1743

    /// AppleEvents error codes indicating Finder is not currently running (`procNotFound` / LaunchServices).
    static let targetNotRunningErrorCodes: Set<Int> = [-600, -10810]

    static let finderBundleIdentifier = "com.apple.finder"

    static let automationPrivacySettingsURLString =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"

    static var automationPrivacySettingsURL: URL {
        URL(string: automationPrivacySettingsURLString)!
    }

    /// AppleScript returning POSIX paths for Finder's current selection.
    /// Uses per-item `try ... as alias` so virtual non-file Finder entries never abort valid files,
    /// and never activates or focuses Finder.
    static let finderSelectionAppleScript = """
    tell application "Finder"
        set selectedItems to selection
        set outputPaths to {}
        repeat with anItem in selectedItems
            try
                set end of outputPaths to POSIX path of (anItem as alias)
            end try
        end repeat
        return outputPaths
    end tell
    """

    /// Parses raw POSIX paths or `file://` URL strings into standardized, existing, readable file URLs,
    /// deduplicated while preserving original order.
    static func parseRawPaths(
        _ rawEntries: [String],
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        isReadable: (URL) -> Bool = { FileManager.default.isReadableFile(atPath: $0.path) }
    ) -> [URL] {
        var resolved: [URL] = []
        var seenPaths = Set<String>()
        resolved.reserveCapacity(rawEntries.count)

        for raw in rawEntries {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let candidateURL: URL?
            if trimmed.lowercased().hasPrefix("file://") {
                if let parsed = URL(string: trimmed), parsed.isFileURL {
                    candidateURL = parsed
                } else {
                    candidateURL = nil
                }
            } else if trimmed.hasPrefix("/") {
                candidateURL = URL(fileURLWithPath: trimmed)
            } else {
                candidateURL = nil
            }

            guard let candidateURL else { continue }
            let standardized = candidateURL.standardizedFileURL
            guard !standardized.path.isEmpty,
                  fileExists(standardized),
                  isReadable(standardized) else {
                continue
            }

            if seenPaths.insert(standardized.path).inserted {
                resolved.append(standardized)
            }
        }

        return resolved
    }

    static func classifyOutcome(
        rawPaths: [String],
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        isReadable: (URL) -> Bool = { FileManager.default.isReadableFile(atPath: $0.path) }
    ) -> FinderSelectionOutcome {
        let urls = parseRawPaths(rawPaths, fileExists: fileExists, isReadable: isReadable)
        return urls.isEmpty ? .emptySelection : .items(urls)
    }

    static func classifyAppleScriptError(
        errorCode: Int?,
        errorMessage: String?
    ) -> FinderSelectionError {
        let cleanedMessage = errorMessage?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyMessage = (cleanedMessage?.isEmpty == false) ? cleanedMessage : nil

        if errorCode == automationPermissionDeniedErrorCode {
            return .automationPermissionDenied(
                code: automationPermissionDeniedErrorCode,
                message: nonEmptyMessage
            )
        }

        if let lower = nonEmptyMessage?.lowercased(),
           lower.contains("not authorized to send apple events")
            || lower.contains("errAEEventNotPermitted".lowercased()) {
            return .automationPermissionDenied(
                code: errorCode ?? automationPermissionDeniedErrorCode,
                message: nonEmptyMessage
            )
        }

        if let errorCode, targetNotRunningErrorCodes.contains(errorCode) {
            return .finderNotRunning
        }

        return .scriptExecutionFailed(code: errorCode, message: nonEmptyMessage)
    }

    static func automationDeniedAlertContent() -> (
        title: String,
        message: String,
        openSettingsButtonTitle: String
    ) {
        (
            title: "Automation Access Needed",
            message: "Laplace's Box needs Automation access to Finder to read your selected files. Enable Finder under System Settings → Privacy & Security → Automation.",
            openSettingsButtonTitle: "Open Automation Settings"
        )
    }
}

// MARK: - Global Hotkey Conflict Validation

/// Pure validation policy preventing Laplace's Box's global hotkeys from colliding with each other.
nonisolated enum HotkeyConflictPolicy {
    nonisolated enum ValidationResult: Equatable, Sendable {
        case valid(HotkeyShortcut)
        case invalidShortcut
        case conflictsWithOtherShortcut(otherLabel: String, shortcutDisplay: String)
    }

    /// Fallback Finder Selection shortcut if the user reassigned the primary hotkey to `⌥⇧F`.
    static let fallbackFinderSelectionShortcut = HotkeyShortcut(
        keyCode: HotkeyShortcut.defaultFinderSelectionKeyCode,
        modifiers: [.option, .control]
    )

    static func validate(
        candidate: HotkeyShortcut,
        against otherShortcut: HotkeyShortcut,
        otherLabel: String
    ) -> ValidationResult {
        guard candidate.isValid else {
            return .invalidShortcut
        }
        if candidate == otherShortcut {
            return .conflictsWithOtherShortcut(
                otherLabel: otherLabel,
                shortcutDisplay: candidate.displayString
            )
        }
        return .valid(candidate)
    }

    static func conflictMessage(for result: ValidationResult) -> String? {
        switch result {
        case .valid:
            return nil
        case .invalidShortcut:
            return "Choose a shortcut that includes at least one modifier key."
        case .conflictsWithOtherShortcut(let otherLabel, let shortcutDisplay):
            return "Shortcut \(shortcutDisplay) is already used by \(otherLabel)."
        }
    }

    /// Resolves a guaranteed non-colliding Finder Selection shortcut on launch or load.
    static func resolveNonCollidingFinderShortcut(
        loaded: HotkeyShortcut,
        primaryShortcut: HotkeyShortcut
    ) -> HotkeyShortcut {
        if loaded.isValid && loaded != primaryShortcut {
            return loaded
        }
        let defaultFinder = HotkeyShortcut.defaultFinderSelectionShortcut
        if defaultFinder != primaryShortcut {
            return defaultFinder
        }
        return fallbackFinderSelectionShortcut
    }
}

// MARK: - macOS Services Pasteboard Policy

/// Pure payload representation extracted from a macOS Services pasteboard.
nonisolated enum ServicesPayload: Equatable, Sendable {
    case fileURLs([URL])
    case webURL(url: URL, title: String?)
    case text(plain: String, rtfData: Data?)
}

/// Pure result of resolving a macOS Services pasteboard.
nonisolated enum ServicesResolutionResult: Equatable, Sendable {
    case resolved([ServicesPayload])
    case unsupportedOrEmpty(errorMessage: String)
}

/// Pure, actor-independent resolver for `NSServices` pasteboard contents
/// (`public.file-url`, `public.url`, `public.utf8-plain-text`).
nonisolated enum ServicesPasteboardPolicy {
    static let emptyPasteboardErrorMessage =
        "No supported files, links, or text were provided to Laplace's Box."

    static let supportedWebSchemes: Set<String> = ["http", "https", "mailto", "ftp", "ftps"]

    static func resolve(
        fileURLStrings: [String],
        urlStrings: [String],
        urlTitle: String? = nil,
        plainText: String? = nil,
        rtfData: Data? = nil,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        isReadable: (URL) -> Bool = { FileManager.default.isReadableFile(atPath: $0.path) }
    ) -> ServicesResolutionResult {
        // 1. Direct file URLs take priority (Finder / file-sending apps).
        let validFiles = FinderSelectionPolicy.parseRawPaths(
            fileURLStrings,
            fileExists: fileExists,
            isReadable: isReadable
        )
        if !validFiles.isEmpty {
            return .resolved([.fileURLs(validFiles)])
        }

        // 2. Web / supported non-file URLs (`public.url`). Never smuggle `file://` URLs here.
        var webPayloads: [ServicesPayload] = []
        var seenWebURLs = Set<String>()
        let cleanedTitle = urlTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = (cleanedTitle?.isEmpty == false) ? cleanedTitle : nil

        for rawURL in urlStrings {
            let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let parsed = URL(string: trimmed),
                  !parsed.isFileURL,
                  isSupportedWebURL(parsed) else {
                continue
            }
            if seenWebURLs.insert(parsed.absoluteString).inserted {
                let assignedTitle = (webPayloads.isEmpty && urlStrings.count == 1) ? effectiveTitle : nil
                webPayloads.append(.webURL(url: parsed, title: assignedTitle))
            }
        }
        if !webPayloads.isEmpty {
            return .resolved(webPayloads)
        }

        // 3. Plain text / RTF (`public.utf8-plain-text`). Promote single HTTP(S) URLs to `.webURL`.
        if let plainText {
            let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if let singleURL = singleWebURL(from: trimmed) {
                    return .resolved([.webURL(url: singleURL, title: effectiveTitle)])
                }
                return .resolved([.text(plain: plainText, rtfData: rtfData)])
            }
        }

        return .unsupportedOrEmpty(errorMessage: emptyPasteboardErrorMessage)
    }

    static func isSupportedWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return supportedWebSchemes.contains(scheme)
    }

    static func singleWebURL(from trimmed: String) -> URL? {
        guard !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}

// MARK: - Unified External Shelf Target & AppIntents Policies

/// Pure snapshot of an open shelf used to resolve external ingestion and Shortcuts queries.
nonisolated struct ShelfLookupDescriptor: Equatable, Hashable, Sendable {
    let id: UUID
    let displayTitle: String
    let isVisible: Bool
    let isManuallyHidden: Bool
    let isSuppressedByFullscreenBlacklist: Bool
    let isDismissing: Bool
    let isAutoHidden: Bool
    let lastActiveAt: Date
    let itemCount: Int

    var isActiveVisibleCandidate: Bool {
        !isDismissing && isVisible && !isManuallyHidden && !isSuppressedByFullscreenBlacklist
    }
}

/// Target strategy for external item ingestion (Finder selection, Services, Shortcuts).
nonisolated enum ExternalShelfTargetMode: Equatable, Sendable {
    /// Match `preferredShelfName` if open (case-insensitive trimmed); otherwise target the most
    /// recently active visible non-hidden shelf, or create a new shelf if none exists.
    case matchNamedOrMostRecentVisibleOrCreate
    /// Always create a new manual shelf for the incoming items.
    case alwaysCreateNewShelf
}

/// Deterministic decision returned by `ExternalShelfTargetPolicy`.
nonisolated enum ExternalShelfTargetResolution: Equatable, Sendable {
    case existingShelf(id: UUID, matchedByName: Bool)
    case createNewShelf(requestedCustomTitle: String?)
}

/// Pure shelf-lookup and target-routing policy shared by Finder selection, Services, and AppIntents.
nonisolated enum ExternalShelfTargetPolicy {
    static func normalizedShelfName(_ raw: String?) -> String? {
        ShelfTitleFormatter.normalizedCustomTitle(raw)
    }

    /// Finds the best open shelf whose `displayTitle` matches `rawName` (case-insensitive, trimmed).
    /// Prefers visible non-hidden shelves and breaks ties by most recent activity (`lastActiveAt`).
    static func matchShelfID(
        named rawName: String?,
        in shelves: [ShelfLookupDescriptor]
    ) -> UUID? {
        guard let target = normalizedShelfName(rawName) else { return nil }
        let matches = shelves.enumerated().filter { _, shelf in
            guard !shelf.isDismissing else { return false }
            let candidate = normalizedShelfName(shelf.displayTitle) ?? shelf.displayTitle
            return candidate.localizedCaseInsensitiveCompare(target) == .orderedSame
        }
        guard !matches.isEmpty else { return nil }

        let best = matches.max { lhs, rhs in
            if lhs.element.isActiveVisibleCandidate != rhs.element.isActiveVisibleCandidate {
                return !lhs.element.isActiveVisibleCandidate && rhs.element.isActiveVisibleCandidate
            }
            if lhs.element.lastActiveAt != rhs.element.lastActiveAt {
                return lhs.element.lastActiveAt < rhs.element.lastActiveAt
            }
            return lhs.offset < rhs.offset
        }
        return best?.element.id
    }

    /// Resolves which shelf should receive externally ingested items.
    static func resolveIngestionTarget(
        preferredShelfName: String?,
        targetMode: ExternalShelfTargetMode = .matchNamedOrMostRecentVisibleOrCreate,
        shelves: [ShelfLookupDescriptor]
    ) -> ExternalShelfTargetResolution {
        let cleanedName = normalizedShelfName(preferredShelfName)

        if targetMode == .alwaysCreateNewShelf {
            return .createNewShelf(requestedCustomTitle: cleanedName)
        }

        if let matchedID = matchShelfID(named: cleanedName, in: shelves) {
            return .existingShelf(id: matchedID, matchedByName: true)
        }

        let activeVisible = shelves.enumerated().filter { $0.element.isActiveVisibleCandidate }
        if let mostRecent = activeVisible.max(by: { lhs, rhs in
            if lhs.element.lastActiveAt != rhs.element.lastActiveAt {
                return lhs.element.lastActiveAt < rhs.element.lastActiveAt
            }
            return lhs.offset < rhs.offset
        }) {
            return .existingShelf(id: mostRecent.element.id, matchedByName: false)
        }

        return .createNewShelf(requestedCustomTitle: cleanedName)
    }

    /// Resolves which open shelves `GetShelfItemsIntent` should read from.
    /// - When `shelfName` is `nil` or blank: returns all non-dismissing open shelves in order.
    /// - When `shelfName` is provided: returns all non-dismissing shelves whose `displayTitle`
    ///   matches case-insensitively after trimming (empty array when no shelf matches).
    static func resolveQueryShelfIDs(
        shelfName rawName: String?,
        in shelves: [ShelfLookupDescriptor]
    ) -> [UUID] {
        let openShelves = shelves.filter { !$0.isDismissing }
        guard let target = normalizedShelfName(rawName) else {
            return openShelves.map(\.id)
        }
        return openShelves.compactMap { shelf in
            let candidate = normalizedShelfName(shelf.displayTitle) ?? shelf.displayTitle
            return candidate.localizedCaseInsensitiveCompare(target) == .orderedSame ? shelf.id : nil
        }
    }
}

/// Pure file-export item descriptor for `GetShelfItemsIntent` filtering tests.
nonisolated struct ShelfFileExportCandidate: Equatable, Sendable {
    let fileURL: URL?
    let displayName: String
}

/// Sendable snapshot returned from `ShelfManager.fileItemsForIntent(shelfName:)`.
nonisolated struct ShelfFileQueryResult: Equatable, Sendable {
    let fileURLs: [URL]
    let matchedShelfTitle: String?
    let openShelfCount: Int
}

/// Pure filtering, staging filename sanitization, and dialog formatting for `AppIntents`.
nonisolated enum AppIntentsPolicy {
    /// Extracts existing file-backed URLs in shelf order, skipping web URLs, text snippets,
    /// in-memory images, and missing files, deduplicating by standardized path.
    static func filterExistingFileURLs(
        from candidates: [ShelfFileExportCandidate],
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> [URL] {
        var urls: [URL] = []
        var seenPaths = Set<String>()
        for candidate in candidates {
            guard let rawURL = candidate.fileURL, rawURL.isFileURL else { continue }
            let standardized = rawURL.standardizedFileURL
            guard fileExists(standardized) else { continue }
            if seenPaths.insert(standardized.path).inserted {
                urls.append(standardized)
            }
        }
        return urls
    }

    /// Sanitizes an incoming `IntentFile.filename` for safe staging inside a temporary directory.
    static func sanitizedStagedFilename(
        _ rawFilename: String,
        fallbackExtension: String? = nil
    ) -> String {
        let lastComponent = (rawFilename as NSString).lastPathComponent
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let stripped = lastComponent
            .components(separatedBy: invalid)
            .joined(separator: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = stripped
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")

        var safeName = String(collapsed.prefix(120))
        while safeName.hasPrefix(".") {
            safeName.removeFirst()
        }
        safeName = safeName.trimmingCharacters(in: .whitespacesAndNewlines)

        if safeName.isEmpty {
            safeName = "Shared File"
        }

        let currentExt = (safeName as NSString).pathExtension
        if currentExt.isEmpty,
           let ext = fallbackExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n")),
           !ext.isEmpty {
            safeName += ".\(ext)"
        }
        return safeName
    }

    static func addFilesDialog(
        addedCount: Int,
        duplicateCount: Int,
        shelfTitle: String,
        createdNewShelf: Bool
    ) -> String {
        if addedCount <= 0 {
            if duplicateCount > 0 {
                return duplicateCount == 1
                    ? "That file is already on \(shelfTitle)."
                    : "Those files are already on \(shelfTitle)."
            }
            return "No readable files were added to Laplace's Box."
        }

        let fileNoun = addedCount == 1 ? "1 file" : "\(addedCount) files"
        if createdNewShelf {
            return "Added \(fileNoun) to new shelf \(shelfTitle)."
        }
        return "Added \(fileNoun) to \(shelfTitle)."
    }

    static func getItemsDialog(
        fileCount: Int,
        requestedShelfName: String?,
        matchedShelfTitle: String?,
        openShelfCount: Int
    ) -> String {
        if let cleanedRequested = ExternalShelfTargetPolicy.normalizedShelfName(requestedShelfName),
           matchedShelfTitle == nil {
            return "No open shelf named \"\(cleanedRequested)\" was found."
        }

        if fileCount <= 0 {
            if let matchedShelfTitle {
                return "No files on \(matchedShelfTitle)."
            }
            if openShelfCount <= 0 {
                return "No shelves are currently open in Laplace's Box."
            }
            return "No files are currently on any open shelf."
        }

        let fileNoun = fileCount == 1 ? "1 file" : "\(fileCount) files"
        if let matchedShelfTitle {
            return "Found \(fileNoun) on \(matchedShelfTitle)."
        }
        if openShelfCount == 1 {
            return "Found \(fileNoun) on 1 open shelf."
        }
        return "Found \(fileNoun) across \(openShelfCount) open shelves."
    }
}
