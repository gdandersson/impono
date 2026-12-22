# Impono v1.01 · Build 4

Impono can now sync encrypted clipboard history directly through a server you control. Sync stays off until you enable it.

## What’s new

- Choose **SFTP** or **FTP** in **Settings → Sync**. Set the host, port, username, password and parent directory. SFTP checks the server fingerprint before sending credentials. Plain FTP sends login details in clear text, so we recommend SFTP.
- Use **Test connection** to check login and directory access before enabling sync. The test only reads the directory listing. It doesn’t store credentials, upload clips or check write permissions.
- Share history across macOS, Windows and iOS using the same encrypted archive format. Create a history on one device, then use **Join existing** with the same parent folder and sync key on the others. Deletions and the shortest connected retention period apply across devices.
- All 19 supported languages include the new settings and connection messages.

## Downloads

| File | Requirements and installation |
| --- | --- |
| `Impono-1.01-macOS-universal.zip` | macOS 14 or later, Apple silicon or Intel. Extract and move Impono to Applications. Signed with Developer ID and notarized by Apple. The ZIP includes the stapled notarization ticket. |
| `Impono-1.01-Windows-x64-preview.zip` | Windows 11 22H2 or later, x64. Extract the entire folder and run Impono.exe. This self-contained preview is unsigned. Windows desktop interactions still need testing on Windows. |
| `Impono-1.01-iOS-Simulator-arm64-preview.zip` | For Xcode’s iOS Simulator on Apple silicon only. For a physical iPhone or iPad, build and sign the iOS project in Xcode. |
| `SHA256SUMS.txt` | SHA-256 checksums for the three ZIP files. |

On macOS, open history with **⇧⌘V** and press **Return** to paste. Allow Accessibility access for direct paste. On Windows, use **Ctrl+Shift+V**. On iOS, save a clip while Impono is active, then tap a history item to copy it for pasting in another app.

See the [setup guide](https://github.com/gdandersson/impono/blob/v1.01/README.md#sync) for folder and server configuration.
