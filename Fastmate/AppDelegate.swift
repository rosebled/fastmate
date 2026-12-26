import Foundation
import AppKit
import Carbon.HIToolbox
import Combine
import Sparkle

class FastmateApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if (delegate as? AppDelegate)?.handleKey(event) == true {
                return // if the appDelegate handled the key, eat the event
            }
        }
        super.sendEvent(event)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var updaterController = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
    private var subscriptions = Set<AnyCancellable>()
    private var notificationCenter = FastmateNotificationCenter()
    private var router = URLRouter()

    @Published var mainWebViewController: WebViewController? {
        didSet {
            mainWebViewController?.notificationHandler = { [notificationCenter] message in
                if message.name == "NotificationClose" {
                    notificationCenter.removeNotification(for: message)
                } else {
                    notificationCenter.postNotifification(for: message)
                }
            }
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.registerFastmateDefaults()
        // Set before launch finishes so a hidden Dock icon doesn't flash in the Dock
        if dockIconHidden(UserDefaults.standard) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        notificationCenter.registerForNotifications()
        notificationCenter.clickHandler = {
            // Also brings back a window minimized to the Dock
            self.mainWebViewController?.view.window?.makeKeyAndOrderFront(nil)
            self.mainWebViewController?.handleNotificationClick(withIdentifier: $0)
        }

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification, object: nil)
            .sink { _ in self.mainWebViewController?.reload() }
            .store(in: &subscriptions)

        UserDefaults.standard.publisher(for: \.shouldShowStatusBarIcon)
            .assign(to: \.statusItemVisible, on: self)
            .store(in: &subscriptions)

        UserDefaults.standard.publisher(for: \.shouldShowStatusBarIcon)
            .combineLatest(UserDefaults.standard.publisher(for: \.shouldHideDockIcon))
            .map { $0 && $1 }
            .removeDuplicates()
            .sink { self.setDockIconHidden($0) }
            .store(in: &subscriptions)

        let unreadCountPublisher = $mainWebViewController
            .compactMap(\.?.unreadCountPublisher)
            .switchToLatest()
            .share()

        dockBadgeLabelPublisher(with: unreadCountPublisher.eraseToAnyPublisher())
            .removeDuplicates()
            .assign(to: \.badgeLabel, on: NSApplication.shared.dockTile)
            .store(in: &subscriptions)

        statusItemImagePublisher(with: unreadCountPublisher.eraseToAnyPublisher())
            .combineLatest($statusItem)
            .sink { (image, statusItem) in statusItem?.button?.image = image }
            .store(in: &subscriptions)

        router.$baseURL
            .sink { self.mainWebViewController?.setBaseURL($0) }
            .store(in: &subscriptions)

        DispatchQueue.global().async {
            self.createUserScriptsFolderIfNeeded()
        }

        startUpdater()
    }

    @Published private var statusItem: NSStatusItem?
    private var statusItemVisible: Bool = false {
        didSet {
            if statusItemVisible {
                let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                statusItem.button?.target = self
                statusItem.button?.action = #selector(statusItemSelected(sender:))
                statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseDown])
                self.statusItem = statusItem
            } else if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    /// Left click shows Fastmate. Right click (or Control-click) opens a menu, the only way
    /// to reach Settings and Quit when the Dock icon is hidden.
    @objc func statusItemSelected(sender: Any) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
            showStatusItemMenu()
        } else {
            showMainWindow(sender)
        }
    }

    @objc func showMainWindow(_ sender: Any?) {
        NSApp.unhide(sender)
        NSApp.activate(ignoringOtherApps: true)
        mainWebViewController?.view.window?.makeKeyAndOrderFront(sender)
    }

    private func showStatusItemMenu() {
        guard let statusItem = statusItem else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Fastmate", action: #selector(showMainWindow(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Fastmate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        // Assigning the menu only for this click keeps left clicks going to statusItemSelected
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    /// Opens Settings through the app menu's Settings item, which shows it with a storyboard segue
    @objc func showSettings(_ sender: Any?) {
        // Closing the main window hides the app, which would keep Settings hidden too
        NSApp.unhide(sender)
        NSApp.activate(ignoringOtherApps: true)
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              let index = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," }) else { return }
        appMenu.performActionForItem(at: index)
    }

    private func dockIconHidden(_ defaults: UserDefaults) -> Bool {
        defaults.shouldShowStatusBarIcon && defaults.shouldHideDockIcon
    }

    private func setDockIconHidden(_ hidden: Bool) {
        let policy: NSApplication.ActivationPolicy = hidden ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        let wasActive = NSApp.isActive
        NSApp.setActivationPolicy(policy)
        // Changing the policy deactivates the app, which would send the Settings window
        // behind other apps' windows; bring it back
        if wasActive {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    func createUserScriptsFolderIfNeeded() {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent("userscripts")
        var folderExists: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &folderExists)

        guard folderExists.boolValue == false else {
            return
        }

        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: nil)
        addUserScriptsREADMEInFolder(path)
    }

    func addUserScriptsREADMEInFolder(_ path: String) {
        let readmeFilePath = (path as NSString).appendingPathComponent("README.txt")
        let text = """
            Fastmate user scripts

            Put JavaScript files in this folder (.js), and Fastmate will load them at document end after loading the Fastmail website.

            Example:

            // fastmate.js
            alert("Hello! I'm an alert within Fastmate!");
            """
        FileManager.default.createFile(atPath: readmeFilePath, contents: text.data(using: .utf8), attributes: nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let route = router.route(for: urls.first) {
            mainWebViewController?.webView?.load(URLRequest(url: route))
            // macOS doesn't bring an app without a Dock icon forward for a mailto: link
            showMainWindow(nil)
        }
    }

    func dockBadgeLabelPublisher(with unreadCount: AnyPublisher<Int, Never>) -> AnyPublisher<String?, Never> {
        unreadCount
            .combineLatest(
                UserDefaults.standard.publisher(for: \.shouldShowUnreadMailIndicator),
                UserDefaults.standard.publisher(for: \.shouldShowUnreadMailInDock),
                UserDefaults.standard.publisher(for: \.shouldShowUnreadMailCountInDock)
            ).map { count, shouldShowAnyIndicator, shouldShowBadgeInDock, shouldShowCountInBadge in
                guard count > 0, shouldShowAnyIndicator, shouldShowBadgeInDock else { return nil }
                return shouldShowCountInBadge ? String(count) : " "
            }.eraseToAnyPublisher()
    }

    func statusItemImagePublisher(with unreadCount: AnyPublisher<Int, Never>) -> AnyPublisher<NSImage?, Never> {
        unreadCount
            .map { $0 > 0 }
            .combineLatest(
                UserDefaults.standard.publisher(for: \.shouldShowUnreadMailInStatusBar),
                UserDefaults.standard.publisher(for: \.shouldShowUnreadMailIndicator)
            )
            .map { $0 && $1 && $2 ? "status-bar-unread" : "status-bar" }
            .map(NSImage.init(imageLiteralResourceName:))
            .eraseToAnyPublisher()
    }
    
    @objc func currentURL() -> String? {
        return self.mainWebViewController?.webView?.url?.absoluteString
    }
    
    @objc func currentTitle() -> String? {
        return self.mainWebViewController?.webView?.title
    }
    
    @objc func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
        return ["currentURL","currentTitle"].contains(key)
    }
    
    
}

// MARK: Update checks
extension AppDelegate {
    /// Starts Sparkle, keeping its automatic checks in step with the "Check for updates
    /// automatically" setting (Sparkle checks once a week, set by SUScheduledCheckInterval)
    func startUpdater() {
        let updater = updaterController.updater
        UserDefaults.standard.publisher(for: \.automaticUpdateChecks)
            .removeDuplicates()
            .sink { updater.automaticallyChecksForUpdates = $0 }
            .store(in: &subscriptions)
        updaterController.startUpdater()
    }
}

// Without a Dock icon Sparkle treats Fastmate as a background app, whose scheduled
// update alerts would open behind other apps; bring them forward instead
extension AppDelegate: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if handleShowingUpdate, !state.userInitiated, NSApp.activationPolicy() == .accessory {
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

// MARK: Actions
extension AppDelegate {
    @IBAction func checkForUpdates(_ sender: Any?) {
        updaterController.checkForUpdates(sender)
    }

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates(_:)) {
            return updaterController.updater.canCheckForUpdates
        }
        return true
    }

    @IBAction func newDocument(_ sender: Any?) {
        mainWebViewController?.composeNewEmail()
    }

    @IBAction func performFindPanelAction(_ sender: Any?) {
        mainWebViewController?.focusSearchField()
    }

    @IBAction func print(_ sender: Any?) {
        guard let webViewController = mainWebViewController else {
            return
        }
        PrintManager.sharedInstance().printControllerContent(webViewController)
    }

    @objc func handleKey(_ event: NSEvent) -> Bool {
        guard UserDefaults.standard.arrowNavigatesMessageList else { return false }
        switch Int(event.keyCode) {
        case kVK_UpArrow: return mainWebViewController?.nextMessage() ?? false
        case kVK_DownArrow: return mainWebViewController?.previousMessage() ?? false
        default: return false
        }
    }
}
