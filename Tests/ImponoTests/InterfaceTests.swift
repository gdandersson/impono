import AppKit
import SwiftUI
import XCTest
import ImponoCore
import Carbon.HIToolbox
@testable import Impono

final class InterfaceTests: XCTestCase {
    func testAppIconMatchesOriginalHistoryMint() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let artwork = project.appendingPathComponent("Resources/Assets.xcassets/AppIcon.appiconset")
        let windows = try Data(contentsOf: project.appendingPathComponent("Windows/Client/Impono.ico"))
        for size in [16, 32, 64, 128, 256, 512, 1024] {
            let data = try Data(contentsOf: artwork.appendingPathComponent("icon-\(size).png"))
            if size <= 256 { XCTAssertNotNil(windows.range(of: data), "Missing Windows icon at \(size)px") }
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(bitmap.pixelsWide, size)
            XCTAssertEqual(bitmap.pixelsHigh, size)
            XCTAssertEqual(bitmap.colorSpace, .sRGB)
            // Sample both ends of the board so a gradient cannot pass as solid mint.
            for y in [size / 2, size * 11 / 16] {
                // Read the encoded sRGB samples directly, without NSColor calibration.
                var pixel = [Int](repeating: 0, count: bitmap.samplesPerPixel)
                bitmap.getPixel(&pixel, atX: size / 2, y: y)
                XCTAssertEqual(pixel, [0x69, 0xED, 0xC7, 255], "\(size)px")
            }
        }
    }

    @MainActor func testMenuUsesMonochromeClipboardInBothCaptureStates() throws {
        _ = NSApplication.shared
        XCTAssertEqual(Brand.symbol(recording: true), "clipboard.fill")
        XCTAssertEqual(Brand.symbol(recording: false), "clipboard")
        let active = try XCTUnwrap(Brand.menuIcon(recording: true, title: "Active"))
        let paused = try XCTUnwrap(Brand.menuIcon(recording: false, title: "Paused"))
        XCTAssertTrue(active.isTemplate)
        XCTAssertTrue(paused.isTemplate)
        XCTAssertEqual(active.accessibilityDescription, "Active")
        XCTAssertEqual(paused.accessibilityDescription, "Paused")
        XCTAssertNotEqual(try XCTUnwrap(active.tiffRepresentation), try XCTUnwrap(paused.tiffRepresentation))
        let first = try XCTUnwrap(Brand.menuIcon(recording: true, title: "Sync", frame: 0))
        let next = try XCTUnwrap(Brand.menuIcon(recording: true, title: "Sync", frame: 3))
        XCTAssertTrue(first.isTemplate)
        XCTAssertEqual(first.size, active.size)
        XCTAssertNotEqual(try XCTUnwrap(first.tiffRepresentation), try XCTUnwrap(next.tiffRepresentation))
        XCTAssertEqual(first.tiffRepresentation, Brand.menuIcon(recording: true, title: "Sync", frame: 12)?.tiffRepresentation)
        let strip = HStack(spacing: 10) {
            ForEach(0..<12, id: \.self) { frame in
                if let icon = Brand.menuIcon(recording: frame < 6, title: "Sync", frame: frame) {
                    Image(nsImage: icon)
                }
            }
        }.frame(width: 380, height: 40).background(Color(nsColor: .windowBackgroundColor))
        try render(strip, "menu-sync-light", .aqua)
        try render(strip, "menu-sync-dark", .darkAqua)
    }

    @MainActor func testNativeStatusItemStopsImmediatelyAfterSync() async throws {
        _ = NSApplication.shared
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let app = Application()
        app.installStatusItem(item)
        let button = try XCTUnwrap(item.button)
        let idle = try XCTUnwrap(button.image)
        app.model.syncActivity(true)
        let first = try XCTUnwrap(button.image)
        XCTAssertNotEqual(first.tiffRepresentation, idle.tiffRepresentation)
        app.model.syncActivity(false)
        XCTAssertEqual(idle.tiffRepresentation, button.image?.tiffRepresentation)
        app.model.syncActivity(true)
        try await Task.sleep(for: .milliseconds(350))
        let moving = try XCTUnwrap(button.image)
        XCTAssertNotEqual(first.tiffRepresentation, moving.tiffRepresentation)
        XCTAssertNotEqual(idle.tiffRepresentation, moving.tiffRepresentation)
        app.model.syncActivity(true)
        XCTAssertEqual(moving.tiffRepresentation, button.image?.tiffRepresentation)
        app.model.syncActivity(false)
        XCTAssertEqual(idle.tiffRepresentation, button.image?.tiffRepresentation)
        withExtendedLifetime(app) {}
    }

    @MainActor func testKeyboardFocusAndLock() throws {
        _ = NSApplication.shared
        let app = Application()
        let model = app.model
        let panel = app.makePanel(in: NSRect(x: 0, y: 0, width: 1200, height: 720))
        var pasted: [Bool] = []
        model.paste = { pasted.append($0) }
        func key(_ code: Int, _ value: String = "", _ flags: NSEvent.ModifierFlags = []) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                        windowNumber: panel.windowNumber, context: nil, characters: value,
                                        charactersIgnoringModifiers: value, isARepeat: false, keyCode: UInt16(code))!
            return app.handle(event)
        }
        let samples = ["first", "second"].map { Clip(source: "Test", kind: .text, text: $0, items: []).summary }
        model.filtered = samples
        model.selected = samples[0].id
        XCTAssertTrue(key(Message.rightToLeft ? kVK_LeftArrow : kVK_RightArrow))
        XCTAssertEqual(model.selected, samples[1].id)
        XCTAssertTrue(key(kVK_ANSI_S, "s"))
        XCTAssertTrue(model.searching)
        XCTAssertEqual(model.query, "s")
        XCTAssertFalse(key(kVK_LeftArrow), "The editor should receive the arrow")
        XCTAssertTrue(key(kVK_Escape))
        XCTAssertFalse(model.searching)
        XCTAssertTrue(key(kVK_Return))
        XCTAssertTrue(key(kVK_Return, "", .shift))
        XCTAssertEqual(pasted, [false, true])
        model.lockEnabled = true
        model.lock()
        XCTAssertTrue(model.locked)
        XCTAssertTrue(model.query.isEmpty)
        XCTAssertTrue(key(kVK_Return))
        XCTAssertEqual(pasted, [false, true])
    }

    @MainActor func testLayout() throws {
        _ = NSApplication.shared
        let model = Model(store: SyncStoreTests.Fixture().store)
        let examples: [(String, String, String)] = [
            ("Notes", "com.apple.Notes", "Send the revised layout to Maya before Thursday’s design review."),
            ("Safari", "com.apple.Safari", "#FFD166"),
            ("Xcode", "com.apple.dt.Xcode", "func welcome(_ name: String) {\n    print(\"Hi, \\(name)!\")\n}"),
            ("Safari", "com.apple.Safari", "https://developer.apple.com/design/"),
            ("TextEdit", "com.apple.TextEdit", "The quick brown fox jumps over the lazy dog.")
        ]
        let ages: [TimeInterval] = [0, 22, 380, 45000, 90000]
        model.filtered = zip(examples, ages).map { example, age in
            let (app, bundle, text) = example
            return Clip(date: Date().addingTimeInterval(-age), source: app, bundleID: bundle,
                        kind: Kind.classify(text), text: text, items: [])
                .forStorage(receivedViaSync: app == "Xcode").summary
        }
        model.selected = model.filtered.first?.id
        let files = try [FileTransfer(name: "Travel plans.pdf", size: 1_572_864),
                         FileTransfer(name: "Map of Stockholm.png", size: 3_670_016),
                         FileTransfer(name: "Notes.txt", size: 520),
                         FileTransfer(name: "Empty.txt", size: 0)]
        model.filtered.insert(Clip(source: "Finder", bundleID: "com.apple.finder", kind: .file, text: "",
                                   items: [files[0].record]).summary, at: 1)
        model.filtered.insert(Clip(source: "Explorer", kind: .file, text: "", items: files.map(\.record))
            .forStorage(receivedViaSync: true).summary, at: 2)
        for style in ["light", "dark"] {
            let appearance: NSAppearance.Name = style == "light" ? .aqua : .darkAqua
            for width: CGFloat in [1024, 1320] {
                let view = Overlay(model: model).frame(width: width, height: 324)
                try render(view, "history-\(Int(width))-\(style)", appearance)
            }
            try render(Welcome(model: model) {}, "welcome-\(style)", appearance)
            try render(Preferences(model: model), "settings-\(style)", appearance)
            try render(Preferences(model: model, tab: .sync), "sync-settings-\(style)", appearance)
            try render(Preferences(model: model, tab: .about), "about-\(style)", appearance)
        }
    }

    @MainActor private func render<V: View>(_ root: V, _ name: String, _ appearance: NSAppearance.Name) throws {
        let host = NSHostingView(rootView: root)
        let size = host.fittingSize
        XCTAssertGreaterThan(size.width, 360)
        XCTAssertLessThan(size.height, 680)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let directory = ProcessInfo.processInfo.environment["IMPONO_SNAPSHOTS"] else { return }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to:
            URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }
}
