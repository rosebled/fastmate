import Cocoa
import Combine
import WebKit

class WebViewController: NSViewController {
    @objc dynamic private(set) var webView: WKWebView?
    @objc dynamic var mailboxes: [String: NSNumber] = [:] // Name -> unreadCount
    @objc dynamic var allFoldersUnreadCount = 0 // Leaves out Spam and Trash
    @objc dynamic var inboxUnreadCount = 0

    /// Receives the page's "Notification" (post) and "NotificationClose" (remove) messages
    var notificationHandler: ((WKScriptMessage) -> Void)?

    private var uiDelegate: WebViewDelegate?
    private let userContentController = WKUserContentController()
    private var urlSubscription: AnyCancellable?
    private var baseURL: URL?

    // If the user is for example viewing a PDF inline, this value will point to the actual file
    private var lastViewedUserContent: URL?

    private static var didRestoreZoomLevel = false
    private var zoomLevel: CGFloat = 1.0 {
        didSet {
            webView?.evaluateJavaScript(String(format: "document.body.style.zoom = %f;", zoomLevel), completionHandler: nil)
            UserDefaults.standard.set(Double(zoomLevel), forKey: #keyPath(UserDefaults.zoomLevel))
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureUserContentController()

        let configuration = WKWebViewConfiguration()
        configuration.applicationNameForUserAgent = "Fastmate"
        configuration.userContentController = userContentController
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        disablePreferenceFeature("PreferPageRenderingUpdatesNear60FPSEnabled", in: configuration.preferences)

        let webView = WKWebView(frame: view.bounds, configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        view.addSubview(webView)
        self.webView = webView

        let uiDelegate = WebViewDelegate()
        uiDelegate.requestHandler = { request in
            webView.load(request)
        }
        webView.uiDelegate = uiDelegate
        self.uiDelegate = uiDelegate

        urlSubscription = webView.publisher(for: \.url, options: [.new])
            .sink { [weak self] _ in
                self?.queryToolbarColor()
                self?.adjustV67Width()
            }
    }

    /// Turns off a WebKit feature flag through the private feature list (as in Safari's Develop
    /// -> Feature Flags). Does nothing if this WebKit doesn't have the flag.
    private func disablePreferenceFeature(_ key: String, in preferences: WKPreferences) {
        let featuresSelector = NSSelectorFromString("_features")
        let setEnabledSelector = NSSelectorFromString("_setEnabled:forFeature:")
        let preferencesClass: AnyObject = WKPreferences.self
        guard preferencesClass.responds(to: featuresSelector), preferences.responds(to: setEnabledSelector),
              let features = preferencesClass.perform(featuresSelector)?.takeUnretainedValue() as? [NSObject] else {
            return
        }
        // The BOOL argument rules out perform(_:with:with:), so call the method's implementation directly
        typealias SetEnabled = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let setEnabled = unsafeBitCast(preferences.method(for: setEnabledSelector), to: SetEnabled.self)
        let keySelector = NSSelectorFromString("key")
        for feature in features where feature.responds(to: keySelector) && (feature.value(forKey: "key") as? NSObject)?.isEqual(key) == true {
            setEnabled(preferences, setEnabledSelector, false, feature)
            return
        }
    }

    func setBaseURL(_ baseURL: URL) {
        self.baseURL = baseURL
        let mailURL = baseURL.appendingPathComponent("mail", isDirectory: true)
        webView?.load(URLRequest(url: mailURL))
    }

    var currentlyViewedAttachment: URL? {
        guard let attachmentID = (webView?.url as NSURL?)?.lastPathComponent?.components(separatedBy: ".").last,
              !attachmentID.isEmpty,
              let lastViewedUserContent,
              lastViewedUserContent.absoluteString.contains(attachmentID) else {
            return nil
        }
        return lastViewedUserContent
    }

    func reload() {
        webView?.reload()
    }

    /// Downloads here, or with "Download using external browser" hands the URL to the default browser
    private func downloadPolicy(for url: URL) -> WKNavigationActionPolicy {
        if DownloadManager.shouldOpenInExternalBrowser(url) {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        return .download
    }

    /// True if request is to download a fastmail-hosted file
    private func isDownloadRequest(_ request: URLRequest) -> Bool {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        if components.queryItems?.contains(where: { $0.name == "download" && $0.value == "1" }) == true {
            return true
        }
        // We want to display PDF's inline if it wasn't a specific request for download
        if components.path.hasSuffix(".pdf") {
            return false
        }
        return components.path.hasPrefix("/jmap/download/")
    }

    func composeNewEmail() {
        webView?.evaluateJavaScript("Fastmate.compose()", completionHandler: nil)
    }

    func focusSearchField() {
        webView?.evaluateJavaScript("Fastmate.focusSearch()", completionHandler: nil)
    }

    func nextMessage() -> Bool {
        webView?.evaluateJavaScriptSynchronously("Fastmate.nextMessage()") ?? false
    }

    func previousMessage() -> Bool {
        webView?.evaluateJavaScriptSynchronously("Fastmate.previousMessage()") ?? false
    }

    private func queryToolbarColor() {
        webView?.evaluateJavaScript("Fastmate.getToolbarColor()") { [weak self] response, _ in
            guard let colorString = response as? String else { return }
            let components = colorString
                .replacingOccurrences(of: "rgb(", with: "")
                .replacingOccurrences(of: ")", with: "")
                .components(separatedBy: ",")
                .map { CGFloat(($0 as NSString).integerValue) / 255.0 }
            guard components.count >= 3 else { return }
            self?.setWindowBackgroundColor(NSColor(red: components[0], green: components[1], blue: components[2], alpha: 1.0))
        }
    }

    private func handleUnreadCountsMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        mailboxes = body["counts"] as? [String: NSNumber] ?? [:]
        allFoldersUnreadCount = (body["all"] as? NSNumber)?.intValue ?? 0
        inboxUnreadCount = (body["inbox"] as? NSNumber)?.intValue ?? 0
    }

    private func setWindowBackgroundColor(_ color: NSColor) {
        // Called after every page change: saving resets the window's color and redraws it
        guard color != UserDefaults.standard.lastUsedWindowColor else { return }
        let colorData = try? NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: true)
        UserDefaults.standard.set(colorData, forKey: #keyPath(UserDefaults.lastUsedWindowColor))
        view.window?.backgroundColor = color
    }

    private func configureUserContentController() {
        for name in ["Notification", "NotificationClose", "LinkHover", "DocumentDidChange", "UnreadCounts"] {
            userContentController.add(self, name: name)
        }

        let fastmateSource = Bundle.main.url(forResource: "Fastmate", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        userContentController.addUserScript(WKUserScript(source: fastmateSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true))

        loadUserScripts()
    }

    private func loadUserScripts() {
        let userScriptsDirectory = (NSHomeDirectory() as NSString).appendingPathComponent("userscripts")
        guard let enumerator = FileManager.default.enumerator(atPath: userScriptsDirectory) else { return }
        for case let fileName as String in enumerator where (fileName as NSString).pathExtension == "js" {
            let path = (userScriptsDirectory as NSString).appendingPathComponent(fileName)
            guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
    }

    private func handleLinkHoverMessage(_ message: WKScriptMessage) {
        if let body = message.body as? String {
            linkPreviewTextField.stringValue = " \(body) "
            linkPreviewTextField.isHidden = false
            linkPreviewTextField.layer?.zPosition = 10
        } else {
            linkPreviewTextField.isHidden = true
        }
    }

    @IBAction func copyLinkToCurrentItem(_ sender: Any?) {
        copyURLToPasteboard(webView?.url)
    }

    @IBAction func copyFastmateLinkToCurrentItem(_ sender: Any?) {
        guard let url = webView?.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return }
        components.scheme = "fastmate"
        components.host = "app"
        copyURLToPasteboard(components.url)
    }

    @IBAction func zoomIn(_ sender: Any?) {
        zoomLevel += 0.1
    }

    @IBAction func zoomOut(_ sender: Any?) {
        zoomLevel -= 0.1
    }

    @IBAction func resetZoomLevel(_ sender: Any?) {
        zoomLevel = 1.0
    }

    private func copyURLToPasteboard(_ url: URL?) {
        guard let url else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL, url.absoluteString as NSString])
        guard let title = webView?.title?.components(separatedBy: " – ").last else { return }
        pasteboard.setString(title, forType: NSPasteboard.PasteboardType("net.shinyfrog.bear.url-name")) // Bear Notes title
        if url.scheme == "https" {
            pasteboard.setString(title, forType: NSPasteboard.PasteboardType("public.url-name")) // Chromium title
        }
    }

    func handleNotificationClick(withIdentifier identifier: String) {
        DispatchQueue.main.async {
            self.webView?.callAsyncJavaScript("Fastmate.handleNotificationClick(id)", arguments: ["id": identifier], in: nil, in: .page, completionHandler: nil)
        }
    }

    private func adjustV67Width() {
        webView?.evaluateJavaScript("Fastmate.adjustV67Width()", completionHandler: nil)
    }

    private lazy var linkPreviewTextField: NSTextField = {
        let textField = NSTextField(labelWithString: "")
        textField.wantsLayer = true
        textField.drawsBackground = false

        textField.layer?.backgroundColor = NSColor.darkGray.withAlphaComponent(0.8).cgColor
        textField.layer?.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
        textField.layer?.borderWidth = 1
        textField.layer?.cornerRadius = 3.5
        textField.textColor = .white
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.cell?.lineBreakMode = .byTruncatingMiddle
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.addSubview(textField)
        textField.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.75).isActive = true
        view.rightAnchor.constraint(equalTo: textField.rightAnchor, constant: 4).isActive = true
        view.bottomAnchor.constraint(equalTo: textField.bottomAnchor, constant: 2).isActive = true
        return textField
    }()
}

extension WebViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        lastViewedUserContent = nil
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let host = url.host ?? ""
        let isPageContent = ["about", "data", "blob"].contains(url.scheme?.lowercased() ?? "")

        if host.hasSuffix(".fastmailusercontent.com") {
            if navigationAction.shouldPerformDownload || isDownloadRequest(navigationAction.request) {
                decisionHandler(downloadPolicy(for: url))
            } else {
                lastViewedUserContent = url
                decisionHandler(.allow)
            }
        } else if host.hasSuffix(".fastmail.com") {
            decisionHandler(navigationAction.shouldPerformDownload ? downloadPolicy(for: url) : .allow)
        } else if isPageContent && navigationAction.shouldPerformDownload {
            // A file the page made itself, like a link with a download attribute to a blob: or data: URL
            decisionHandler(.download)
        } else if isPageContent {
            // Page-generated content (e.g. an about:blank iframe used for printing) has nothing to open externally:
            // let it load in a subframe, and ignore it in the main frame so Fastmail stays loaded
            let isSubframe = navigationAction.targetFrame.map { !$0.isMainFrame } ?? false
            decisionHandler(isSubframe ? .allow : .cancel)
        } else {
            // Link isn't within fastmail.com, open externally
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = !navigationAction.modifierFlags.contains(.command)
            NSWorkspace.shared.open(url, configuration: configuration, completionHandler: nil)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        // Content the web view can't show (like a zip file) is downloaded instead
        if !navigationResponse.canShowMIMEType {
            if let url = navigationResponse.response.url, DownloadManager.shouldOpenInExternalBrowser(url) {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.download)
            }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        DownloadManager.shared.add(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        DownloadManager.shared.add(download)
    }
}

extension WebViewController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "Notification", "NotificationClose":
            notificationHandler?(message)
        case "LinkHover":
            handleLinkHoverMessage(message)
        case "UnreadCounts":
            handleUnreadCountsMessage(message)
        case "DocumentDidChange":
            queryToolbarColor()
            if !Self.didRestoreZoomLevel {
                Self.didRestoreZoomLevel = true
                zoomLevel = CGFloat(UserDefaults.standard.zoomLevel)
            }
        default:
            break
        }
    }
}

// Based on code found in this answer: https://stackoverflow.com/a/68434118
extension WKWebView {
    /// Runs a script and waits for it by spinning the run loop. Returns true only if the script returned true.
    @discardableResult
    func evaluateJavaScriptSynchronously(_ script: String) -> Bool {
        final class State {
            var waiting = true
            var result: Any?
        }
        let state = State()
        evaluateJavaScript(script) { result, error in
            if error == nil {
                state.result = result
            }
            state.waiting = false
        }
        while state.waiting {
            RunLoop.current.acceptInput(forMode: .default, before: .distantFuture)
        }
        return (state.result as? NSObject)?.isEqual(NSNumber(value: true)) == true
    }
}
