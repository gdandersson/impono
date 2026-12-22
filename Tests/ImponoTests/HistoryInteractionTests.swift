import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
import ImponoCore
@testable import Impono

final class HistoryInteractionTests: XCTestCase {
    @MainActor func testPanelUsesEntireDisplayWidth() {
        _ = NSApplication.shared
        let app = Application()
        let screen = NSRect(x: -2560, y: 44, width: 2560, height: 1396)
        let panel = app.makePanel(in: screen)
        XCTAssertEqual(panel.frame.minX, screen.minX)
        XCTAssertEqual(panel.frame.maxX, screen.maxX)
        XCTAssertEqual(panel.frame.minY, screen.minY)
        XCTAssertEqual(panel.contentView?.bounds.width, screen.width)
    }

    @MainActor func testCategoryTypingAndEditing() {
        _ = NSApplication.shared
        let model = Model()
        model.query = "  IMAGES  "
        XCTAssertEqual(model.filter, .image)
        let search = ClipSearch("images Notes", selected: .file)
        XCTAssertEqual(search.filter, .image)
        XCTAssertEqual(search.text, "Notes")
        let image = Clip(source: "Notes", kind: .image, text: "", items: []).summary
        XCTAssertTrue(image.matches(query: search.text, filter: search.filter))
        model.query = "image"
        XCTAssertEqual(model.filter, .image)
        model.query = "imagery"
        XCTAssertNil(model.filter)
        model.selectFilter(.text)
        model.query = "Links apple.com"
        XCTAssertEqual(model.filter, .link)
        model.selectFilter(.code)
        XCTAssertEqual(model.filter, .code)
        XCTAssertEqual(model.query, "apple.com")
        model.query = "all"
        XCTAssertNil(model.filter)
        model.browse()
        XCTAssertNil(model.filter)
        XCTAssertEqual(model.query, "")
    }

    @MainActor func testLiveLanguageOverrideAndLocalizedCategories() {
        _ = NSApplication.shared
        let original = AppLanguage.selection
        let model = Model()
        defer { model.language = original }
        for id in AppLanguage.supported {
            model.language = id
            XCTAssertEqual(AppLanguage.selection, id)
            XCTAssertEqual(Model().language, id)
            XCTAssertEqual(Message.rightToLeft, id == "he")
            XCTAssertNotNil(AppLanguage.bundles[id])
            XCTAssertNotEqual(AppLanguage.name(id), id)
            for kind in Kind.allCases {
                let search = ClipSearch(kind.filterTitle, selected: nil)
                XCTAssertEqual(search.filter, kind, id)
                XCTAssertEqual(search.text, "", id)
            }
        }
        model.language = "sv"
        XCTAssertEqual(tr(.settings), "Inställningar")
        XCTAssertEqual(ClipSearch("BILDER", selected: nil).filter, .image)
        model.language = "zh-Hant"
        XCTAssertEqual(tr(.language), "語言")
        model.language = ""
        XCTAssertNil(UserDefaults.standard.object(forKey: AppLanguage.preferenceKey))
        XCTAssertEqual(tr(.history), Message.bundle.localizedString(forKey: "history", value: nil, table: nil))
    }

    func testTimesAndExactCutoff() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = ClipClock(copied: start)
        let locale = Locale(identifier: "en_US")
        func label(_ seconds: TimeInterval) -> String {
            clock.label(at: start.addingTimeInterval(seconds), locale: locale)
        }
        XCTAssertEqual(label(0), "now")
        // macOS releases use different abbreviations for the same unit.
        let relative = RelativeDateTimeFormatter()
        relative.locale = locale
        relative.unitsStyle = .abbreviated
        XCTAssertEqual(label(47), relative.localizedString(from: DateComponents(second: -47)))
        XCTAssertEqual(label(60), relative.localizedString(from: DateComponents(minute: -1)))
        XCTAssertEqual(label(3599), relative.localizedString(from: DateComponents(minute: -59)))
        XCTAssertEqual(label(3600), relative.localizedString(from: DateComponents(hour: -1)))
        XCTAssertEqual(label(86399), relative.localizedString(from: DateComponents(hour: -23)))
        XCTAssertTrue(label(86400).contains("2023"))
        XCTAssertEqual(label(86400), label(100000))
        let dates = Array(clock.entries(from: start.addingTimeInterval(86399), mode: .normal).prefix(3))
        XCTAssertEqual(dates, [start.addingTimeInterval(86399), start.addingTimeInterval(86400)])
    }

    @MainActor func testDeniedPasteExplainsAccessInsteadOfCopyToast() async {
        let denied = await Clipboard.sendPaste(to: nil, version: 0, hasAccess: { false }) { true }
        XCTAssertEqual(denied, .needsAccess)
        let missingTarget = await Clipboard.sendPaste(to: nil, version: 0, hasAccess: { true }) { true }
        XCTAssertEqual(missingTarget, .targetUnavailable)
    }

    @MainActor func testPasteKeyPairUsesOnlyCommandV() throws {
        // Inspect locally without posting input to any application.
        let (down, up) = try XCTUnwrap(Clipboard.pasteEvents())
        XCTAssertEqual(down.type, .keyDown)
        XCTAssertEqual(up.type, .keyUp)
        for event in [down, up] {
            XCTAssertEqual(event.flags, .maskCommand)
            XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(kVK_ANSI_V))
        }
    }
}
