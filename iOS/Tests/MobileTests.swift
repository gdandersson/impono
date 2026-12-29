import UIKit
import XCTest
@testable import Impono

@MainActor
final class MobileTests: XCTestCase {
    func testSyncFromPhoneAndBack() async throws {
        let board = UIPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            UIPasteboard.remove(withName: board.name)
            try? FileManager.default.removeItem(at: root)
        }
        let model = MobileModel(board: board, store: try Archive(root.appendingPathComponent("iOS"), secret: Keys.random()))
        model.folder = nil
        model.locked = false
        await model.refresh()
        let remote = try Archive(root.appendingPathComponent("Shared"), secret: Keys.random())
        let desktop = Vault()
        _ = try await desktop.initialize(Archive(root.appendingPathComponent("Desktop"), secret: Keys.random()), days: 30)
        board.setItems([["public.utf8-plain-text": "let index = 2", "public.rtf": Data("{\\rtf1 let index = 2}".utf8)]])
        await model.capture()
        let code = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(code.kind, .code)
        _ = try await model.vault.merge(remote, days: 30)
        let received = try await desktop.merge(remote, days: 30)
        let captured = try await model.vault.fetch(code.id)
        XCTAssertEqual(received.rows, [captured.forStorage(receivedViaSync: true).summary])
        let rich = try await desktop.fetch(code.id)
        XCTAssertNotNil(rich.items.first?["public.rtf"])
        _ = try await desktop.delete([code.id])
        let url = "https://example.com/"
        let link = Clip(source: "Desktop", kind: .link, text: url, items: [["public.utf8-plain-text": Data(url.utf8)]])
        _ = try await desktop.insert(link)
        _ = try await desktop.merge(remote, days: 30)
        model.apply(try await model.vault.merge(remote, days: 30))
        XCTAssertEqual(model.rows, [link.forStorage(receivedViaSync: true).summary])
        let copied = await model.copy(link.id, plain: false)
        XCTAssertTrue(copied)
        XCTAssertEqual(board.string, url)
    }

    func testCaptureAndRestore() async throws {
        let board = UIPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            UIPasteboard.remove(withName: board.name)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try Archive(root, secret: Keys.random())
        let model = MobileModel(board: board, store: store)
        model.folder = nil
        model.locked = false
        await model.refresh()
        board.string = "#FF00FF"
        await model.capture()
        let swatch = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(swatch.kind, .color)
        board.setItems([["public.utf8-plain-text": "skip this", "com.impono.private": Data([1])]])
        await model.capture()
        XCTAssertEqual(model.rows.count, 1)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        board.image = image
        await model.capture()
        let picture = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(picture.kind, .image)
        let plain = await model.copy(swatch.id, plain: true)
        XCTAssertTrue(plain)
        XCTAssertEqual(board.string, "#FF00FF")
        let copied = await model.copy(picture.id, plain: true)
        XCTAssertTrue(copied)
        XCTAssertNotNil(board.image)
        model.locked = true
        let locked = await model.copy(swatch.id, plain: false)
        XCTAssertFalse(locked)
        XCTAssertNotNil(board.image)
        model.locked = false
        await model.remove([picture.id])
        XCTAssertEqual(model.rows, [swatch])
        XCTAssertTrue(try store.ids(deleted: true).contains(picture.id))
    }
}
