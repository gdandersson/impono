import XCTest
import AppKit
@testable import Impono

final class LocalizationTests: XCTestCase {
    func testEveryLanguageCoversEveryMessage() throws {
        let locales = "en cs da nl fr de he it ja ko pl pt ru zh-Hans es zh-Hant sv nb fi".split(separator: " ").map(String.init)
        let keys = Set(Message.allCases.map(\.rawValue))
        let formats: Set<String> = ["introduction", "synced", "keychain", "aboutCredit"]
        for language in locales {
            let resource = try XCTUnwrap(Message.bundle.url(forResource: "Localizable", withExtension: "strings",
                                                             subdirectory: nil, localization: language), language)
            // Check the actual table so that fallback to English cannot mask a missing translation.
            XCTAssertEqual(resource.deletingLastPathComponent().lastPathComponent.lowercased(), language.lowercased() + ".lproj")
            let table = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: resource))
            XCTAssertEqual(Set(table.keys), keys, language)
            for (key, value) in table {
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                let placeholders = key == "versionBuild" ? 2 : (formats.contains(key) ? 1 : 0)
                XCTAssertEqual(value.components(separatedBy: "%@").count - 1, placeholders, "\(language) \(key)")
            }
        }
    }

    @MainActor func testAboutReadsVersionAndBuildFromBundleMetadata() throws {
        let label = try XCTUnwrap(About.versionLabel(["CFBundleShortVersionString": "2.3.4", "CFBundleVersion": "567"]))
        XCTAssertTrue(label.contains("2.3.4"))
        XCTAssertTrue(label.contains("567"))
        XCTAssertFalse(label.contains("%@"))
        XCTAssertNil(About.versionLabel([:]))
    }

    @MainActor func testAboutCreditAndRepositoryLink() throws {
        let address = "https://github.com/gdandersson/impono"
        for language in AppLanguage.supported {
            let bundle = try XCTUnwrap(AppLanguage.bundles[language])
            let template = bundle.localizedString(forKey: "aboutCredit", value: nil, table: nil)
            let credit = About.credit(template)
            let text = String(credit.characters)
            XCTAssertTrue(text.contains("Daniel Andersson") && text.contains("MIT"), language)
            if language == "en" {
                XCTAssertEqual(text, "Created by Daniel Andersson and licensed under the MIT license. Read more at " + address)
            }
            let link = try XCTUnwrap(credit.range(of: address), language)
            XCTAssertEqual(credit[link].link?.absoluteString, address, language)
        }
    }

    @MainActor func testMenuClicksAndCommands() {
        _ = NSApplication.shared
        XCTAssertFalse(Application.opensMenu(.leftMouseUp, modifiers: []))
        XCTAssertTrue(Application.opensMenu(.leftMouseUp, modifiers: .control))
        XCTAssertTrue(Application.opensMenu(.rightMouseUp, modifiers: []))
        let app = Application()
        app.model.consent = true
        app.model.paused = false
        app.model.locked = false
        app.model.folder = nil
        XCTAssertNil(app.statusMenu().item(withTitle: tr(.syncNow)))
        app.model.folder = Folder(provider: "SFTP", name: "test", credential: "test")
        XCTAssertNotNil(app.statusMenu().item(withTitle: tr(.syncNow))?.action)
        XCTAssertNotNil(app.statusMenu().item(withTitle: tr(.pause)))
        app.model.paused = true
        XCTAssertNotNil(app.statusMenu().item(withTitle: tr(.resume)))
        app.model.locked = true
        XCTAssertNil(app.statusMenu().item(withTitle: tr(.resume)))
    }
}
