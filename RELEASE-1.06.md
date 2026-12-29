# Impono v1.06 · Build 18

## What’s new

- Windows now ships as one standalone x64 executable with .NET included. Download and run the EXE directly. The release script verifies the single-file package and its version before publication.
- Copy regular files in Finder or Windows Explorer and paste them on another desktop. Impono encrypts the file contents in chunks. Update both devices before copying files.
- Set a size limit per device in Sync settings. The default of 0 MB allows unlimited transfers. File cards show filenames and sizes in MB on Mac, Windows and iOS. Older path-only entries show filenames.
- Uploads start immediately by default, with an option to batch them every 30 seconds. Set the download interval separately on each device. It defaults to 30 seconds. These settings are available in all 19 languages.
- Choose Sync now in the Mac menu bar or Windows tray menu to send and receive changes immediately.
- The menu bar and tray icons spin during transfers, continue across queued uploads and stop as soon as sync finishes. Idle checks leave the icon alone. Windows restores the tray icon after Explorer restarts.
- Mac and Windows show a share icon on clips received from other devices. New local Windows clips show the source app icon when available.
- Windows now uses the Mac app artwork, highlights the selected card with a mint outline and checkmark, and closes history with Escape even when search has focus. Settings has a window border, five tabs and a labelled sync key field.

## Downloads

- `Impono-1.06-macOS-universal.zip` — macOS 14 or later, Apple silicon and Intel. Signed with Developer ID and notarized by Apple. Extract and move Impono to Applications.
- `Impono-1.06-Windows-x64.exe` — standalone app for Windows 11 22H2 or later on x64. Save and run the EXE directly. It includes .NET and is unsigned.
- `Impono-1.06-iOS-Simulator-arm64-preview.zip` — Xcode’s iOS Simulator on Apple silicon only.
- `SHA256SUMS.txt` — SHA-256 checksums for all three downloads.

See the [setup guide](https://github.com/gdandersson/impono/blob/main/README.md) for installation, permissions and sync.
