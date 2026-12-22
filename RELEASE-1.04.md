# Impono v1.04 · Build 7

## What’s new

- macOS and iOS now migrate saved sync destinations from preferences to an atomic settings file in Application Support. Server logins and encryption keys stay in Keychain.
- Added “Use saved sync key from Keychain” in all 19 languages. When a key remains without a connection, setup defaults to joining an existing history. On Mac, launching with `--recover-sftp` opens SFTP setup through the normal unlock screen.
- Joining authenticates the existing history before saving new credentials. Failed attempts and connecting a different history preserve the previous key. Added migration, disconnect, key preservation and FTP/SFTP recovery tests.

## Downloads

- `Impono-1.04-macOS-universal.zip` — macOS 14 or later, Apple silicon and Intel. Signed with Developer ID and notarized by Apple. Extract and move Impono to Applications.
- `Impono-1.04-Windows-x64-preview.zip` — unsigned, self-contained Windows 11 22H2+ x64 preview. Extract the entire folder and run Impono.exe.
- `Impono-1.04-iOS-Simulator-arm64-preview.zip` — Xcode’s iOS Simulator on Apple silicon only.
- `SHA256SUMS.txt` — SHA-256 checksums for all three ZIP files.

See the [setup guide](https://github.com/gdandersson/impono/blob/v1.04/README.md) for installation, permissions and sync.
