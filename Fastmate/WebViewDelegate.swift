import Foundation
import WebKit

@MainActor
class WebViewDelegate: NSObject {
    /// Invoked when a request from a temporary hidden web view should be opened in the main web view
    @objc var requestHandler: ((URLRequest) -> Void)?

    /// Set when Fastmail attempts to open a new window/tab. Used to capture navigation events that could
    /// be handled within Fastmate
    private var temporaryWebView: WKWebView?
}

extension WebViewDelegate: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        temporaryWebView = WKWebView(frame: .zero, configuration: configuration)
        temporaryWebView?.navigationDelegate = self
        return temporaryWebView
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard let window = webView.window else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canCreateDirectories = false
        let result = await panel.beginSheetModal(for: window)
        return result == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let window = webView.window else { return false }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = message
        _ = alert.addButton(withTitle: "OK")
        _ = alert.addButton(withTitle: "Cancel")
        let returnCode = await alert.beginSheetModal(for: window)
        return returnCode == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        guard let window = webView.window else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = message
        _ = alert.addButton(withTitle: "OK")
        _ = await alert.beginSheetModal(for: window)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let window = webView.window else { return nil }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = prompt
        _ = alert.addButton(withTitle: "OK")
        _ = alert.addButton(withTitle: "Cancel")
        let textField = NSTextField(frame: .init(x: 0, y: 0, width: 200, height: 24))
        textField.stringValue = defaultText ?? ""
        alert.accessoryView = textField
        let returnCode = await alert.beginSheetModal(for: window)
        return returnCode == .alertFirstButtonReturn ? textField.stringValue : defaultText
    }
}

// Private WKUIDelegate methods Safari implements for printing. WebKit calls them by selector.
// If a future WebKit stops calling them, File > Print still works (without page headers and
// footers), but the page's own print buttons (window.print()) would do nothing.
extension WebViewDelegate {
    /// Called when the page calls window.print(), in any frame
    @objc(_webView:printFrame:)
    func webView(_ webView: WKWebView, printFrame frame: AnyObject?) {
        PrintManager.sharedInstance().print(webView, frame: frame)
    }

    @objc(_webViewHeaderHeight:)
    func webViewHeaderHeight(_ webView: WKWebView) -> CGFloat {
        PrintManager.sharedInstance().headerHeight()
    }

    @objc(_webViewFooterHeight:)
    func webViewFooterHeight(_ webView: WKWebView) -> CGFloat {
        PrintManager.sharedInstance().footerHeight()
    }

    @objc(_webView:drawHeaderInRect:forPageWithTitle:URL:)
    func webView(_ webView: WKWebView, drawHeaderIn rect: CGRect, forPageWithTitle title: String?, url: URL?) {
        PrintManager.sharedInstance().drawHeader(in: rect, title: title)
    }

    @objc(_webView:drawFooterInRect:forPageWithTitle:URL:)
    func webView(_ webView: WKWebView, drawFooterIn rect: CGRect, forPageWithTitle title: String?, url: URL?) {
        PrintManager.sharedInstance().drawFooter(in: rect, url: url)
    }
}

extension WebViewDelegate: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView == temporaryWebView else {
            preconditionFailure("This navigation delegate is currently only used to capture temp web view events")
        }

        // The temporary web view has to outlive a download it starts, until didBecome below
        var keepTemporaryWebView = false
        defer {
            if !keepTemporaryWebView {
                temporaryWebView = nil
            }
        }
        guard let url = navigationAction.request.url else { return .cancel }

        // A temporary web view means we caught a link URL which Fastmail wants to open externally (like a new tab).
        // However, if  it's a user-added link to an e-mail, prefer to open it within Fastmate itself
        let host = url.host ?? ""
        let isFastmailLink = host.hasSuffix(".fastmail.com")
        let isEmailLink = isFastmailLink && url.path.hasPrefix("/mail/")
        let isPageContent = ["about", "data", "blob"].contains(url.scheme?.lowercased() ?? "")
        if isEmailLink {
            requestHandler?(navigationAction.request)
        } else if navigationAction.shouldPerformDownload && (isFastmailLink || host.hasSuffix(".fastmailusercontent.com") || isPageContent) {
            // A link with a download attribute that also opens a new window
            if DownloadManager.shouldOpenInExternalBrowser(url) {
                NSWorkspace.shared.open(url)
                return .cancel
            }
            keepTemporaryWebView = true
            return .download
        } else if isPageContent {
            // Page-generated content (e.g. window.open() for a print popup): nothing to open externally
        } else {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        DownloadManager.shared.add(download)
        if webView == temporaryWebView {
            temporaryWebView = nil
        }
    }
}
