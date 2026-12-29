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
            let urls = ["Mac copy 🌱.bin", "empty.txt"].map { root.appendingPathComponent($0) }
            try Data(repeating: 91, count: 4_194_305).write(to: urls[0])
            try Data().write(to: urls[1])
            let selection = Clip(source: "Finder", kind: .file, text: "local path",
                                 items: urls.map { ["public.file-url": Data($0.absoluteString.utf8)] })
            _ = try await vault.insert(selection, files: urls)
            for url in urls { try FileManager.default.removeItem(at: url) }
            for value in ["Swift 🌱", "Delete me"] {
                _ = try await vault.insert(Clip(source: "Swift", bundleID: "test.swift", kind: .text,
                                                text: value, items: [["public.utf8-plain-text": Data(value.utf8)]]))
            }
        }
        let rows = try await vault.merge(remote, days: 30).rows
        if !first {
            guard rows.count == 3, rows.contains(where: { $0.text == "Swift 🌱" && !$0.receivedViaSync }),
                  let other = rows.first(where: { $0.text == "Windows ✓" }),
                  other.receivedViaSync,
                  abs(other.date.timeIntervalSinceNow) < 120,
                  try await vault.fetch(other.id).items == [["public.png": Data([0, 1, 255])]]
            else { throw StorageError.invalid }
            guard let file = rows.first(where: { $0.text == "Windows file.bin" }), file.receivedViaSync else { throw StorageError.invalid }
            defer { Archive.cleanPastes(id: file.id) }
            let pasted = try await vault.forPaste(file.id)
            guard let bytes = pasted.items.first?["public.file-url"],
                  let url = URL(string: String(decoding: bytes, as: UTF8.self)),
                  url.lastPathComponent == file.text, try Data(contentsOf: url) == Data(repeating: 72, count: 5_000_001)
            else { throw StorageError.invalid }
            print("Swift read the Windows record and applied its deletion.")
        }
    }
}
