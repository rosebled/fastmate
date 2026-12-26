import Cocoa

class SettingsViewController: NSViewController, NSPathControlDelegate {
    @IBOutlet private weak var defaultWatchedFoldersButton: NSButton!
    @IBOutlet private weak var allWatchedFoldersButton: NSButton!
    @IBOutlet private weak var specificWatchedFoldersButton: NSButton!
    @IBOutlet private weak var downloadsPathControl: NSPathControl!
    @IBOutlet private weak var keepDownloadBehaviorButton: NSButton!
    @IBOutlet private weak var overwriteDownloadBehaviorButton: NSButton!
    @IBOutlet private weak var askDownloadBehaviorButton: NSButton!

    override func viewDidLoad() {
        super.viewDidLoad()
        let defaults = UserDefaults.standard

        let watchedButtons = [defaultWatchedFoldersButton, allWatchedFoldersButton, specificWatchedFoldersButton]
        watchedButtons[defaults.integer(forKey: #keyPath(UserDefaults.watchedFolderType))]?.state = .on

        downloadsPathControl.url = defaults.url(forKey: #keyPath(UserDefaults.downloadsPath))

        let downloadBehaviorButtons = [keepDownloadBehaviorButton, overwriteDownloadBehaviorButton, askDownloadBehaviorButton]
        downloadBehaviorButtons[defaults.integer(forKey: #keyPath(UserDefaults.downloadBehavior))]?.state = .on
    }

    @IBAction private func watchedFolderButtonSelected(_ sender: NSButton) {
        UserDefaults.standard.set(sender.tag, forKey: #keyPath(UserDefaults.watchedFolderType))
    }

    @IBAction private func openUserScriptsFolder(_ sender: Any?) {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("userscripts", isDirectory: true)
        NSWorkspace.shared.open(url)
    }

    @IBAction private func downloadBehaviorButtonSelected(_ sender: NSButton) {
        UserDefaults.standard.set(sender.tag, forKey: #keyPath(UserDefaults.downloadBehavior))
    }

    @IBAction private func downloadsPathClicked(_ sender: Any?) {
        if let url = downloadsPathControl.url {
            DownloadManager.setDownloadsFolder(url)
        }
    }

    func pathControl(_ pathControl: NSPathControl, willPopUp menu: NSMenu) {
        // We don't want to show the useless "parent folders" menu items, as they are very confusing.
        while menu.items.count >= 4 {
            menu.removeItem(at: 3)
        }
    }
}

/// Transforms the tag of a button to a bool, to check if the selected radio button is
/// "Specific folders" in Cocoa bindings. Main.storyboard looks it up by this exact name.
@objc(WatchedFolderTypeIsSpecificFolders)
nonisolated final class WatchedFolderTypeIsSpecificFolders: ValueTransformer {
    override class func transformedValueClass() -> AnyClass {
        NSNumber.self
    }

    override class func allowsReverseTransformation() -> Bool {
        false
    }

    override func transformedValue(_ value: Any?) -> Any? {
        NSNumber(value: (value as? NSNumber)?.intValue == 2)
    }
}
