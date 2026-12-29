# Impono - multi platform clipboard manager with history & sync

Impono keeps searchable, encrypted clipboard history. The macOS 14+ and Windows apps share the same sync folder format with the iPhone and iPad preview. See [Windows and iOS](#windows-and-ios) for setup and build instructions.

For macOS, open `Impono.xcodeproj` in Xcode 16 or newer and run the Impono scheme. Debug and Release have separate bundle identifiers, preferences and local stores. Use a stable development signing identity for repeatable Keychain access, login item registration and macOS permission testing.

## Using Impono

Choose **Enable history** on first launch. Left-click the Impono app icon in the menu bar to toggle history. Right-click or Control-click for the menu. Use the pause button beside Settings in history to stop recording new copies. The menu bar shows a single-color clipboard, filled when capture is on and outlined when it is off. Press the play button to resume. If macOS prompts for clipboard access, background capture needs permission to read changes from other apps. [Apple describes the pasteboard access controls here](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-86972).

| Action | Default shortcut |
| --- | --- |
| Copy and paste normally | ⌘C and ⌘V |
| Show or hide history | ⇧⌘V |
| Browse clips | ← and → |
| Start searching | Type, click the field or press ⌘F |
| Leave the editor while keeping results | Esc |
| Paste selected clip | Return or double-click |
| Paste without formatting where possible | ⇧Return |
| Delete selection outside the search field | Delete |
| Close history while browsing | Esc |

History spans the width of the display containing the pointer. The time on each clip updates as it ages. Once a full 24 hours have elapsed, the card shows the copy date and time. Hover for the exact timestamp at any age.

Type a filter name to select that category. For example, `images` shows images, and `links Safari` searches for Safari within links. The first word must match a category exactly, ignoring case. Localized labels and English names both work. Press Esc to move from typing to browsing the results.

Return restores the selected clip to the clipboard and sends ⌘V to the original app when it has focus. If macOS blocks automatic paste, click **Request access** in the alert or under **Settings → General**. Allow Impono in **System Settings → Privacy & Security → Accessibility**. If access is on but paste is still blocked, choose **Relaunch Impono** in the alert or Settings. macOS can keep the earlier denial until the app restarts. Return to the destination app and select the clip again. Impono never replays a paste automatically after a permission change.

If that fails, use **Settings → General → Show Impono in Finder** to check which copy is running. Make sure Accessibility lists that copy, especially if you also use a development build. If access is unavailable, paste manually with ⌘V. Impono cancels automatic paste if you switch to another app or replace the clipboard. The destination app determines whether it accepts a paste. [Apple Developer Technical Support discusses these limits](https://developer.apple.com/forums/thread/848711).

**Settings → Shortcuts** accepts letters, numbers and Space with Command, Option or Control, plus optional Shift. Paste actions can also use Return or Tab. Shortcuts use physical US key positions. Normal copy and paste shortcuts are reserved.

## Appearance and languages

Impono follows macOS light and dark appearance, including changes while a window is open. By default it uses the preferred supported language from macOS. Open **Settings → General → Language** to choose a language immediately. The choice persists across launches. Select **System default** to follow macOS again.

The 19 languages are English, Czech, Danish, Dutch, French, German, Hebrew, Italian, Japanese, Korean, Polish, Portuguese, Russian, Simplified Chinese, Spanish, Traditional Chinese, Swedish, Norwegian Bokmål and Finnish. Hebrew mirrors the interface and the direction of keyboard navigation. Copied material stays in its original language.

For new interface text, add a case to `Message` in `App/Localizations.swift`, call `tr` with that case, and add its translation to each `App/Localization/*.lproj/Localizable.strings` file. Keep preference keys, stored data and folder names independent of display language. `LocalizationTests` checks the resources directly for missing, blank or extra keys and incorrect placeholder counts.

## History and privacy

- Retention defaults to 30 days. Changing it immediately prunes older clips. Capture checks the pasteboard change count about every 350 ms. Very fast copies can be missed. Source attribution uses an advertised source bundle ID or the frontmost app at sampling time.
- The monitor rejects an entire copy if any item has a recognized sensitive or transient marker. It also excludes known password manager sources. Unmarked secrets can still be recorded. Pause before copying anything sensitive.
- Supported representations include text, RTF, RTFD, HTML, URLs, image data, PDF, colors and files. Inline clipboard data has a 48 MiB capture limit. [Synced files](#files-and-size-limits) use separate encrypted chunks. Unsupported app-specific formats may lose fidelity.
- Local records use AES-GCM with a random Keychain key. **Settings → Privacy → Lock clipboard history** is off by default. When enabled, opening history or settings requires [macOS device owner authentication](https://developer.apple.com/documentation/localauthentication/lapolicy/deviceownerauthentication). Mac login password and Touch ID are supported on compatible hardware. macOS may allow Apple Watch. The app stores no authentication password.
- The lock protects the interface. Closing history or settings, one minute of inactivity, sleep or a session switch locks it. Capture and configured sync continue while locked. The current system clipboard remains available to other apps.
- Link previews use Link Presentation and contact the website. They load on click unless automatic loading is enabled. No developer analytics or server is involved.

## Sync

Sync starts off. In **Settings → Sync**, choose a shared folder or [connect directly to an FTP or SFTP server](#ftp-and-sftp). Only one destination is active at a time.

### Sync timing

Each device has its own schedule under **Settings → Sync**. **Download interval (seconds)** accepts a positive whole number and defaults to 30. **Uploads** defaults to **Instant**, which starts an upload when an eligible copy or deletion is saved. Choose **Every 30 seconds** to send queued changes together. A shorter download interval won't send a batch early.

Use **Sync now** to send pending changes and check for incoming items immediately. You can also right-click the Mac menu bar icon or Windows tray icon to access it. On iOS, automatic sync runs while Impono is active. Delivery time also depends on the provider.

### Files and size limits

Update both devices and enable sync before copying regular files in Finder or Windows Explorer. On the other desktop, open Impono history, select the copy and press Enter in a destination folder. Impono restores the filenames and contents from the encrypted copy. Folders, symbolic links, Windows UNC paths and selections containing unsupported items stay local. Copy older path-only entries again from the original files to share them.

Under **Settings → Sync**, set **Don’t sync anything bigger than** on each device. The default **0 MB** sets no sync limit. A positive value limits both uploads and imports. Each MB counts as 1,048,576 bytes. Impono adds up the file sizes in a selection and skips the whole selection if it exceeds the limit. Copy those files again after raising the limit. Changing the limit leaves existing synced copies in place.

Pasting creates temporary, decrypted files on the destination device. Impono periodically removes temporary copies older than an hour. Files pasted into your own folder stay there.

### Recover an existing connection

If sync is off after an update, open **Settings → Sync** on macOS or iOS. Choose the original service and **Join existing**. When **Use saved sync key from Keychain** is on, Impono can verify your history without displaying or copying the key. If the key is unavailable, enter the original sync key from a connected device. Keep it private.

For SFTP, re-enter the host, port, username, password and original parent directory. Impono appends `Impono History` itself. Verify the server fingerprint, then use **Test connection** with the saved key to verify the existing history. **Enable sync** checks again before saving the connection and resuming transfers. A failed join leaves the old key intact.

If the original archive is gone and you want to start again from local history, choose **New history**. On macOS and iOS, turn on **Use saved sync key from Keychain** to keep using your original key at a trusted destination. Otherwise Impono generates a new key. Reusing the key cannot restore missing remote files. Enabling sync uploads your saved local history.

On a fresh Mac launch, `open /Applications/Impono.app --args --recover-sftp` opens the SFTP join form. Never put passwords or keys on the command line.

The Apple apps migrate the legacy `folder` preference on startup. They save the active connection in `Impono/Sync.json` in the app’s private Application Support directory, outside the clipboard archive. On the Mac release this is `~/Library/Containers/app.impono.mac/Data/Library/Application Support/Impono/Sync.json`. The file contains a folder bookmark or a server label and Keychain references. Passwords and sync keys stay in Keychain. Disconnecting clears the active destination and removes the current server credentials while retaining the sync key for recovery.

### Shared folders

Select a shared folder in iCloud Drive, Google Drive, OneDrive or another file provider. Sign in through the provider and keep the chosen folder available offline. The provider must support folder access and read/write operations on each device. On iOS, choose a provider available through Files.

1. Choose **New history** on the first device, then select a parent folder. Impono creates an encrypted **Impono History** subfolder.
2. Wait until the provider has downloaded that folder on the other device. Choose **Join existing**, enter the key shown by **Show sync key** on the first device and select the same parent folder.
3. Choose **Sync now** on both devices. A new copy should appear in the other history. Select it there to use it. Sync never automatically replaces the receiving device’s live clipboard.

### FTP and SFTP

Use **SFTP** for an in-house server or NAS. The clients connect directly to your host. No cloud drive, mounted volume or external relay is needed. Allow local network access if prompted.

1. Prepare an existing parent directory and a dedicated account with permission to list, create, read, write, rename and delete entries there. Use a separate directory for each independent history.
2. Select **SFTP** under **Settings → Sync → Service**. Enter the hostname or IP address without a URL scheme, port (22 by default), username, password and parent path. Use `.` for the login directory, or a path such as `/team/clipboard` relative to the server's visible filesystem.
3. Choose **Read server fingerprint**. Compare the SHA256 fingerprint with a trusted copy from the server administrator. Confirm only if it matches. Impono checks the saved fingerprint before sending the password. A changed fingerprint stops sync. Verify any key rotation before reconnecting.
4. On macOS and iOS, **Browse server folders** lets you select an SFTP parent after verifying the fingerprint. A NAS may start you at a read-only list of shares. Open a writable share, such as your personal `home` folder if available, and choose **Use this folder**. Select **Test connection** to list the parent. With **Join existing** and a valid-length key, the Apple apps check the history directory and authenticate `key.impono` instead. Browsing and testing are read-only. They leave sync off and do not save credentials or test write access.
5. Select **New history** on the first device and enable sync. Impono creates `Impono History` inside the parent. On every other device select **Join existing**, use the same parent and enter the sync key from the first device. The sync key is separate from the server password. Keep a private backup of the key.
6. To change the server or password, copy the sync key securely, disconnect and rejoin. Disconnecting removes the saved server profile on that device and leaves the remote history intact.

**FTP** uses passive data connections and defaults to port 21. [Plain FTP exposes login credentials in transit](https://www.rfc-editor.org/rfc/rfc2577.html#section-4). The app requires acknowledgement before enabling FTP. Use SFTP wherever possible. FTPS and SSH private-key login are not supported.

Impono encrypts history files before upload. The server can observe filenames, sizes and timing. Server credentials stay in Apple Keychain or in a Windows DPAPI-protected profile. File transfers use temporary filenames and rename completed uploads. A deletion marker is written before the corresponding remote clip is removed.

### Retention and disconnection

Keep a safe copy of the sync key. Disconnect stops future transfers and leaves encrypted files in place.

Deletion wins over stale replicas and the shortest connected retention period applies to shared records. Small authenticated deletion markers remain to prevent reimport. To remove the entire remote store, disconnect every device and remove the Impono History folder from the provider. Provider backups and trash may persist.

## Windows and iOS

### iPhone and iPad preview

Open `iOS/ImponoMobile.xcodeproj` and select the Impono scheme with an iOS 17+ simulator. Use **Product → Run** for the app and **Product → Test** for the isolated pasteboard and encrypted merge tests. For hardware, select a signing team and a unique bundle identifier.

Use **Save from clipboard** to import a copy. The play button optionally watches clipboard changes while the app is active. iOS may prompt for permission. Tap a card to copy, then use Paste in the destination app. Hold a card for plain text and deletion. The iOS app uses device model as the source for local imports and preserves the original app name on synced clips. Hardware keyboard shortcuts apply inside Impono. There is no global overlay, login startup, continuous background monitoring or cross-app keystroke injection on iOS. See [Apple’s background execution guidance](https://developer.apple.com/forums/thread/685525) and [paste control documentation](https://developer.apple.com/documentation/uikit/uipastecontrol).

### Windows

Use Windows 11 22H2 or newer on x64. Download the standalone Windows EXE from the [latest release](https://github.com/gdandersson/impono/releases/latest), save it in a permanent folder and run it. The EXE includes .NET and is unsigned. When updating, quit Impono first. If you change the executable name or location, turn Start on login off and on again to update the path. Enable recording in Settings. Left-click the tray icon or press **Ctrl+Shift+V** to open history. Right-click for the menu. Use Enter to paste or Shift+Enter for plain text. Windows Hello protects the interface when enabled. The local encryption key and sync key are protected by Windows DPAPI for the current user. [Clipboard exclusion markers](https://learn.microsoft.com/en-us/windows/win32/dataxchg/clipboard-formats) and known password manager sources are skipped. Impono skips clipboard data carrying either Windows history or cloud policy marker.

With .NET 10 SDK installed, build the self-contained Windows client from the repository root.

```sh
dotnet publish Windows/Client -c Release -r win-x64 --self-contained true -p:PublishProfile=Standalone -p:DebugType=None -p:DebugSymbols=false -o .build/Windows/Impono
```

The Windows app is cross-compiled. Its desktop interactions still need a Windows test, especially focus restoration, Windows Hello, startup, multiple displays and paste into elevated apps. Windows link cards load page titles on request. File paths and rich formats can be platform-specific.

### Sync compatibility checks

For server integration tests, install `asyncssh` and `pyftpdlib` in a Python virtual environment, then run `python Scripts/check-servers.py` with Swift and .NET 10 on your PATH. The script starts temporary loopback servers with synthetic credentials and exchanges encrypted data between the Swift and .NET implementations. It checks host pinning, wrong keys, creation, joining, large payloads and deletions. The regular Swift suite skips the live-server case unless the script is running.

Run `bash Scripts/check-sync.sh` on macOS with Swift and .NET 10. The test uses disposable keys and an isolated temporary directory. Swift and .NET exchange records in both directions, including Unicode, UTC dates, binary data and deletions. The test also checks wrong-key rejection. Production sync uses the existing Mac 1.0 format. Each file is an AES-GCM combined box authenticated with its exact filename. Records are binary property lists. The Windows client uses the MIT-licensed [plist-cil](https://github.com/claunia/plist-cil) library to read and write them. Test real providers using a separate folder and synthetic content before connecting an existing history.

## Publish a GitHub release

From a clean `main` checkout on your Mac, choose a new version and run one command.

```sh
./release 1.02
```

This publishes a public release to [gdandersson/impono](https://github.com/gdandersson/impono/releases). It pushes all local commits on `main` along with a release commit and annotated tag. The version is explicit so rerunning the command cannot bump it again. The build number advances automatically on all three platforms.

Before committing your changes, add public release notes as consecutive bullet lines immediately under `Unreleased` in `CHANGELOG.txt`. A blank line ends that section. The command moves those lines into a dated entry and generates `RELEASE-<version>.md` with download and installation details.

Run `./release --dry-run 1.02` to check credentials, run tests, sign and verify builds in temporary storage. It contacts Apple for credential validation and a signing timestamp. It skips notarization submission, Git changes and publication.

### One-time setup

- Use an Apple silicon Mac with Xcode, an iPhone Simulator running iOS 17 or later, Python 3.11+, .NET 10 SDK and the GitHub CLI. The script also recognizes a local SDK at `.build/dotnet/dotnet`. It sets up the loopback test dependencies in `.build/server-test` if needed.
- Set `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in the ignored `Local.xcconfig`. Install the matching Developer ID Application certificate and private key in Keychain.
- Store Apple credentials once using `xcrun notarytool store-credentials impono` and follow the prompts. Set `IMPONO_NOTARY_PROFILE` to use another Keychain profile. Keep credentials out of the repository.
- Authenticate with `gh auth login` and confirm Git can push to `origin` on GitHub. The account needs write permission for the repository, branch, tags and releases.

### Verification and recovery

The command tests a snapshot of the current commit, including Swift Debug and Release, Windows interoperability, local FTP/SFTP and iOS Simulator tests. It packages a standalone unsigned Windows x64 EXE, an Apple silicon iOS Simulator preview and a universal Developer ID Mac app. It waits for Apple to accept the Mac app, staples the ticket, repackages it and checks the extracted app with Gatekeeper. The EXE, both ZIPs and `SHA256SUMS.txt` go into `dist/v<version>/`.

The command pushes the branch and tag atomically, uploads the four files to a GitHub draft, compares their sizes and SHA-256 digests, then publishes and checks the public release. This workflow does not submit to the App Store.

If a network connection fails, rerun the same command from the same checkout. Keep `.build/releases/v<version>/` and `dist/v<version>/` intact. The saved Apple submission ID and GitHub draft let the command resume. It stops on conflicting tags or assets. For a rejected Apple submission, review the saved notarization log before preparing a corrected build with a new version.

## Manual macOS build

**Settings → About** shows the installed version and build number. Release builds use a separate sandbox from local development builds. Quit the development copy before launching the release and grant the release copy Accessibility permission for automatic paste.

To build a universal release, use a Developer ID Application certificate and set your team in `Local.xcconfig`. Run the following from the project root.

```sh
xcodebuild -project Impono.xcodeproj -scheme Impono -xcconfig Local.xcconfig \
  -configuration Release -derivedDataPath .build/Distribution -destination 'generic/platform=macOS' 'ARCHS=arm64 x86_64' \
  ONLY_ACTIVE_ARCH=NO CODE_SIGN_STYLE=Manual 'CODE_SIGN_IDENTITY=Developer ID Application' \
  OTHER_CODE_SIGN_FLAGS=--timestamp DEAD_CODE_STRIPPING=YES STRIP_INSTALLED_PRODUCT=YES DEPLOYMENT_POSTPROCESSING=YES build
```

The signed app is in `.build/Distribution/Build/Products/Release/`. Signing and notarization are separate steps. Include the MIT license with the distributed app.

## Development and release

- `Core/` is the Foundation-only Swift package library for records, classification, privacy rules, filtering, navigation, retention and plain-text behavior. `App/` contains the macOS UI, system integrations and encrypted storage. The iOS client also compiles the shared vault, search parser and localizations. Windows uses a native .NET client and a portable archive library.
- Run `swift test` and `swift test -c release`. The tests use temporary archives, synthetic content and an isolated pasteboard. To save offscreen UI renders, point `IMPONO_SNAPSHOTS` at an existing directory and run `swift test --filter InterfaceTests`.
- Debug builds use the Apple Development signing identity specified in `Debug.xcconfig`. Set `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in the ignored `Local.xcconfig` at the project root or select your team in Xcode. Use the same team, development certificate, bundle ID and output path across builds. Ad hoc signing can invalidate the saved event-posting grant after a rebuild.
- Run `xcodebuild -project Impono.xcodeproj -scheme Impono -configuration Debug -derivedDataPath .build/Localized -destination platform=macOS build`. The app appears in `.build/Localized/Build/Products/Debug/`.
- Before submission, choose the developer team and a registered bundle identifier, archive with distribution signing, verify the privacy manifest against the shipping binary, publish the privacy policy and support URLs, and complete App Store Connect privacy and export compliance questions. Explain clipboard consent, the recording indicator, optional event posting and folder sync in review notes. Check [Apple’s App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and [required reason declarations](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons).
- Test on a clean signed installation with access granted and denied. Exercise rich and plain paste in TextEdit, image paste in Preview, full-screen and multi-monitor focus, shortcut conflicts, canceled authentication, login startup, sleep and two physical Macs using each provider. Verify disconnected edits, deletion, key mismatch and reconnection. These steps require real system accounts and permissions.
