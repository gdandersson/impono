# Impono v1.02 · Build 5

## What’s new

- Added Relaunch Impono to the automatic paste alert and General settings so macOS can refresh a cached denial after Accessibility is enabled. The replacement waits for the old process to release its shortcut. No pending paste is replayed.
- Matched the macOS menu bar, History, Settings, About and welcome screen to the app icon. An orange pause badge indicates inactive capture. Updated guidance in all 19 languages.
- Added a single release command that tests and builds all three platforms, signs and notarizes the Mac app, checks the packaged downloads and publishes a verified GitHub release.
- Added a dry run and recovery for interrupted notarization and GitHub uploads.

## Downloads

- `Impono-1.02-macOS-universal.zip` — macOS 14 or later, Apple silicon and Intel. Signed with Developer ID and notarized by Apple. Extract and move Impono to Applications.
- `Impono-1.02-Windows-x64-preview.zip` — unsigned, self-contained Windows 11 22H2+ x64 preview. Extract the entire folder and run Impono.exe.
- `Impono-1.02-iOS-Simulator-arm64-preview.zip` — Xcode’s iOS Simulator on Apple silicon only.
- `SHA256SUMS.txt` — SHA-256 checksums for all three ZIP files.

See the [setup guide](https://github.com/gdandersson/impono/blob/v1.02/README.md) for installation, permissions and sync.
