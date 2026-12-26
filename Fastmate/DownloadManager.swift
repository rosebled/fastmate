import AppKit
import WebKit

/// Saves downloads made by the web views (WKDownload) into the downloads folder chosen in settings,
/// following the "duplicate downloads" and "open safe files" settings.
///
/// A download is written next to its final location as "<name>.fmdownload" (a Fastmate document
/// type, so Finder shows it as Fastmate's), with a progress bar Finder and the Dock can show and
/// cancel. When it finishes it's moved to its final name.
@MainActor
@objc final class DownloadManager: NSObject {
    @objc static let shared = DownloadManager()

    static let safeExtensions: Set<String> = ["doc", "docx", "ppt", "pptx", "xls", "xlsx", "pdf", "png", "jpg", "jpeg"]
    private static let downloadsFolderBookmarkKey = "downloadsFolderBookmark"
    private static let partialExtension = "fmdownload"

    private final class Item {
        let download: WKDownload
        var name: String? // Suggested file name, used to spot the same file downloading twice
        var folder: URL?
        var finalURL: URL?
        var partialURL: URL?
        var behavior: DownloadBehaviorType = .keep
        var accessingSecurityScope = false
        var progress: Progress?
        var observations: [NSKeyValueObservation] = []

        init(download: WKDownload) {
            self.download = download
        }
    }

    private var items: [ObjectIdentifier: Item] = [:]

    /// Takes over a download a web view started
    @objc func add(_ download: WKDownload) {
        download.delegate = self
        items[ObjectIdentifier(download)] = Item(download: download)
    }

    /// Whether a request should be handed to the default browser instead of downloaded here
    /// ("Download using external browser"). Page-generated content (blob:, data:) only exists in
    /// this web view, so it's always downloaded here.
    @objc static func shouldOpenInExternalBrowser(_ url: URL?) -> Bool {
        guard UserDefaults.standard.shouldDownloadInExternalBrowser, let scheme = url?.scheme?.lowercased() else {
            return false
        }
        return scheme == "http" || scheme == "https"
    }

    // MARK: Downloads folder

    /// Remembers the downloads folder picked in settings. A security-scoped bookmark keeps access
    /// to a folder outside Downloads after the app is relaunched (the sandbox only grants it until then).
    @objc static func setDownloadsFolder(_ url: URL) {
        let defaults = UserDefaults.standard
        let previousPath = defaults.downloadsPath
        defaults.downloadsPath = url.path
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(bookmark, forKey: downloadsFolderBookmarkKey)
        } else if !samePath(URL(fileURLWithPath: previousPath), url) {
            // Picking the current folder again (without access to it this session) keeps its bookmark
            defaults.removeObject(forKey: downloadsFolderBookmarkKey)
        }
    }

    /// File names on the default APFS volumes are case-insensitive
    private static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path.lowercased() == b.standardizedFileURL.path.lowercased()
    }

    /// The downloads folder, and whether security-scoped access to it was started (which must be stopped later)
    private func downloadsFolder() -> (url: URL, accessingSecurityScope: Bool) {
        let path = UserDefaults.standard.downloadsPath
        let defaults = UserDefaults.standard
        if let bookmark = defaults.data(forKey: Self.downloadsFolderBookmarkKey) {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale),
               Self.samePath(url, URL(fileURLWithPath: path)) || isStale {
                let accessing = url.startAccessingSecurityScopedResource()
                if isStale {
                    Self.setDownloadsFolder(url)
                }
                return (url, accessing)
            }
        }
        // Resolve the sandbox container's Downloads link, so WebKit writes to the real folder
        return (URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath(), false)
    }

    // MARK: Naming

    private static func sanitizedFileName(_ name: String) -> String {
        var name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        if name.hasSuffix("." + partialExtension) {
            name = (name as NSString).deletingPathExtension
        }
        return name.isEmpty ? "download" : name
    }

    /// "name.ext", or if taken "name-1.ext", "name-2.ext"…, skipping names other downloads are using
    private func availableURL(in folder: URL, for name: String, excluding item: Item) -> URL {
        let reserved = Set(items.values.filter { $0 !== item }.compactMap { $0.finalURL?.path.lowercased() })
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var index = 1
        while true {
            let url = folder.appendingPathComponent(candidate)
            let partial = url.appendingPathExtension(Self.partialExtension)
            if !FileManager.default.fileExists(atPath: url.path),
               !FileManager.default.fileExists(atPath: partial.path),
               !reserved.contains(url.path.lowercased()) {
                return url
            }
            candidate = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            index += 1
        }
    }

    // MARK: Alerts

    private func showAlert(_ message: String, informativeText: String? = nil, for download: WKDownload) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = message
        alert.informativeText = informativeText ?? ""
        alert.addButton(withTitle: "OK")
        if let window = download.webView?.window ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    private func askKeepOrOverwrite(_ name: String, for download: WKDownload, completion: @escaping (DownloadBehaviorType) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "File \"\(name)\" already exists"
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Overwrite")
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            completion(response == .alertFirstButtonReturn ? .keep : .overwrite)
        }
        if let window = download.webView?.window ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(alert.runModal())
        }
    }

    // MARK: Lifecycle

    private func start(_ item: Item, behavior: DownloadBehaviorType, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard let folder = item.folder, let name = item.name else {
            finish(item)
            completionHandler(nil)
            return
        }
        // The download may have been cancelled while an alert was up
        guard items[ObjectIdentifier(item.download)] === item else {
            completionHandler(nil)
            return
        }

        item.behavior = behavior
        let finalURL = behavior == .overwrite ? folder.appendingPathComponent(name) : availableURL(in: folder, for: name, excluding: item)
        let partialURL = finalURL.appendingPathExtension(Self.partialExtension)
        // Overwriting a file another download is still writing (e.g. its "name-1.ext")
        if items.values.contains(where: { $0 !== item && $0.finalURL.map { Self.samePath($0, finalURL) } == true }) {
            showAlert("File \"\(finalURL.lastPathComponent)\" is already being downloaded", for: item.download)
            finish(item)
            completionHandler(nil)
            return
        }
        // A partial file left behind by an earlier run would make WebKit refuse the destination
        try? FileManager.default.removeItem(at: partialURL)
        // WebKit gives up without calling back when it can't write to the folder, so check first
        do {
            try Data().write(to: partialURL)
            try FileManager.default.removeItem(at: partialURL)
        } catch {
            showAlert("Couldn't download \"\(name)\"", informativeText: "Fastmate can't save files in \(folder.path). Choose the download location again in Settings → Downloads.", for: item.download)
            finish(item)
            completionHandler(nil)
            return
        }
        item.finalURL = finalURL
        item.partialURL = partialURL
        publishProgress(for: item)
        completionHandler(partialURL)
    }

    private func publishProgress(for item: Item) {
        guard let partialURL = item.partialURL else { return }
        let progress = Progress(totalUnitCount: max(item.download.progress.totalUnitCount, 0))
        progress.kind = .file
        progress.fileOperationKind = .downloading
        progress.fileURL = partialURL
        progress.isPausable = false
        progress.isCancellable = true
        progress.cancellationHandler = { [weak self, weak item] in
            DispatchQueue.main.async {
                guard let self, let item else { return }
                self.cancel(item)
            }
        }
        let source = item.download.progress
        item.observations = [
            source.observe(\.totalUnitCount) { source, _ in
                let total = source.totalUnitCount
                DispatchQueue.main.async { progress.totalUnitCount = max(total, 0) }
            },
            source.observe(\.completedUnitCount) { source, _ in
                let completed = source.completedUnitCount
                DispatchQueue.main.async { progress.completedUnitCount = completed }
            },
        ]
        progress.publish()
        item.progress = progress
    }

    /// Cancels a download. WebKit doesn't call download(_:didFailWithError:resumeData:) for this.
    private func cancel(_ item: Item) {
        guard items[ObjectIdentifier(item.download)] === item else { return }
        item.download.cancel { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.items[ObjectIdentifier(item.download)] === item else { return }
                if let partialURL = item.partialURL {
                    try? FileManager.default.removeItem(at: partialURL)
                }
                self.finish(item)
            }
        }
    }

    /// Ends a download: stops progress, folder access, and forgets it
    private func finish(_ item: Item) {
        item.observations.forEach { $0.invalidate() }
        item.observations = []
        item.progress?.unpublish()
        item.progress = nil
        if item.accessingSecurityScope, let folder = item.folder {
            folder.stopAccessingSecurityScopedResource()
            item.accessingSecurityScope = false
        }
        items[ObjectIdentifier(item.download)] = nil
    }

    private func moveIntoPlace(_ item: Item) throws -> URL {
        guard let partialURL = item.partialURL, var finalURL = item.finalURL, let folder = item.folder, let name = item.name else {
            throw CocoaError(.fileNoSuchFile)
        }
        if FileManager.default.fileExists(atPath: finalURL.path) {
            if item.behavior == .overwrite {
                _ = try FileManager.default.replaceItemAt(finalURL, withItemAt: partialURL)
                return finalURL
            }
            // Keep: a file with this name appeared while downloading
            item.finalURL = nil
            finalURL = availableURL(in: folder, for: name, excluding: item)
        }
        try FileManager.default.moveItem(at: partialURL, to: finalURL)
        return finalURL
    }
}

extension DownloadManager: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard let item = items[ObjectIdentifier(download)] else {
            completionHandler(nil)
            return
        }

        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            showAlert("Couldn't download the file", informativeText: "The server answered: \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode)) (\(http.statusCode)).", for: download)
            finish(item)
            completionHandler(nil)
            return
        }

        let name = Self.sanitizedFileName(suggestedFilename)
        let (folder, accessing) = downloadsFolder()
        item.folder = folder
        item.accessingSecurityScope = accessing

        let isAlreadyDownloading = items.values.contains {
            $0 !== item && $0.name?.lowercased() == name.lowercased() && $0.folder.map { Self.samePath($0, folder) } == true
        }
        if isAlreadyDownloading {
            showAlert("File \"\(name)\" is already being downloaded", for: download)
            finish(item)
            completionHandler(nil)
            return
        }
        item.name = name

        let behavior = UserDefaults.standard.downloadBehavior
        if behavior == .ask {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
                askKeepOrOverwrite(name, for: download) { [weak self] choice in
                    self?.start(item, behavior: choice, completionHandler: completionHandler)
                }
            } else {
                start(item, behavior: .keep, completionHandler: completionHandler)
            }
        } else {
            start(item, behavior: behavior, completionHandler: completionHandler)
        }
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, decisionHandler: @escaping @MainActor @Sendable (WKDownload.RedirectPolicy) -> Void) {
        decisionHandler(.allow)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = items[ObjectIdentifier(download)] else { return }
        defer { finish(item) }
        // Stop showing progress on the partial file before it's renamed
        item.progress?.unpublish()
        item.progress = nil

        let fileURL: URL
        do {
            fileURL = try moveIntoPlace(item)
        } catch {
            if let partialURL = item.partialURL {
                try? FileManager.default.removeItem(at: partialURL)
            }
            showAlert("Couldn't save \"\(item.name ?? "the file")\"", informativeText: error.localizedDescription, for: download)
            return
        }

        if UserDefaults.standard.shouldOpenSafeDownloads, Self.safeExtensions.contains(fileURL.pathExtension.lowercased()) {
            NSWorkspace.shared.open(fileURL)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = items[ObjectIdentifier(download)] else { return }
        defer { finish(item) }
        if let partialURL = item.partialURL {
            try? FileManager.default.removeItem(at: partialURL)
        }
        let nsError = error as NSError
        let isCancellation = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        if !isCancellation {
            NSLog("Fastmate download failed: %@", nsError)
            showAlert("Couldn't download \"\(item.name ?? "the file")\"", informativeText: error.localizedDescription, for: download)
        }
    }
}
