# Impono v1.05 · Build 8

## What’s new

- Preserve SFTP status codes when a directory listing fails after opening. Added a NAS test covering a missing history, a read-only root and recovery in a writable home share with the original key.
- Added a read-only SFTP parent folder picker on macOS and iOS. Try a direct child for the login directory before its absolute spelling, and suggest choosing a writable share when the server denies creation.
- Moved the history choice next to Test connection on macOS and iOS. When SFTP reports a missing history during a join, explain how to choose a different parent or start a new history without changing the saved key automatically.
- On Mac and iOS, resolve relative SFTP paths on the server and show the parent path when testing. Report folder creation, upload and rename errors separately. Joining now tests the history and its key before enabling sync.
- Added an explicit option to reuse a saved Keychain sync key for a new history. Updated setup guidance and translations in all 19 languages.

## Downloads

- `Impono-1.05-macOS-universal.zip` — macOS 14 or later, Apple silicon and Intel. Signed with Developer ID and notarized by Apple. Extract and move Impono to Applications.
- `Impono-1.05-Windows-x64-preview.zip` — unsigned, self-contained Windows 11 22H2+ x64 preview. Extract the entire folder and run Impono.exe.
- `Impono-1.05-iOS-Simulator-arm64-preview.zip` — Xcode’s iOS Simulator on Apple silicon only.
- `SHA256SUMS.txt` — SHA-256 checksums for all three ZIP files.

See the [setup guide](https://github.com/gdandersson/impono/blob/v1.05/README.md) for installation, permissions and sync.
