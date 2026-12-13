import AppKit
import Foundation

// MARK: - Pure Nonisolated Archive Planning & Async Worker

nonisolated enum ShelfArchiveError: Error, Equatable, Sendable {
    case sourceMissing(String)
    case zipLaunchFailed(String)
    case zipProcessFailed(status: Int32)
    case archiveNotProduced(String)
}

nonisolated enum ShelfArchiveInputSource: Equatable, Hashable, Sendable {
    case fileURL(URL, isDirectory: Bool, isTemporaryCopy: Bool)
    case exportedPayload(data: Data, suggestedFilename: String)
}

nonisolated struct ShelfArchiveInput: Equatable, Hashable, Sendable {
    let source: ShelfArchiveInputSource
    let preferredDestinationDirectory: URL?
    let fallbackStagingDirectory: URL

    init(
        source: ShelfArchiveInputSource,
        preferredDestinationDirectory: URL? = nil,
        fallbackStagingDirectory: URL
    ) {
        self.source = source
        self.preferredDestinationDirectory = preferredDestinationDirectory
        self.fallbackStagingDirectory = fallbackStagingDirectory
    }
}

nonisolated struct ShelfArchivePlan: Equatable, Hashable, Sendable {
    let archiveBaseName: String
    let destinationDirectory: URL
    let destinationURL: URL
    let isTemporaryArchive: Bool
}

nonisolated struct ShelfArchiveResult: Equatable, Hashable, Sendable {
    let archiveURL: URL
    let isTemporaryCopy: Bool
}

/// Pure, actor-independent planner for collision-safe ZIP output naming, destination selection,
/// `/usr/bin/zip` arguments, and copyable POSIX/URL path resolution.
nonisolated enum ShelfArchivePlanner {
    static let defaultBaseName = "Archive"

    static func sanitizedArchiveBaseName(for rawName: String, stripPathExtension: Bool) -> String {
        var candidate = rawName.trimmingCharacters(in: .whitespacesAndNewlines)

        while candidate.lowercased().hasSuffix(".zip") {
            candidate = String(candidate.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if stripPathExtension, !candidate.isEmpty {
            let hasLeadingDot = candidate.hasPrefix(".")
            let hasInnerDot: Bool
            if hasLeadingDot {
                let tail = candidate.dropFirst()
                hasInnerDot = tail.contains(".")
            } else {
                hasInnerDot = candidate.contains(".")
            }

            if hasInnerDot {
                let stripped = (candidate as NSString).deletingPathExtension
                if !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    candidate = stripped
                }
            }
        }

        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let replaced = candidate
            .components(separatedBy: invalid)
            .joined(separator: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var collapsed = replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")

        while collapsed.hasPrefix(".") {
            collapsed.removeFirst()
        }
        collapsed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)

        let limited = String(collapsed.prefix(64)).trimmingCharacters(in: .whitespacesAndNewlines)
        return limited.isEmpty ? defaultBaseName : limited
    }

    static func collisionSafeArchiveURL(
        baseName: String,
        in directory: URL,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        let cleanBase = sanitizedArchiveBaseName(for: baseName, stripPathExtension: false)
        let firstCandidate = directory.appendingPathComponent("\(cleanBase).zip", isDirectory: false)
        if !fileExists(firstCandidate) {
            return firstCandidate
        }

        for suffix in 2...9999 {
            let candidate = directory.appendingPathComponent("\(cleanBase) \(suffix).zip", isDirectory: false)
            if !fileExists(candidate) {
                return candidate
            }
        }

        let uniqueToken = String(UUID().uuidString.prefix(8))
        return directory.appendingPathComponent("\(cleanBase) \(uniqueToken).zip", isDirectory: false)
    }

    static func preparePlan(
        for input: ShelfArchiveInput,
        isDirectoryWritable: (URL) -> Bool = { FileManager.default.isWritableFile(atPath: $0.path) },
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> ShelfArchivePlan {
        let baseName: String
        let destinationDirectory: URL
        let isTemporaryArchive: Bool

        switch input.source {
        case .fileURL(let url, let isDirectory, let isTemporaryCopy):
            let standardized = url.standardizedFileURL
            baseName = sanitizedArchiveBaseName(
                for: standardized.lastPathComponent,
                stripPathExtension: !isDirectory
            )
            let preferredDir = (input.preferredDestinationDirectory ?? standardized.deletingLastPathComponent())
                .standardizedFileURL
            if !isTemporaryCopy && isDirectoryWritable(preferredDir) {
                destinationDirectory = preferredDir
                isTemporaryArchive = false
            } else {
                destinationDirectory = input.fallbackStagingDirectory.standardizedFileURL
                isTemporaryArchive = true
            }

        case .exportedPayload(_, let suggestedFilename):
            baseName = sanitizedArchiveBaseName(
                for: suggestedFilename,
                stripPathExtension: true
            )
            destinationDirectory = input.fallbackStagingDirectory.standardizedFileURL
            isTemporaryArchive = true
        }

        let destinationURL = collisionSafeArchiveURL(
            baseName: baseName,
            in: destinationDirectory,
            fileExists: fileExists
        )

        return ShelfArchivePlan(
            archiveBaseName: baseName,
            destinationDirectory: destinationDirectory,
            destinationURL: destinationURL,
            isTemporaryArchive: isTemporaryArchive
        )
    }

    static func zipArguments(archivePath: String, sourceName: String) -> [String] {
        let safeSource = sourceName.hasPrefix("-") ? "./\(sourceName)" : sourceName
        return ["-r", "-q", "-y", archivePath, safeSource]
    }

    static func copyablePathString(fileURL: URL?, webURL: URL?) -> String? {
        if let fileURL {
            return fileURL.standardizedFileURL.path
        }
        if let webURL {
            return webURL.absoluteString
        }
        return nil
    }
}

/// Off-`@MainActor` asynchronous ZIP compression worker backed by `/usr/bin/zip`.
nonisolated enum ShelfArchiveWorker {
    static func compress(_ input: ShelfArchiveInput) async throws -> ShelfArchiveResult {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()

            let plan = ShelfArchivePlanner.preparePlan(for: input)
            let fm = FileManager.default
            let dirAttributes: [FileAttributeKey: Any]? = plan.isTemporaryArchive
                ? [.posixPermissions: 0o700]
                : nil
            try fm.createDirectory(
                at: plan.destinationDirectory,
                withIntermediateDirectories: true,
                attributes: dirAttributes
            )

            // Re-resolve collision-safe path immediately before launching `/usr/bin/zip`.
            let destinationURL = ShelfArchivePlanner.collisionSafeArchiveURL(
                baseName: plan.archiveBaseName,
                in: plan.destinationDirectory
            )

            let workingDirectory: URL
            let sourceName: String
            var ephemeralWorkDirectory: URL?

            switch input.source {
            case .fileURL(let url, _, _):
                let standardized = url.standardizedFileURL
                guard fm.fileExists(atPath: standardized.path) else {
                    throw ShelfArchiveError.sourceMissing(standardized.path)
                }
                workingDirectory = standardized.deletingLastPathComponent()
                sourceName = standardized.lastPathComponent

            case .exportedPayload(let data, let suggestedFilename):
                let tempDir = fm.temporaryDirectory.appendingPathComponent(
                    "Droptop-Zip-\(UUID().uuidString)",
                    isDirectory: true
                )
                try fm.createDirectory(
                    at: tempDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                ephemeralWorkDirectory = tempDir

                let sanitizedName = sanitizeExportFilename(suggestedFilename)
                let stagedFileURL = tempDir.appendingPathComponent(sanitizedName, isDirectory: false)
                try data.write(to: stagedFileURL, options: .atomic)

                workingDirectory = tempDir
                sourceName = sanitizedName
            }

            defer {
                if let ephemeralWorkDirectory {
                    try? FileManager.default.removeItem(at: ephemeralWorkDirectory)
                }
            }

            try Task.checkCancellation()

            let arguments = ShelfArchivePlanner.zipArguments(
                archivePath: destinationURL.path,
                sourceName: sourceName
            )

            do {
                try await runZipProcess(workingDirectory: workingDirectory, arguments: arguments)
            } catch {
                try? fm.removeItem(at: destinationURL)
                throw error
            }

            if Task.isCancelled {
                try? fm.removeItem(at: destinationURL)
                throw CancellationError()
            }

            guard fm.fileExists(atPath: destinationURL.path) else {
                throw ShelfArchiveError.archiveNotProduced(destinationURL.path)
            }

            return ShelfArchiveResult(
                archiveURL: destinationURL,
                isTemporaryCopy: plan.isTemporaryArchive
            )
        }.value
    }

    private static func sanitizeExportFilename(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Item.dat" : cleaned
    }

    private static func runZipProcess(workingDirectory: URL, arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.currentDirectoryURL = workingDirectory
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice

            // Captures only `continuation` (Sendable) to stay strictly data-race free.
            process.terminationHandler = { terminated in
                if terminated.terminationStatus == 0 {
                    continuation.resume(returning: ())
                } else {
                    continuation.resume(
                        throwing: ShelfArchiveError.zipProcessFailed(status: terminated.terminationStatus)
                    )
                }
            }

            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(
                    throwing: ShelfArchiveError.zipLaunchFailed(error.localizedDescription)
                )
            }
        }
    }
}

// MARK: - @MainActor Item Actions & Native Sharing

extension ShelfItem {
    var copyablePathString: String? {
        ShelfArchivePlanner.copyablePathString(fileURL: fileURL, webURL: webURL)
    }

    @discardableResult
    func copyPathToGeneralPasteboard(pasteboard: NSPasteboard = .general) -> Bool {
        guard let pathString = copyablePathString else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(pathString, forType: .string)
    }

    func makeArchiveInput(fallbackStagingDirectory: URL) -> ShelfArchiveInput? {
        switch kind {
        case .file(let url, let isTemp):
            return ShelfArchiveInput(
                source: .fileURL(url.standardizedFileURL, isDirectory: false, isTemporaryCopy: isTemp),
                fallbackStagingDirectory: fallbackStagingDirectory
            )
        case .folder(let url, let isTemp):
            return ShelfArchiveInput(
                source: .fileURL(url.standardizedFileURL, isDirectory: true, isTemporaryCopy: isTemp),
                fallbackStagingDirectory: fallbackStagingDirectory
            )
        case .image, .webURL, .text:
            guard let data = try? ShelfItem.exportPayloadData(for: kind), !data.isEmpty else {
                return nil
            }
            return ShelfArchiveInput(
                source: .exportedPayload(data: data, suggestedFilename: suggestedExportFilename),
                fallbackStagingDirectory: fallbackStagingDirectory
            )
        }
    }

    var shareableItems: [Any] {
        switch kind {
        case .file(let url, _), .folder(let url, _):
            return [url]
        case .webURL(let url, _):
            return [url]
        case .text(let plain, _, _):
            return plain.isEmpty ? [] : [plain]
        case .image(let data, _, _):
            if let image = NSImage(data: data) {
                return [image]
            }
            return []
        }
    }
}

@MainActor
enum ShelfItemArchiveAction {
    static func compressItem(_ item: ShelfItem, shelfID: UUID) {
        let liveStore = ShelfManager.shared?.shelves.first(where: { $0.id == shelfID })?.store
        let fallbackStaging = liveStore?.stagingDirectory
            ?? ShelfStore.rootStagingDirectory.appendingPathComponent("Archives", isDirectory: true)
        guard let input = item.makeArchiveInput(fallbackStagingDirectory: fallbackStaging) else {
            return
        }

        Task { @MainActor in
            do {
                let result = try await ShelfArchiveWorker.compress(input)
                let activeStore = ShelfManager.shared?.shelves.first(where: { $0.id == shelfID })?.store
                if let activeStore {
                    let archiveItem = ShelfItem.fromFileURL(
                        result.archiveURL,
                        isTemporaryCopy: result.isTemporaryCopy
                    )
                    activeStore.add(archiveItem)
                }
                if !result.isTemporaryCopy || activeStore == nil {
                    NSWorkspace.shared.activateFileViewerSelecting([result.archiveURL])
                }
            } catch {
                // Non-blocking: ignore cancellation or compression failure without stalling UI.
            }
        }
    }
}

/// Presents native macOS `NSSharingServicePicker` anchored to a shelf row while preventing
/// Auto-Hide from unexpectedly collapsing or dismissing the shelf during menu/share interactions.
@MainActor
final class ShelfSharingCoordinator: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    static let shared = ShelfSharingCoordinator()

    private var activeContextMenuShelfIDs: Set<UUID> = []
    private var activeSharingShelfIDs: Set<UUID> = []
    private var activePicker: NSSharingServicePicker?
    private var activeSharingShelfID: UUID?
    private weak var activeSourceWindow: NSWindow?
    private var safetyReleaseTask: Task<Void, Never>?

    func isInteractionActive(forShelfID shelfID: UUID) -> Bool {
        activeContextMenuShelfIDs.contains(shelfID) || activeSharingShelfIDs.contains(shelfID)
    }

    func beginContextMenu(forShelfID shelfID: UUID) {
        activeContextMenuShelfIDs.insert(shelfID)
    }

    func endContextMenu(forShelfID shelfID: UUID) {
        activeContextMenuShelfIDs.remove(shelfID)
        if !isInteractionActive(forShelfID: shelfID) {
            ShelfManager.shared?.reconcileAutoHideForExpandedShelves()
        }
    }

    func reserveSharingSession(forShelfID shelfID: UUID) {
        activeSharingShelfIDs.insert(shelfID)
    }

    func clearState(forShelfID shelfID: UUID) {
        activeContextMenuShelfIDs.remove(shelfID)
        activeSharingShelfIDs.remove(shelfID)
        if activeSharingShelfID == shelfID {
            safetyReleaseTask?.cancel()
            safetyReleaseTask = nil
            activePicker = nil
            activeSourceWindow = nil
            activeSharingShelfID = nil
        }
    }

    func clearAll() {
        safetyReleaseTask?.cancel()
        safetyReleaseTask = nil
        activeContextMenuShelfIDs.removeAll()
        activeSharingShelfIDs.removeAll()
        activePicker = nil
        activeSourceWindow = nil
        activeSharingShelfID = nil
    }

    func presentSharePicker(
        for item: ShelfItem,
        shelfID: UUID,
        anchorView: NSView,
        anchorRect: NSRect
    ) {
        let shareItems = item.shareableItems
        guard let window = anchorView.window, window.isVisible, !shareItems.isEmpty else {
            finishSharingSession(for: shelfID)
            return
        }

        safetyReleaseTask?.cancel()
        safetyReleaseTask = nil

        activeSharingShelfIDs.insert(shelfID)
        activeSharingShelfID = shelfID
        activeSourceWindow = window

        let screen = window.screen ?? NSScreen.screens.first
        let preferredEdge: NSRectEdge = (screen != nil && window.frame.midX > screen!.visibleFrame.midX)
            ? .minX
            : .maxX

        let picker = NSSharingServicePicker(items: shareItems)
        picker.delegate = self
        activePicker = picker
        picker.show(relativeTo: anchorRect, of: anchorView, preferredEdge: preferredEdge)
    }

    // MARK: - NSSharingServicePickerDelegate

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        delegateFor sharingService: NSSharingService
    ) -> (any NSSharingServiceDelegate)? {
        self
    }

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        didChoose service: NSSharingService?
    ) {
        activePicker = nil
        guard service != nil else {
            finishSharingSession(for: activeSharingShelfID)
            return
        }

        let targetShelfID = activeSharingShelfID
        safetyReleaseTask?.cancel()
        safetyReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.finishSharingSession(for: targetShelfID)
        }
    }

    // MARK: - NSSharingServiceDelegate

    func sharingService(
        _ sharingService: NSSharingService,
        sourceWindowForShareItems items: [Any],
        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
    ) -> NSWindow? {
        activeSourceWindow
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        finishSharingSession(for: activeSharingShelfID)
    }

    func sharingService(
        _ sharingService: NSSharingService,
        didFailToShareItems items: [Any],
        error: any Error
    ) {
        finishSharingSession(for: activeSharingShelfID)
    }

    private func finishSharingSession(for shelfID: UUID?) {
        safetyReleaseTask?.cancel()
        safetyReleaseTask = nil
        activePicker = nil
        activeSourceWindow = nil
        if let shelfID {
            activeSharingShelfIDs.remove(shelfID)
            if activeSharingShelfID == shelfID {
                activeSharingShelfID = nil
            }
        } else {
            activeSharingShelfID = nil
        }
        ShelfManager.shared?.reconcileAutoHideForExpandedShelves()
    }
}
