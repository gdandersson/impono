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
        for size in [16, 32, 64, 128, 256, 512, 1024] {
            let data = try Data(contentsOf: artwork.appendingPathComponent("icon-\(size).png"))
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
        let model = Model()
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
                        kind: Kind.classify(text), text: text, items: []).summary
        }
        model.selected = model.filtered.first?.id
        for style in ["light", "dark"] {
            let appearance: NSAppearance.Name = style == "light" ? .aqua : .darkAqua
            for width: CGFloat in [1024, 1320] {
                let view = Overlay(model: model).frame(width: width, height: 324)
                try render(view, "history-\(Int(width))-\(style)", appearance)
            }
            try render(Welcome(model: model) {}, "welcome-\(style)", appearance)
            try render(Preferences(model: model), "settings-\(style)", appearance)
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
