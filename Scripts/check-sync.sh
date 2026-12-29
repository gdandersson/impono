#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc Core/History.swift App/Localizations.swift App/SyncSchedule.swift App/Vault.swift App/FileTransfer.swift Tests/Interop/SwiftPeer.swift -o "$work/peer"
dotnet build Windows/Checks
"$work/peer" "$work" write
dotnet run --no-build --project Windows/Checks -- "$work"
"$work/peer" "$work" read
