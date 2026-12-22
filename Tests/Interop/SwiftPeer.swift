import Foundation

@main
struct SwiftPeer {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let first = CommandLine.arguments[2] == "write"
        let remote = try Archive(root.appendingPathComponent("Shared"), secret: Data(0..<32), create: first)
        let local = try Archive(root.appendingPathComponent("Local"), secret: Data(32..<64))
        let vault = Vault()
        _ = try await vault.initialize(local, days: 30)
        if first {
            for value in ["Swift 🌱", "Delete me"] {
                _ = try await vault.insert(Clip(source: "Swift", bundleID: "test.swift", kind: .text,
                                                text: value, items: [["public.utf8-plain-text": Data(value.utf8)]]))
            }
        }
        let rows = try await vault.merge(remote, days: 30).rows
        if !first {
            guard rows.count == 2, rows.contains(where: { $0.text == "Swift 🌱" }),
                  let other = rows.first(where: { $0.text == "Windows ✓" }),
                  abs(other.date.timeIntervalSinceNow) < 120,
                  try await vault.fetch(other.id).items == [["public.png": Data([0, 1, 255])]]
            else { throw StorageError.invalid }
            print("Swift read the Windows record and applied its deletion.")
        }
    }
}
