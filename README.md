# Impono

Impono is a macOS 14+ clipboard history app. Open `Impono.xcodeproj` in Xcode 16 or newer and run the Impono scheme. Debug and Release have separate bundle identifiers, preferences and local stores. Use a stable development signing identity for repeatable Keychain access, login item registration and macOS permission testing.

## Using Impono

Choose **Enable history** on first launch. The filled clipboard in the menu bar indicates capture. Left-click it to toggle history. Right-click or Control-click for the menu. Use the pause button beside Settings in history to stop recording new copies. It changes to a play button to resume. If macOS prompts for clipboard access, background capture needs permission to read changes from other apps. [Apple describes the pasteboard access controls here](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-86972).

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

Return restores the selected clip to the clipboard and sends ⌘V to the original app when it has focus. If macOS blocks automatic paste, click **Request access** in the alert or under **Settings → General**. Allow Impono in **System Settings → Privacy & Security → Accessibility**. If the app is already listed but paste is blocked, remove the old entry, click **Show Impono in Finder**, drag that app into Accessibility, and enable it. Return to the destination app and select the clip again. Impono never replays a paste automatically after a permission change. If access is unavailable, paste manually with ⌘V. Impono cancels automatic paste if you switch to another app or replace the clipboard. The destination app determines whether it accepts a paste. [Apple Developer Technical Support discusses these limits](https://developer.apple.com/forums/thread/848711).

**Settings → Shortcuts** accepts letters, numbers and Space with Command, Option or Control, plus optional Shift. Paste actions can also use Return or Tab. Shortcuts use physical US key positions. Normal copy and paste shortcuts are reserved.

## Appearance and languages

Impono follows macOS light and dark appearance, including changes while a window is open. By default it uses the preferred supported language from macOS. Open **Settings → General → Language** to choose a language immediately. The choice persists across launches. Select **System default** to follow macOS again.

The 19 languages are English, Czech, Danish, Dutch, French, German, Hebrew, Italian, Japanese, Korean, Polish, Portuguese, Russian, Simplified Chinese, Spanish, Traditional Chinese, Swedish, Norwegian Bokmål and Finnish. Hebrew mirrors the interface and the direction of keyboard navigation. Copied material stays in its original language.

For new interface text, add a case to `Message` in `App/Localizations.swift`, call `tr` with that case, and add its translation to each `App/Localization/*.lproj/Localizable.strings` file. Keep preference keys, stored data and folder names independent of display language. `LocalizationTests` checks the resources directly for missing, blank or extra keys and incorrect placeholder counts.

## History and privacy

- Retention defaults to 30 days. Changing it immediately prunes older clips. Capture checks the pasteboard change count about every 350 ms. Very fast copies can be missed. Source attribution uses an advertised source bundle ID or the frontmost app at sampling time.
- The monitor rejects an entire copy if any item has a recognized sensitive or transient marker. It also excludes known password manager sources. Unmarked secrets can still be recorded. Pause before copying anything sensitive.
- Supported representations include text, RTF, RTFD, HTML, URLs, image data, PDF, colors and file references. The stored payload limit is 48 MiB per copy. Files are references and may be inaccessible on other Macs. Unsupported app-specific formats may lose fidelity.
- Local records use AES-GCM with a random Keychain key. **Settings → Privacy → Lock clipboard history** is off by default. When enabled, opening history or settings requires [macOS device owner authentication](https://developer.apple.com/documentation/localauthentication/lapolicy/deviceownerauthentication). Mac login password and Touch ID are supported on compatible hardware. macOS may allow Apple Watch. The app stores no authentication password.
- The lock protects the interface. Closing history or settings, one minute of inactivity, sleep or a session switch locks it. Capture and configured sync continue while locked. The current system clipboard remains available to other apps.
- Link previews use Link Presentation and contact the website. They load on click unless automatic loading is enabled. No developer analytics or server is involved.

## Sync

Sync starts off. In **Settings → Sync**, select iCloud Drive, Google Drive or another Finder provider. Sign in through the provider and keep the chosen folder available offline. Select **New history** on the first Mac, then choose a parent folder. Impono creates an encrypted **Impono History** subfolder. On the other Mac choose **Join existing**, supply the key shown on the first Mac and select the same parent folder after its contents have downloaded.

Both Macs share all retained clips. They check for changes roughly every 30 seconds while running. **Sync Now** runs a check immediately. Sync updates history without overwriting the receiving Mac’s live clipboard. File transport and delivery time depend on the provider. Keep a safe copy of the sync key. Disconnect stops future transfers and leaves encrypted files in place.

Deletion wins over stale replicas and the shortest connected retention period applies to shared records. Small authenticated deletion markers remain to prevent reimport. To remove the entire remote store, disconnect every Mac and remove the Impono History folder from the provider. Provider backups and trash may persist.

## macOS release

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

- `Core/` is the Foundation-only Swift package library for records, classification, privacy rules, filtering, navigation, retention and plain-text behavior. `App/` contains the macOS UI, system integrations and encrypted storage. Other operating systems need their own system adapters and interfaces.
- Run `swift test` and `swift test -c release`. The tests use temporary archives, synthetic content and an isolated pasteboard. To save offscreen UI renders, point `IMPONO_SNAPSHOTS` at an existing directory and run `swift test --filter InterfaceTests`.
- Debug builds use the Apple Development signing identity specified in `Debug.xcconfig`. Set `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in the ignored `Local.xcconfig` at the project root or select your team in Xcode. Use the same team, development certificate, bundle ID and output path across builds. Ad hoc signing can invalidate the saved event-posting grant after a rebuild.
- Run `xcodebuild -project Impono.xcodeproj -scheme Impono -configuration Debug -derivedDataPath .build/Localized -destination platform=macOS build`. The app appears in `.build/Localized/Build/Products/Debug/`.
- Before submission, choose the developer team and a registered bundle identifier, archive with distribution signing, verify the privacy manifest against the shipping binary, publish the privacy policy and support URLs, and complete App Store Connect privacy and export compliance questions. Explain clipboard consent, the recording indicator, optional event posting and folder sync in review notes. Check [Apple’s App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and [required reason declarations](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons).
- Test on a clean signed installation with access granted and denied. Exercise rich and plain paste in TextEdit, image paste in Preview, full-screen and multi-monitor focus, shortcut conflicts, canceled authentication, login startup, sleep and two physical Macs using each provider. Verify disconnected edits, deletion, key mismatch and reconnection. These steps require real system accounts and permissions.
