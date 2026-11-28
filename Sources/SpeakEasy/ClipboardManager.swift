import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
enum ClipboardManager {
    static func copyText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Merges spoken text and attached images/files onto the general pasteboard:
    /// - Images + Text: writes RTFD (Mail/Notes/Messages/TextEdit), HTML (Gmail/Notion/Web),
    ///   PNG + TIFF (image-aware chat apps), and UTF-8 plain text on a unified pasteboard item.
    /// - Non-image files + Text: writes the text item plus file URL items.
    static func copyMerged(text: String, attachmentPaths: [String]) {
        let validURLs = attachmentPaths
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }

        guard !validURLs.isEmpty else {
            copyText(text)
            return
        }

        let imageURLs = validURLs.filter { isImageFile($0) }
        let otherURLs = validURLs.filter { !isImageFile($0) }

        if !imageURLs.isEmpty {
            var loadedImages: [(url: URL, image: NSImage, png: Data, tiff: Data)] = []
            for url in imageURLs {
                if let image = NSImage(contentsOf: url),
                   let tiff = image.tiffRepresentation {
                    let png: Data?
                    if url.pathExtension.lowercased() == "png", let raw = try? Data(contentsOf: url), !raw.isEmpty {
                        png = raw
                    } else {
                        png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
                    }
                    if let png {
                        loadedImages.append((url, image, png, tiff))
                    }
                }
            }

            if let primary = loadedImages.first {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()

                let item = NSPasteboardItem()

                // 1. RTFD (for Apple Mail, Notes, Messages, Pages, TextEdit)
                let attr = NSMutableAttributedString(string: text + "\n\n")
                for entry in loadedImages {
                    let wrapper = FileWrapper(regularFileWithContents: entry.png)
                    wrapper.preferredFilename = entry.url.lastPathComponent
                    let attachment = NSTextAttachment(fileWrapper: wrapper)
                    attr.append(NSAttributedString(attachment: attachment))
                    attr.append(NSAttributedString(string: "\n"))
                }
                if let rtfdData = try? attr.data(
                    from: NSRange(location: 0, length: attr.length),
                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
                ) {
                    item.setData(rtfdData, forType: .rtfd)
                }

                // 2. HTML (for rich web editors, Gmail, Docs, Notion)
                let escapedText = htmlEscaped(text).replacingOccurrences(of: "\n", with: "<br>")
                let imgTags = loadedImages.map {
                    "<img src=\"data:image/png;base64,\($0.png.base64EncodedString())\" alt=\"\($0.url.lastPathComponent)\"/>"
                }.joined(separator: "<br>")
                let html = "<div><p>\(escapedText)</p>\(imgTags)</div>"
                item.setString(html, forType: .html)

                // 3. PNG + TIFF (for image paste in chats like Antigravity, Slack, Discord)
                item.setData(primary.png, forType: .png)
                item.setData(primary.tiff, forType: .tiff)

                // 4. Plain text
                item.setString(text, forType: .string)

                var objects: [NSPasteboardWriting] = [item]
                for url in otherURLs {
                    objects.append(url as NSURL)
                }
                pasteboard.writeObjects(objects)
                return
            }
        }

        // Fallback: text + non-image file URLs
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let textItem = NSPasteboardItem()
        textItem.setString(text, forType: .string)
        var objects: [NSPasteboardWriting] = [textItem]
        objects.append(contentsOf: validURLs.map { $0 as NSURL })
        pasteboard.writeObjects(objects)
    }

    /// Places files, documents, and photos onto the macOS general pasteboard.
    /// Single image files are copied as lossless PNG+TIFF image data so chat apps paste them inline.
    /// Multiple image files write RTFD, HTML, PNG/TIFF AND file URLs across pasteboard items so both Finder/Mail and chat apps paste all images.
    @discardableResult
    static func copyFiles(_ urls: [URL]) -> [String] {
        let validURLs = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !validURLs.isEmpty else { return [] }

        if validURLs.count == 1,
           let url = validURLs.first,
           isImageFile(url) {
            if copyImageFile(url) {
                return [url.lastPathComponent]
            }
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        var loadedImages: [(url: URL, png: Data, tiff: Data)] = []
        for url in validURLs where isImageFile(url) {
            if let image = NSImage(contentsOf: url),
               let tiff = image.tiffRepresentation {
                let png: Data? = (url.pathExtension.lowercased() == "png")
                    ? (try? Data(contentsOf: url))
                    : NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
                if let png {
                    loadedImages.append((url, png, tiff))
                }
            }
        }

        if loadedImages.count >= 2 && loadedImages.count == validURLs.count {
            var objects: [NSPasteboardWriting] = []
            for (index, entry) in loadedImages.enumerated() {
                let item = NSPasteboardItem()
                if index == 0 {
                    let attr = NSMutableAttributedString()
                    for imgEntry in loadedImages {
                        let wrapper = FileWrapper(regularFileWithContents: imgEntry.png)
                        wrapper.preferredFilename = imgEntry.url.lastPathComponent
                        let attachment = NSTextAttachment(fileWrapper: wrapper)
                        attr.append(NSAttributedString(attachment: attachment))
                        attr.append(NSAttributedString(string: "\n"))
                    }
                    if let rtfdData = try? attr.data(
                        from: NSRange(location: 0, length: attr.length),
                        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
                    ) {
                        item.setData(rtfdData, forType: .rtfd)
                    }
                    let imgTags = loadedImages.map {
                        "<img src=\"data:image/png;base64,\($0.png.base64EncodedString())\" alt=\"\($0.url.lastPathComponent)\"/>"
                    }.joined(separator: "<br>")
                    item.setString("<div>\(imgTags)</div>", forType: .html)
                }
                item.setData(entry.png, forType: .png)
                item.setData(entry.tiff, forType: .tiff)
                item.setString(entry.url.absoluteString, forType: .fileURL)
                objects.append(item)
            }
            pasteboard.writeObjects(objects)
            return validURLs.map(\.lastPathComponent)
        }

        pasteboard.writeObjects(validURLs.map { $0 as NSURL })
        return validURLs.map(\.lastPathComponent)
    }

    @discardableResult
    static func copyImageFile(_ url: URL) -> Bool {
        guard let image = NSImage(contentsOf: url) else { return false }
        let rawPNG: Data? = (url.pathExtension.lowercased() == "png") ? (try? Data(contentsOf: url)) : nil
        copyImage(image, preferredPNGData: rawPNG)
        return true
    }

    static func copyImage(_ image: NSImage, preferredPNGData: Data? = nil) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let tiffData = image.tiffRepresentation
        let pngData: Data?
        if let preferredPNGData, !preferredPNGData.isEmpty {
            pngData = preferredPNGData
        } else if let tiffData, let rep = NSBitmapImageRep(data: tiffData) {
            pngData = rep.representation(using: .png, properties: [:])
        } else {
            pngData = nil
        }

        if pngData != nil || tiffData != nil {
            let item = NSPasteboardItem()
            if let pngData {
                item.setData(pngData, forType: .png)
            }
            if let tiffData {
                item.setData(tiffData, forType: .tiff)
            }
            pasteboard.writeObjects([item])
        } else {
            pasteboard.writeObjects([image])
        }
    }

    static func latestImageURL(inDirectory path: String) -> URL? {
        let dirURL = URL(fileURLWithPath: path, isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let candidates = items.filter { isImageFile($0) }
        return candidates.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
    }

    static func presentFilePicker(initialDirectory: String? = nil, completion: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "Dokumente, Dateien oder Fotos ins Clipboard laden"
        panel.prompt = "In Clipboard laden"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.item]
        if let initialDirectory, FileManager.default.fileExists(atPath: initialDirectory) {
            panel.directoryURL = URL(fileURLWithPath: initialDirectory, isDirectory: true)
        }

        panel.begin { response in
            if response == .OK {
                completion(panel.urls)
            }
        }
    }

    static func isImageFile(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    private static func htmlEscaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
