# Fastmate
<img src="Fastmate/Assets.xcassets/AppIcon.appiconset/fastmate-256.png" alt="Fastmate logo" height="80" width="80" />

A native [Fastmail](https://www.fastmail.com/)-wrapper for Mac.

> This is a maintained fork of [joelekstrom/fastmate](https://github.com/joelekstrom/fastmate), updated to build with current Xcode and run on current macOS.

## Features
- Desktop notifications for new mail
- Handles e-mail (mailto:) links
  - Can be set as your default e-mail software
- Dock badge for unread mail
- Status bar notifier (has to be enabled in settings), with an option to hide the Dock icon; right-click it for Settings and Quit
- OSX shortcuts (<kbd>⌘N</kbd> for new draft, <kbd>⌘F</kbd> to search mail)
- User scripts
- Uses the system web stack

![screenshot](screenshot.png)

## Installation

Fastmate requires macOS 12 (Monterey) or newer.

To build it, open `Fastmate.xcodeproj` in Xcode and build the `Fastmate` scheme, or run:

```shell-script
xcodebuild -packageAuthorizationProvider netrc -project Fastmate.xcodeproj -scheme Fastmate -configuration Release -derivedDataPath build
```

(`-packageAuthorizationProvider netrc` makes Swift Package Manager download [Sparkle](https://sparkle-project.org) anonymously instead of waiting on a keychain prompt for GitHub credentials.)

The app ends up in `build/Build/Products/Release/Fastmate.app`. It's signed ad hoc (to run locally). To distribute it, set your own team in the target's Signing settings and change Signing Certificate from "Sign to Run Locally" to "Development".

Pre-built releases are on the [release page](https://github.com/rosebled/fastmate/releases). Older ones (v1.9.1 and earlier, for macOS 10.15+) are on the [upstream release page](https://github.com/joelekstrom/fastmate/releases).

### First launch
Releases are signed ad hoc, without an Apple Developer ID, so macOS blocks the first launch of a downloaded copy. Move Fastmate to Applications and open it, then open System Settings → Privacy & Security, click **Open Anyway** next to the message about Fastmate, and confirm. (On macOS 14 and earlier, Control-click the app and choose Open instead.) This is needed once: updates installed by Fastmate don't ask again.

## Updates
Fastmate updates itself with [Sparkle](https://sparkle-project.org). It checks once a week (turn this off in Settings → General), or choose Fastmate → Check for Updates…. Updates are verified with an EdDSA signature before they're installed.

### Publishing a release
On the Mac that holds the signing key (it's in the login keychain under the account `fastmate`; import a backup with Sparkle's `generate_keys --account fastmate -f <file>`), with master checked out, clean and pushed, write the release notes in a Markdown file and run:

```shell-script
scripts/release.sh 1.11.0 notes.md
```

It bumps the version and build number, builds and zips the app, signs the zip, adds it to `appcast.xml` (the feed every installed copy reads, so it must stay at that path on master), publishes a GitHub release with the zip, and pushes. The first time, macOS asks for your login password so Sparkle's `sign_update` can use the key: choose Always Allow. Never commit the private key.

## Enabling push notifications
For Fastmate to receive push notifications for new e-mail, it has to be enabled within the _Fastmail_ settings from within Fastmate. It's disabled by default. Click the Fastmail logo in the top left of the window -> Settings -> Notifications -> check "Show a notification" for new messages.

## Enabling Status Bar and Dock Notifications
Upon installation, Fastmate should prompt you to allow notifications.  If this was missed, or you find your status bar and dock notifications are not working, please check the Fastmate-specific notification settings within MacOS by going to System Settings → Notifications and ensure that "Allow Notifications" is enabled for Fastmate.  For more information on these features, please see https://github.com/joelekstrom/fastmate/discussions/60

## Setting as default e-mail software
If you want Fastmate to be the handler of `mailto://`-links, follow the guide at https://support.apple.com/en-us/HT201607 and choose Fastmate as "Default e-mail reader".

## Adding user scripts
Click Fastmate -> Preferences... -> User Scripts...

this will open a Finder-window with a folder where you can put `.js` files with your custom scripts.

## Downloads
Attachments download with WebKit's built-in downloads into the folder set in Settings → Downloads (your Downloads folder by default), including files the page makes itself, like the download button in the PDF viewer. While a file downloads it's named `<name>.fmdownload` and shows a progress bar in Finder, where you can also cancel it. If a file with the same name already exists, Fastmate keeps both (`name-1.ext`), overwrites it, or asks, as set in Settings. If Fastmate can't write to a folder you chose before this version, choose it again in Settings → Downloads.

## AppleScript support

Fastmate understands basic AppleScript commands: `get title` (current title), `get url` (current URL) and `javascript <string>` (execute arbitrary JavaScript in the webView):

 ```applescript
 tell application id "io.ekstrom.Fastmate"
     set theURL to get url
     set theTitle to get title
     javascript "alert('URL: " & theURL & "/ Title: " & theTitle & "')"
 end tell
 ```
 
You can use the `javascript` call to e.g. create your own `click` events (or anything you'd like) inside the Fastmail UI.

## Troubleshooting

### Fastmate crashes on launch
This can be caused by "app translocation", when the app is run from Downloads or a disk image. Moving the app into /Applications/ should solve the problem.

## Privacy
Your Fastmail login and e-mail are handled entirely by `WKWebView`, meaning that it is pretty much the same as running Fastmail in Safari. Fastmate does have access to the DOM and could potentially read your mail (it doesn't, but the privacy inclined might want to verify the source).

Here's what Fastmate does read:
- The title of the web page (what's shown in the tab when running Fastmail in your web browser) to show the unread mail counter.
- The unread count of each folder (depending on your settings)
- Web Notifications - Fastmate has a hook that simply forwards any web notifications to the OSX notification center. It does not read the contents of your notifications.
- The background color of the Fastmail toolbar, to be able to match your chosen Fastmail-theme.

Fastmate by default sends one network request outside of what Fastmail sends internally: once a week, Sparkle reads https://raw.githubusercontent.com/rosebled/fastmate/master/appcast.xml to see if a new version is available (and downloads it from GitHub releases if you choose to install it). You can opt out of this in the settings.

## Disclaimer
Fastmate is not affilated with Fastmail in any way. This is a project I work on in my free time,
and both the binaries and source code are available for free and for anyone to use.
