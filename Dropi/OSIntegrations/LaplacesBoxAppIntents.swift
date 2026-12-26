import AppIntents
import Foundation
import UniformTypeIdentifiers

// MARK: - IntentFile Staging Helper

/// Resolves incoming `IntentFile` inputs off `@MainActor`.
/// - Persistent file-backed `IntentFile`s pass through directly (`isTemporaryCopy = false`).
/// - Data-backed or ephemeral (`removedOnCompletion == true`) `IntentFile`s are written into an
///   ephemeral `0700` transfer batch inside `ShelfStore.rootStagingDirectory` so `ShelfManager`'s
///   unified ingestion adopts them into the receiving shelf's `stagingDirectory` with temporary
///   ownership (`StagedFileOwnership`).
nonisolated enum IntentFileStagingHelper {
    struct ResolvedFileEntry: Equatable, Sendable {
        let url: URL
        let isTemporaryCopy: Bool
    }

    struct ResolvedBatch: Sendable {
        let entries: [ResolvedFileEntry]
        let transferDirectory: URL?

        func cleanupTransferDirectory() {
            guard let transferDirectory else { return }
            try? FileManager.default.removeItem(at: transferDirectory)
        }
    }

    static func resolveIncomingFiles(
        _ intentFiles: [IntentFile],
        stagingRoot: URL = ShelfStore.rootStagingDirectory
    ) -> ResolvedBatch {
        guard !intentFiles.isEmpty else {
            return ResolvedBatch(entries: [], transferDirectory: nil)
        }

        var entries: [ResolvedFileEntry] = []
        var seenPaths = Set<String>()
        var transferDirectory: URL?

        func ensureTransferDirectory() throws -> URL {
            if let existing = transferDirectory {
                return existing
            }
            try ShelfStore.ensureStagingRootDirectory(at: stagingRoot)
            let intentsRoot = stagingRoot.appendingPathComponent("AppIntentsStaging", isDirectory: true)
            try ShelfStore.ensurePrivateDirectory(at: intentsRoot)
            let batchDir = intentsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try ShelfStore.ensurePrivateDirectory(at: batchDir)
            transferDirectory = batchDir
            return batchDir
        }

        for intentFile in intentFiles {
            if let rawFileURL = intentFile.fileURL, rawFileURL.isFileURL {
                let accessed = rawFileURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        rawFileURL.stopAccessingSecurityScopedResource()
                    }
                }

                let resolvedURL = ((rawFileURL as NSURL).filePathURL ?? rawFileURL).standardizedFileURL
                if FileManager.default.fileExists(atPath: resolvedURL.path),
                   FileManager.default.isReadableFile(atPath: resolvedURL.path) {
                    if !intentFile.removedOnCompletion {
                        if seenPaths.insert(resolvedURL.path).inserted {
                            entries.append(ResolvedFileEntry(url: resolvedURL, isTemporaryCopy: false))
                        }
                        continue
                    }

                    // Shortcuts marks this file for deletion on completion; copy into transfer staging
                    // so the receiving shelf adopts an independent temporary copy.
                    if let batchDir = try? ensureTransferDirectory(),
                       let stagedURL = try? copyFileIntoTransferDirectory(
                           from: resolvedURL,
                           preferredFilename: intentFile.filename,
                           type: intentFile.type,
                           in: batchDir
                       ),
                       seenPaths.insert(stagedURL.path).inserted {
                        entries.append(ResolvedFileEntry(url: stagedURL, isTemporaryCopy: true))
                    }
                }
                // A missing file or failed folder copy must not become an empty data file.
                continue
            }

            // Data-backed IntentFile fallback: write payload to transfer staging.
            let payloadData = intentFile.data
            let trimmedName = intentFile.filename.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !payloadData.isEmpty || !trimmedName.isEmpty else { continue }
            if let batchDir = try? ensureTransferDirectory(),
               let stagedURL = try? writeTemporaryStagedFile(
                   data: payloadData,
                   filename: intentFile.filename,
                   type: intentFile.type,
                   in: batchDir
               ),
               seenPaths.insert(stagedURL.path).inserted {
                entries.append(ResolvedFileEntry(url: stagedURL, isTemporaryCopy: true))
            }
        }

        return ResolvedBatch(entries: entries, transferDirectory: transferDirectory)
    }

    static func writeTemporaryStagedFile(
        data: Data,
        filename: String,
        type: UTType?,
        in directory: URL
    ) throws -> URL {
        try ShelfStore.ensurePrivateDirectory(at: directory)
        let safeName = AppIntentsPolicy.sanitizedStagedFilename(
            filename,
            fallbackExtension: type?.preferredFilenameExtension
        )
        let destination = uniqueDestinationURL(forFilename: safeName, in: directory)
        try data.write(to: destination, options: .atomic)
        return destination.standardizedFileURL
    }

    private static func copyFileIntoTransferDirectory(
        from sourceURL: URL,
        preferredFilename: String,
        type: UTType?,
        in directory: URL
    ) throws -> URL {
        try ShelfStore.ensurePrivateDirectory(at: directory)
        let rawName = preferredFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? sourceURL.lastPathComponent
            : preferredFilename
        let fallbackExt = sourceURL.pathExtension.isEmpty
            ? type?.preferredFilenameExtension
            : sourceURL.pathExtension
        let safeName = AppIntentsPolicy.sanitizedStagedFilename(
            rawName,
            fallbackExtension: fallbackExt
        )
        let destination = uniqueDestinationURL(forFilename: safeName, in: directory)
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return destination.standardizedFileURL
    }

    private static func uniqueDestinationURL(forFilename filename: String, in directory: URL) -> URL {
        let fm = FileManager.default
        let baseDestination = directory.appendingPathComponent(filename)
        if !fm.fileExists(atPath: baseDestination.path) {
            return baseDestination
        }

        let nsName = filename as NSString
        let stem = nsName.deletingPathExtension
        let ext = nsName.pathExtension
        var suffix = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
            let candidateURL = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
            suffix += 1
        }
    }
}

// MARK: - Shortcuts App Intents

/// Adds one or more files from Shortcuts into an open or new Laplace's Box shelf.
struct AddFilesToShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Files to Shelf"
    static let description: IntentDescription? = IntentDescription(
        "Adds files or folders to a Laplace's Box shelf.",
        categoryName: "Shelves"
    )
    static let supportedModes: IntentModes = .background

    @Parameter(
        title: "Files",
        description: "Files or folders to add to Laplace's Box.",
        supportedContentTypes: [.item]
    )
    var files: [IntentFile]

    @Parameter(
        title: "Shelf Name",
        description: "Optional name of an open shelf to append files to."
    )
    var shelfName: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$files) to shelf") {
            \.$shelfName
        }
    }

    @concurrent
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let resolvedBatch = IntentFileStagingHelper.resolveIncomingFiles(files)
        defer {
            resolvedBatch.cleanupTransferDirectory()
        }

        let requestedShelfName = shelfName
        let dialogText = await MainActor.run { () -> String in
            guard !resolvedBatch.entries.isEmpty else {
                return AppIntentsPolicy.addFilesDialog(
                    addedCount: 0,
                    duplicateCount: 0,
                    shelfTitle: "Laplace's Box",
                    createdNewShelf: false
                )
            }

            guard let manager = ShelfManager.shared else {
                return "Laplace's Box is not ready to accept files right now."
            }

            let shelfItems = resolvedBatch.entries.map { entry in
                ShelfItem.fromFileURL(entry.url, isTemporaryCopy: entry.isTemporaryCopy)
            }

            guard let outcome = manager.ingestExternalItems(
                shelfItems,
                preferredShelfName: requestedShelfName,
                targetMode: .matchNamedOrMostRecentVisibleOrCreate
            ) else {
                return AppIntentsPolicy.addFilesDialog(
                    addedCount: 0,
                    duplicateCount: 0,
                    shelfTitle: "Laplace's Box",
                    createdNewShelf: false
                )
            }

            return AppIntentsPolicy.addFilesDialog(
                addedCount: outcome.addedCount,
                duplicateCount: outcome.duplicateCount,
                shelfTitle: outcome.shelf.store.displayTitle,
                createdNewShelf: outcome.createdNewShelf
            )
        }

        let dialog: IntentDialog = "\(dialogText)"
        return .result(dialog: dialog)
    }
}

/// Returns file-backed items currently held on a matching Laplace's Box shelf (or all open shelves).
struct GetShelfItemsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Shelf Items"
    static let description: IntentDescription? = IntentDescription(
        "Returns file-backed items from an open Laplace's Box shelf, or from all open shelves.",
        categoryName: "Shelves",
        resultValueName: "Shelf Files"
    )
    static let supportedModes: IntentModes = .background

    @Parameter(
        title: "Shelf Name",
        description: "Optional name of an open shelf. Leave empty to return files from all open shelves."
    )
    var shelfName: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Get shelf items") {
            \.$shelfName
        }
    }

    @concurrent
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> & ProvidesDialog {
        let requestedShelfName = shelfName
        let snapshot = await MainActor.run { () -> ShelfFileQueryResult in
            guard let manager = ShelfManager.shared else {
                return ShelfFileQueryResult(fileURLs: [], matchedShelfTitle: nil, openShelfCount: 0)
            }
            return manager.fileItemsForIntent(shelfName: requestedShelfName)
        }

        let intentFiles = snapshot.fileURLs.map { url -> IntentFile in
            let resourceValues = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isDir = resourceValues?.isDirectory == true
            let isPackage = resourceValues?.isPackage == true
            let resolvedType: UTType?
            if isDir && !isPackage {
                resolvedType = .folder
            } else if !url.pathExtension.isEmpty {
                resolvedType = UTType(filenameExtension: url.pathExtension)
            } else {
                resolvedType = nil
            }
            return IntentFile(fileURL: url, filename: url.lastPathComponent, type: resolvedType)
        }

        let dialogText = AppIntentsPolicy.getItemsDialog(
            fileCount: intentFiles.count,
            requestedShelfName: requestedShelfName,
            matchedShelfTitle: snapshot.matchedShelfTitle,
            openShelfCount: snapshot.openShelfCount
        )

        let dialog: IntentDialog = "\(dialogText)"
        return .result(value: intentFiles, dialog: dialog)
    }
}

/// Exposes discoverable Shortcuts phrases for Laplace's Box.
nonisolated struct LaplacesBoxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddFilesToShelfIntent(),
            phrases: [
                "Add files to shelf in \(.applicationName)",
                "Send files to \(.applicationName)"
            ],
            shortTitle: "Add Files to Shelf",
            systemImageName: "tray.and.arrow.down.fill"
        )
        AppShortcut(
            intent: GetShelfItemsIntent(),
            phrases: [
                "Get shelf items from \(.applicationName)",
                "Get files from \(.applicationName)"
            ],
            shortTitle: "Get Shelf Items",
            systemImageName: "tray.full.fill"
        )
    }
}
