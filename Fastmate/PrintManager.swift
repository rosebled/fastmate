import AppKit
import PDFKit
import WebKit

/// Prints from the app's WKWebView the way Safari does: WebKit calls the web view's
/// UI delegate when the page calls window.print() (in any frame), and for the header
/// and footer of each printed page.
final class PrintManager {
    static let shared = PrintManager()

    private let printInfo: NSPrintInfo
    private var pdfFetchTask: Task<Void, Never>?

    private init() {
        printInfo = NSPrintInfo.shared
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.rightMargin = 20
        printInfo.leftMargin = 20
    }

    /// Prints what the user is looking at (File -> Print): a PDF attachment if one is open, else the page.
    func printContent(of controller: WebViewController) {
        guard let webView = controller.webView else { return }

        guard let attachment = controller.currentlyViewedAttachment,
              attachment.absoluteString.range(of: ".pdf", options: .caseInsensitive) != nil else {
            print(webView, frame: nil)
            return
        }

        // If user is viewing a PDF attachment, print the PDF itself. Fetch it off the main thread,
        // and fall back to printing the page if it can't be loaded or printed.
        guard pdfFetchTask == nil, canShowPrintSheet(for: webView) else { return }
        pdfFetchTask = Task { [weak controller] in
            let data = try? await URLSession.shared.data(from: attachment).0
            pdfFetchTask = nil
            // Drop the result if the user has moved on from this attachment meanwhile
            guard let controller, controller.currentlyViewedAttachment == attachment else { return }
            let document = data.flatMap { PDFDocument(data: $0) }
            if let operation = document?.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: true) {
                run(operation, for: webView)
            } else {
                print(webView, frame: nil)
            }
        }
    }

    /// Prints a frame of the web view, or the main frame when `frame` is nil. `frame` is the
    /// frame handle WebKit passes to the UI delegate's `_webView:printFrame:`.
    func print(_ webView: WKWebView, frame: AnyObject?) {
        var frameOperation: NSPrintOperation?
        let frameSelector = NSSelectorFromString("_printOperationWithPrintInfo:forFrame:")
        if let frame, webView.responds(to: frameSelector) {
            // Private, but it's what Safari uses to print a single frame (e.g. a print iframe)
            frameOperation = webView.perform(frameSelector, with: printInfo, with: frame)?.takeUnretainedValue() as? NSPrintOperation
        }
        let operation = frameOperation ?? webView.printOperation(with: printInfo)
        // WKWebView prints blank pages unless the printing view has a size
        operation.view?.frame = webView.bounds
        run(operation, for: webView)
    }

    private func run(_ operation: NSPrintOperation, for webView: WKWebView) {
        operation.jobTitle = emailTitle(fromPageTitle: webView.title) ?? webView.title
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        guard canShowPrintSheet(for: webView), let window = window(for: webView) else { return }
        // Must run modally for a window: WKWebView renders print pages asynchronously
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    private func window(for webView: WKWebView) -> NSWindow? {
        webView.window ?? NSApp.mainWindow
    }

    /// False when there's no window to attach the print sheet to, or a sheet or print job is already showing
    private func canShowPrintSheet(for webView: WKWebView) -> Bool {
        guard let window = window(for: webView) else { return false }
        return window.attachedSheet == nil && NSPrintOperation.current == nil
    }

    private func emailTitle(fromPageTitle title: String?) -> String? {
        guard let title else { return nil }
        // Page titles look like "Inbox – Subject | Fastmail"; use the subject as the default PDF name
        let regex = try! NSRegularExpression(pattern: "– (.*) \\| Fastmail")
        let nsTitle = title as NSString
        guard let result = regex.firstMatch(in: title, range: NSRange(location: 0, length: nsTitle.length)),
              result.numberOfRanges > 1 else { return nil }
        return nsTitle.substring(with: result.range(at: 1))
    }

    // MARK: - Header and footer

    let headerHeight: CGFloat = 50
    let footerHeight: CGFloat = 50

    private var headerFooterAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 7)]
    }

    func drawHeader(in rect: NSRect, title: String?) {
        let verticalOffset: CGFloat = 20
        let fontAttributes = headerFooterAttributes

        (title as NSString?)?.draw(with: rect.offsetBy(dx: 0, dy: verticalOffset), options: [], attributes: fontAttributes)

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .short
        dateFormatter.timeStyle = .medium
        let dateString = dateFormatter.string(from: Date()) as NSString

        let dateSize = dateString.size(withAttributes: fontAttributes)
        let dateRect = NSRect(x: rect.maxX - dateSize.width, y: rect.origin.y + verticalOffset, width: dateSize.width, height: dateSize.height)
        dateString.draw(with: dateRect, options: [], attributes: fontAttributes)
    }

    func drawFooter(in rect: NSRect, url: URL?) {
        let verticalOffset: CGFloat = 20
        let fontAttributes = headerFooterAttributes
        (url?.absoluteString as NSString?)?.draw(with: rect.offsetBy(dx: 0, dy: verticalOffset), options: [], attributes: fontAttributes)

        guard let operation = NSPrintOperation.current else { return }
        // Number pages within the range being printed, e.g. "Page 1 of 3" when printing pages 2-4
        let pageRange = operation.pageRange
        let pageNumber = operation.currentPage - pageRange.location + 1
        let currentPageString = "Page \(pageNumber) of \(pageRange.length)" as NSString
        let pageSize = currentPageString.size(withAttributes: fontAttributes)
        let pageRect = NSRect(x: rect.maxX - pageSize.width, y: rect.origin.y + verticalOffset, width: pageSize.width, height: pageSize.height)
        currentPageString.draw(with: pageRect, options: [], attributes: fontAttributes)
    }
}
