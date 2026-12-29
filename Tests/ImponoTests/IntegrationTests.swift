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

    @MainActor func testCaptureStartsSyncWithoutPolling() async throws {
        let fixture = SyncStoreTests.Fixture()
        let model = Model(store: fixture.store)
        _ = try await model.vault.initialize(archive("local"), days: 30)
        model.ready = true
        model.locked = false
        let connected = expectation(description: "Initial folder check")
        model.syncActivity = { if !$0 { connected.fulfill() } }
        model.configure(temp, provider: "Other folder", key: fixture.key, joining: false)
        for _ in 0..<300 where model.preparing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(model.issue)
        _ = try XCTUnwrap(model.folder)
        await fulfillment(of: [connected], timeout: 3)
        let remote = try Archive(temp.appendingPathComponent("Impono History"), secret: fixture.key, create: false)
        let uploaded = expectation(description: "Copies uploaded without a timer")
        var started = false
        model.syncActivity = { active in
            if active { started = true }
            else {
                XCTAssertEqual(try? remote.ids().count, 2, "Spinner stopped between uploads")
                uploaded.fulfill()
            }
        }
        let first = sample(), second = sample()
        await model.saveCapture(first, files: [])
        XCTAssertTrue(started)
        await model.saveCapture(second, files: [])
        await fulfillment(of: [uploaded], timeout: 3)
        XCTAssertEqual(try remote.ids(), [first.id, second.id])
        started = false
        let checked = expectation(description: "Manual sync with no new items")
        model.syncActivity = { if $0 { started = true } else { checked.fulfill() } }
        model.syncNow()
        XCTAssertTrue(started)
        await fulfillment(of: [checked], timeout: 3)
    }

    @MainActor func testBatchTimingAndManualOverride() async throws {
        let fixture = SyncStoreTests.Fixture()
        let prefs = fixture.store.defaults
        var clock = SyncSchedule(defaults: prefs, now: 0)
        XCTAssertEqual(clock.start(now: 0), .both)
        XCTAssertEqual(clock.changed(), .upload)
        XCTAssertEqual(clock.poll(now: 29), [])
        XCTAssertEqual(clock.poll(now: 30), .both)
        prefs.set(true, forKey: "batchUploads")
        prefs.set(90, forKey: "downloadIntervalSeconds")
        XCTAssertEqual(clock.start(now: 0), .download)
        XCTAssertEqual(clock.changed(), [])
        XCTAssertEqual(clock.poll(now: 29), [])
        XCTAssertEqual(clock.poll(now: 30), .upload)
        XCTAssertEqual(clock.poll(now: 60), [])
        XCTAssertEqual(clock.poll(now: 90), .download)
        XCTAssertEqual(clock.changed(), [])
        prefs.set(false, forKey: "batchUploads")
        XCTAssertEqual(clock.poll(now: 91), .upload)

        prefs.set(true, forKey: "batchUploads")
        prefs.set(10, forKey: "downloadIntervalSeconds")
        let model = Model(store: fixture.store)
        _ = try await model.vault.initialize(archive("local"), days: 30)
        model.ready = true
        model.locked = false
        let connected = expectation(description: "Initial check")
        model.syncActivity = { if !$0 { connected.fulfill() } }
        model.configure(temp, provider: "Other folder", key: fixture.key, joining: false)
        await fulfillment(of: [connected], timeout: 3)
        let remote = try Archive(temp.appendingPathComponent("Impono History"), secret: fixture.key, create: false)
        let first = sample(), second = sample(), incoming = sample()
        let now = ProcessInfo.processInfo.systemUptime
        model.syncActivity = { _ in XCTFail("Batch started too early") }
        await model.saveCapture(first, files: [])
        await model.saveCapture(second, files: [])
        try remote.put(incoming)
        let downloaded = expectation(description: "Download only")
        model.syncActivity = { if !$0 { downloaded.fulfill() } }
        model.pollSync(now: now + 11)
        await fulfillment(of: [downloaded], timeout: 3)
        XCTAssertEqual(try remote.ids(), [incoming.id])
        XCTAssertEqual(model.rows.count, 3)
        let batch = expectation(description: "Batch upload")
        model.syncActivity = { if !$0 { batch.fulfill() } }
        model.pollSync(now: now + 31)
        await fulfillment(of: [batch], timeout: 3)
        XCTAssertEqual(try remote.ids(), [first.id, second.id, incoming.id])
        let manual = expectation(description: "Manual sync")
        model.syncActivity = { if !$0 { manual.fulfill() } }
        await model.saveCapture(sample(), files: [])
        model.syncNow()
        await fulfillment(of: [manual], timeout: 3)
        XCTAssertEqual(try remote.ids().count, 4)
        let expired = sample(days: 366)
        try remote.put(expired)
        let checked = try await model.vault.merge(remote, days: 30, direction: .download)
        XCTAssertTrue(checked.pendingRemovals)
        XCTAssertTrue(try remote.ids().contains(expired.id))
        _ = try await model.vault.merge(remote, days: 30, direction: .upload)
        XCTAssertFalse(try remote.ids().contains(expired.id))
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
        let bStore = try archive("b")
        _ = try await b.initialize(bStore, days: 30)
        let first = sample(days: 1), second = sample()
        _ = try await a.insert(first)
        _ = try await b.insert(second)
        _ = try await a.merge(folder, days: 30)
        let merged = try await b.merge(folder, days: 30)
        XCTAssertEqual(merged.rows, [second.summary, first.forStorage(receivedViaSync: true).summary])
        let restarted = try await b.initialize(bStore, days: 30)
        XCTAssertEqual(restarted.rows, merged.rows)
        let anotherFolder = try archive("another")
        _ = try await b.merge(anotherFolder, days: 30)
        XCTAssertEqual(try anotherFolder.load(first.id), first)
        _ = try await a.delete([first.id])
        _ = try await a.merge(folder, days: 30)
        let again = try await b.merge(folder, days: 30)
        XCTAssertEqual(again.rows, [second.summary])
        XCTAssertEqual(try folder.ids(), [second.id])
        XCTAssertEqual(try folder.ids(deleted: true), [first.id])
    }

    func testSizeLimitUsesEntireSelectionAndPreservesLocalHistory() async throws {
        let vault = Vault(), receiver = Vault()
        let local = try archive("sender"), remote = try archive("share")
        _ = try await vault.initialize(local, days: 30)
        _ = try await receiver.initialize(archive("receiver"), days: 30)
        let source = temp.appendingPathComponent("source.txt")
        try Data(repeating: 4, count: 524289).write(to: source)
        let item = ["public.file-url": Data(source.absoluteString.utf8)]
        let selection = Clip(source: "Finder", kind: .file, text: source.path, items: [item,item])
        let overLimit = try local.snapshotFiles(selection, urls: [source,source], limitMB: 1)
        XCTAssertEqual(overLimit.representations(plain: false), selection.items)
        XCTAssertEqual(overLimit.summary.files.map(\.bytes), [524289,524289])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: local.root.path).contains { $0.hasSuffix(".filepart") })
        _ = try await vault.insert(selection, files: [source,source])
        let tooLarge = Clip(source: "Test", kind: .image, text: "", items: [["public.png": Data(count: 1048577)]])
        _ = try await vault.insert(tooLarge)
        let exact = Clip(source: "Test", kind: .image, text: "", items: [["public.png": Data(count: 1048576)]])
        _ = try await vault.insert(exact)
        let legacy = Clip(source: "Finder", kind: .file, text: source.path, items: [item])
        _ = try await vault.insert(legacy)
        let before = try await vault.merge(remote, days: 30, limitMB: 1)
        XCTAssertEqual(before.rows.count, 4)
        XCTAssertEqual(try remote.ids(), [exact.id])
        _ = try await vault.merge(remote, days: 30, limitMB: 0)
        XCTAssertEqual(try remote.ids(), [exact.id,selection.id,tooLarge.id])
        let small = try await receiver.merge(remote, days: 30, limitMB: 1)
        XCTAssertEqual(small.rows.map(\.id), [exact.id])
        let all = try await receiver.merge(remote, days: 30, limitMB: 0)
        XCTAssertEqual(all.rows.count, 3)
        XCTAssertNil(try remote.load(selection.id).items.first?["public.file-url"])
        XCTAssertThrowsError(try FileTransfer(name: "../escape", size: 12))
        XCTAssertThrowsError(try FileTransfer(name: "bad\\name", size: 12))
    }

    func testFilePreviewAndTransferSignals() async throws {
        let local = try archive("sender"), remote = try archive("remote")
        let vault = Vault(), peer = Vault()
        _ = try await vault.initialize(local, days: 30)
        _ = try await peer.initialize(archive("receiver"), days: 30)
        let url = temp.appendingPathComponent("Sample 🌱 1.txt")
        let clip = Clip(source: "Finder", kind: .file, text: url.absoluteString,
                        items: [["public.file-url": Data(url.absoluteString.utf8)]])
        XCTAssertEqual(clip.summary.text, "Sample 🌱 1.txt")
        XCTAssertEqual(Clip(source: "Finder", kind: .file, text: url.absoluteString, items: []).summary.text, "Sample 🌱 1.txt")
        XCTAssertNil(clip.summary.files.first?.bytes)
        try Data(count: 1_572_864).write(to: url)
        let reference = try local.snapshotFiles(clip, urls: [url], limitMB: 0, syncFiles: false)
        XCTAssertEqual(reference.summary.files.first?.sizeLabel(locale: Locale(identifier: "sv")), "1,5 MB")
        XCTAssertFalse(try FileTransfer.allowed(reference, limitMB: 0))
        let saved = try await vault.insert(clip, files: [url])
        try FileManager.default.removeItem(at: url)
        _ = try await vault.merge(remote, days: 30, limitMB: 1) { XCTFail("No upload expected") }
        let upload = expectation(description: "upload")
        _ = try await vault.merge(remote, days: 30) { upload.fulfill() }
        let download = expectation(description: "download")
        let result = try await peer.merge(remote, days: 30) { download.fulfill() }
        await fulfillment(of: [upload,download], timeout: 1)
        XCTAssertEqual(result.rows.first?.files, saved.rows.first?.files)
        XCTAssertEqual(result.rows.first?.files.first?.sizeLabel(locale: Locale(identifier: "en")), "1.5 MB")
        _ = try await peer.merge(remote, days: 30) { XCTFail("Idle sync") }
    }

    @MainActor func testLargeFinderSnapshotPastesAsNativeFile() async throws {
        let board = NSPasteboard.withUniqueName()
        let local = try archive("local"), remote = try archive("shared")
        let source = temp.appendingPathComponent("Large test.bin")
        let size = 49 * 1024 * 1024 + 7
        defer { board.releaseGlobally() }
        try Data(repeating: 77, count: size).write(to: source)
        XCTAssertTrue(board.writeObjects([source as NSURL]))
        let original = try XCTUnwrap(Clipboard.capture(board, app: nil))
        defer { Archive.cleanPastes(id: original.id) }
        let urls = try XCTUnwrap(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
        let sender = Vault(), receiver = Vault()
        _ = try await sender.initialize(local, days: 30)
        _ = try await receiver.initialize(archive("target"), days: 30)
        _ = try await sender.insert(original, files: urls)
        try FileManager.default.removeItem(at: source)
        _ = try await sender.merge(remote, days: 30)
        _ = try await receiver.merge(remote, days: 30)
        let paste = try await receiver.forPaste(original.id)
        XCTAssertTrue(Clipboard.write(paste, plain: true, to: board))
        let result = try XCTUnwrap(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
        let url = try XCTUnwrap(result.first)
        XCTAssertEqual(url.lastPathComponent, source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: url), Data(repeating: 77, count: size))
        _ = try await receiver.delete([original.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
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
