import AppKit
import Foundation

/// Extracts supported macOS Services payloads (`public.file-url`, `public.url`,
/// `public.utf8-plain-text`) from an `NSPasteboard` and converts them to `ShelfItem`s.
@MainActor
enum ServicesPasteboardExtractor {
    private static let urlNameType = NSPasteboard.PasteboardType("public.url-name")
    private static let utf8PlainTextType = NSPasteboard.PasteboardType("public.utf8-plain-text")

    static func extractPayloads(from pasteboard: NSPasteboard) -> ServicesResolutionResult {
        // 1. Direct file URLs via PasteboardHandler (handles Finder, file-reference URLs,
        //    NSFilenamesPboardType, and guards against `.URL`-only file:// smuggling).
        if let directFiles = PasteboardHandler.readDirectFileURLs(from: pasteboard),
           !directFiles.isEmpty {
            return .resolved([.fileURLs(directFiles)])
        }

        // 2. Collect web URLs and plain/RTF text from pasteboard items & pasteboard-level types.
        var urlStrings: [String] = []
        var urlTitle: String? = pasteboard.string(forType: urlNameType)
        var plainTextParts: [String] = []
        var rtfData: Data?

        if let pbItems = pasteboard.pasteboardItems, !pbItems.isEmpty {
            for pbItem in pbItems {
                if let urlString = pbItem.string(forType: .URL), !urlString.isEmpty {
                    urlStrings.append(urlString)
                    if urlTitle == nil {
                        urlTitle = pbItem.string(forType: urlNameType)
                    }
                }
                if rtfData == nil, let itemRTF = pbItem.data(forType: .rtf), !itemRTF.isEmpty {
                    rtfData = itemRTF
                }
                if let utf8 = pbItem.string(forType: utf8PlainTextType), !utf8.isEmpty {
                    plainTextParts.append(utf8)
                } else if let str = pbItem.string(forType: .string), !str.isEmpty {
                    plainTextParts.append(str)
                }
            }
        }

        if urlStrings.isEmpty, let topLevelURL = pasteboard.string(forType: .URL), !topLevelURL.isEmpty {
            urlStrings.append(topLevelURL)
        }
        if rtfData == nil, let topLevelRTF = pasteboard.data(forType: .rtf), !topLevelRTF.isEmpty {
            rtfData = topLevelRTF
        }
        if plainTextParts.isEmpty {
            if let utf8 = pasteboard.string(forType: utf8PlainTextType), !utf8.isEmpty {
                plainTextParts.append(utf8)
            } else if let str = pasteboard.string(forType: .string), !str.isEmpty {
                plainTextParts.append(str)
            } else if let rtfData,
                      let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil),
                      !attributed.string.isEmpty {
                plainTextParts.append(attributed.string)
            }
        }

        let joinedText = plainTextParts.isEmpty ? nil : plainTextParts.joined(separator: "\n")

        return ServicesPasteboardPolicy.resolve(
            fileURLStrings: [],
            urlStrings: urlStrings,
            urlTitle: urlTitle,
            plainText: joinedText,
            rtfData: rtfData
        )
    }

    static func makeShelfItems(from payloads: [ServicesPayload]) -> [ShelfItem] {
        var items: [ShelfItem] = []
        for payload in payloads {
            switch payload {
            case .fileURLs(let urls):
                for url in urls {
                    items.append(ShelfItem.fromFileURL(url, isTemporaryCopy: false))
                }
            case .webURL(let url, let title):
                items.append(ShelfItem(kind: .webURL(url: url, title: title)))
            case .text(let plain, let rtfData):
                items.append(ShelfItem(kind: .text(plain: plain, rtfData: rtfData, title: nil)))
            }
        }
        return items
    }
}

/// Registered as `NSApp.servicesProvider` for the macOS Services menu entry
/// `"Send to Laplace's Box"` (`NSMessage = sendToLaplacesBox`).
@MainActor
final class LaplacesBoxServicesProvider: NSObject {
    private weak var shelfManager: ShelfManager?

    init(shelfManager: ShelfManager?) {
        self.shelfManager = shelfManager
        super.init()
    }

    @objc func sendToLaplacesBox(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard !DemoModeConfiguration.current.isEnabled else { return }

        let result = ServicesPasteboardExtractor.extractPayloads(from: pboard)
        switch result {
        case .resolved(let payloads):
            let items = ServicesPasteboardExtractor.makeShelfItems(from: payloads)
            guard !items.isEmpty else {
                error.pointee = ServicesPasteboardPolicy.emptyPasteboardErrorMessage as NSString
                return
            }
            guard let manager = shelfManager ?? ShelfManager.shared else {
                error.pointee = "Laplace's Box is not ready to receive items." as NSString
                return
            }
            _ = manager.ingestExternalItems(
                items,
                preferredShelfName: nil,
                targetMode: .matchNamedOrMostRecentVisibleOrCreate
            )

        case .unsupportedOrEmpty(let message):
            error.pointee = message as NSString
        }
    }
}
