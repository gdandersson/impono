import XCTest
import AppKit
import Carbon.HIToolbox
import ImponoCore
@testable import Impono

final class IntegrationTests: XCTestCase {
    private var temp: URL!
    override func setUp() {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: temp)
    }
    private func archive(_ name: String) throws -> Archive {
        try Archive(temp.appendingPathComponent(name), secret: Keys.random())
    }
    private func sample(days: Int = 0) -> Clip {
        Clip(date: Date().addingTimeInterval(-Double(days) * 86400), source: "Example",
             kind: .text, text: "private test value", items: [["public.rtf": Data([1, 2, 3])]])
    }

    func testEncryptionAndTamperDetection() throws {
        let store = try archive("device")
        let clip = sample()
        try store.put(clip)
        XCTAssertEqual(try store.load(clip.id), clip)
        XCTAssertThrowsError(try archive("device"))
        var data = try Data(contentsOf: store.url(clip.id))
        XCTAssertNil(data.range(of: Data(clip.text.utf8)))
        data[14] ^= 1
        try data.write(to: store.url(clip.id))
        XCTAssertThrowsError(try store.load(clip.id))
    }

    func testJoiningRequiresExistingFolderAndMatchingKey() throws {
        let key = Keys.random()
        XCTAssertThrowsError(try Archive(temp, secret: key, create: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
        let remote = try Archive(temp, secret: key)
        let clip = sample()
        try remote.put(clip)
        XCTAssertThrowsError(try Archive(temp, secret: Keys.random(), create: false))
        let joined = try Archive(temp, secret: key, create: false)
        XCTAssertEqual(try joined.load(clip.id), clip)
    }

    func testShorterRetentionPropagates() async throws {
        let remote = try archive("shared")
        let old = sample(days: 10)
        try remote.put(old)
        let device = Vault()
        _ = try await device.initialize(archive("local"), days: 7)
        let result = try await device.merge(remote, days: 7)
        XCTAssertTrue(result.rows.isEmpty)
        XCTAssertEqual(try remote.ids(deleted: true), [old.id])
    }

    @MainActor func testPlainImagePastePreservesBytes() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        board.setData(bytes, forType: .png)
        let clip = try XCTUnwrap(Clipboard.capture(board, app: nil))
        XCTAssertEqual(clip.kind, .image)
        XCTAssertTrue(Clipboard.write(clip, plain: true, to: board))
        XCTAssertEqual(board.data(forType: .png), bytes)
    }

    @MainActor func testHTMLOnlyPlainPaste() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(Data("<html><body><b>Hello</b><script>hidden</script></body></html>".utf8), forType: .html)
        let clip = try XCTUnwrap(Clipboard.capture(board, app: nil))
        XCTAssertTrue(Clipboard.write(clip, plain: true, to: board))
        XCTAssertEqual(board.string(forType: .string), "Hello")
        XCTAssertNil(board.data(forType: .html))
    }

    func testRestartRetentionAndDeletion() async throws {
        let store = try archive("local")
        let vault = Vault()
        let old = sample(days: 31), recent = sample(days: 4)
        try store.put(old)
        try store.put(recent)
        let opened = try await vault.initialize(store, days: 30)
        XCTAssertEqual(opened.rows, [recent.summary])
        XCTAssertEqual(try store.ids(), [recent.id])
        _ = try await vault.delete([recent.id])
        let relaunched = try await Vault().initialize(store, days: 30)
        XCTAssertTrue(relaunched.rows.isEmpty)
    }

    func testTwoWaySyncAndOfflineDeletion() async throws {
        let a = Vault(), b = Vault()
        let folder = try archive("shared")
        _ = try await a.initialize(archive("a"), days: 30)
        _ = try await b.initialize(archive("b"), days: 30)
        let first = sample(days: 1), second = sample()
        _ = try await a.insert(first)
        _ = try await b.insert(second)
        _ = try await a.merge(folder, days: 30)
        let merged = try await b.merge(folder, days: 30)
        XCTAssertEqual(merged.rows, [second.summary, first.summary])
        _ = try await a.delete([first.id])
        _ = try await a.merge(folder, days: 30)
        let again = try await b.merge(folder, days: 30)
        XCTAssertEqual(again.rows, [second.summary])
        XCTAssertEqual(try folder.ids(), [second.id])
        XCTAssertEqual(try folder.ids(deleted: true), [first.id])
    }

    @MainActor func testPrivatePasteboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("#ff00ff", forType: .string)
        item.setData(Data([1,2]), forType: .rtf)
        XCTAssertTrue(board.writeObjects([item]))
        let clip = try XCTUnwrap(Clipboard.capture(board, app: nil))
        XCTAssertEqual(clip.kind, .color)
        XCTAssertTrue(Clipboard.write(clip, plain: true, to: board))
        XCTAssertEqual(board.string(forType: .string), "#ff00ff")
        XCTAssertNil(board.data(forType: .rtf))
        board.clearContents()
        let secret = NSPasteboardItem()
        secret.setString("sensitive", forType: .string)
        secret.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        let ordinary = NSPasteboardItem()
        ordinary.setString("ordinary", forType: .string)
        board.writeObjects([ordinary, secret])
        XCTAssertNil(try Clipboard.capture(board, app: nil))
    }

    func testShortcutSafety() {
        XCTAssertEqual(Action.history.initial.label, "⇧⌘V")
        XCTAssertEqual(Action.plain.initial.label, "⇧↩")
        XCTAssertFalse(Shortcut(kVK_ANSI_V, .command).valid(for: .history))
        XCTAssertFalse(Shortcut(kVK_ANSI_C, .command).valid(for: .history))
        XCTAssertFalse(Shortcut(kVK_ANSI_G, []).valid(for: .paste))
        XCTAssertTrue(Shortcut(kVK_ANSI_P, [.control, .shift]).valid(for: .paste))
    }
}
