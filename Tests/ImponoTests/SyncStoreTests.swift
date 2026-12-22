import Foundation
import XCTest
@testable import Impono

@MainActor
final class SyncStoreTests: XCTestCase {
    final class Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Impono.Tests." + UUID().uuidString
        let key = Data(0..<32)
        var secrets: [String: Data] = ["Sync": Data(0..<32)]
        var writes: [String] = []
        let id = "Server-" + UUID().uuidString
        var folder: Folder { Folder(provider: "SFTP", name: "test", credential: id) }

        @MainActor var store: SyncStore {
            SyncStore(defaults: UserDefaults(suiteName: suite)!, directory: directory,
                      readKey: { self.secrets[$0] },
                      addSecret: { value, name in
                          guard self.secrets[name] == nil else { throw StorageError.invalid }
                          self.writes.append(name)
                          self.secrets[name] = value
                      },
                      removeSecret: { self.secrets.removeValue(forKey: $0) })
        }

        deinit {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testUpgradeMigratesServerOnceAndDisconnectPersists() async throws {
        let fixture = Fixture()
        let legacy = try JSONEncoder().encode(fixture.folder)
        fixture.store.defaults.set(legacy, forKey: "folder")
        XCTAssertEqual(try fixture.store.load().folder?.credential, fixture.id)
        fixture.store.defaults.removePersistentDomain(forName: fixture.suite)
        XCTAssertEqual(try fixture.store.load().folder?.credential, fixture.id)
        XCTAssertEqual(try fixture.store.savedKey(), fixture.key)
        XCTAssertEqual(try fixture.store.disconnect(), fixture.id)
        fixture.store.defaults.set(legacy, forKey: "folder")
        XCTAssertNil(try fixture.store.load().folder)
        XCTAssertEqual(try fixture.store.savedKey(), fixture.key)
        XCTAssertTrue(fixture.writes.isEmpty)
    }

    func testLegacyFolderBookmarkSurvivesPreferenceReset() async throws {
        let fixture = Fixture()
        let legacy = Data(#"{"name":"Cloud","bookmark":"AA==","provider":"iCloud Drive"}"#.utf8)
        fixture.store.defaults.set(legacy, forKey: "folder")
        XCTAssertEqual(try fixture.store.load().folder?.bookmark, Data([0]))
        fixture.store.defaults.removePersistentDomain(forName: fixture.suite)
        XCTAssertEqual(try fixture.store.load().folder?.bookmark, Data([0]))
    }

    func testRecoveryRejoinsWithoutRewritingOrDisplayingKey() async throws {
        let fixture = Fixture()
        var setup = SyncSetup()
        setup.offer(try fixture.store.savedKey())
        XCTAssertTrue(setup.joining && setup.reuse && setup.valid)
        XCTAssertEqual(setup.input, "")
        let secret = try XCTUnwrap(setup.secret())
        let password = Data("private-server-profile".utf8)
        _ = try await fixture.store.connect(fixture.folder, key: secret, joining: true, profile: password,
                                            allowed: { true }) {
            XCTAssertTrue(fixture.writes.isEmpty)
            XCTAssertEqual(secret, fixture.key)
        }
        XCTAssertEqual(fixture.writes, [fixture.id])
        let record = try Data(contentsOf: fixture.directory.appendingPathComponent("Sync.json"))
        XCTAssertNil(record.range(of: password))
        XCTAssertNil(record.range(of: password.base64EncodedData()))
        XCTAssertNil(record.range(of: fixture.key.base64EncodedData()))
        XCTAssertEqual(try fixture.store.load().folder?.credential, fixture.id)
        XCTAssertEqual(try fixture.store.savedKey(), fixture.key)
    }

    func testNewHistoryOnlyReusesSavedKeyWhenRequested() {
        let saved = Data(0..<32)
        var setup = SyncSetup()
        setup.offer(saved)
        setup.joining = false
        XCTAssertNil(setup.joinKey)
        XCTAssertNotNil(setup.secret())
        XCTAssertNotEqual(setup.secret(), saved)
        setup.reuseForCreation = true
        XCTAssertEqual(setup.secret(), saved)
        setup.offer(saved)
        XCTAssertFalse(setup.reuseForCreation)
        XCTAssertEqual(setup.joinKey, saved)
    }

    func testFailedJoinAndFailedCreateKeepOriginalKey() async throws {
        for joining in [true, false] {
            let fixture = Fixture()
            do {
                _ = try await fixture.store.connect(fixture.folder, key: Keys.random(), joining: joining,
                                                    profile: Data([9]), allowed: { true }) {
                    if joining { XCTAssertTrue(fixture.writes.isEmpty) }
                    throw StorageError.wrongKey
                }
                XCTFail("Setup unexpectedly succeeded")
            } catch StorageError.wrongKey {}
            XCTAssertNil(try fixture.store.load().folder)
            XCTAssertEqual(fixture.secrets, ["Sync": fixture.key])
        }
    }

    func testSuccessfulDifferentHistoryUsesSeparateKeySlot() async throws {
        let fixture = Fixture()
        let newKey = Keys.random()
        _ = try await fixture.store.connect(fixture.folder, key: newKey, joining: false,
                                            profile: Data([9]), allowed: { true }) {}
        XCTAssertEqual(try fixture.store.savedKey(), newKey)
        XCTAssertEqual(fixture.secrets["Sync"], fixture.key)
        _ = try fixture.store.disconnect()
        XCTAssertEqual(try fixture.store.savedKey(), newKey)
        XCTAssertEqual(fixture.secrets["Sync"], fixture.key)
    }

    func testCorruptSettingsDoNotSilentlyEnableOrOverwrite() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        let file = fixture.directory.appendingPathComponent("Sync.json")
        try Data([0]).write(to: file)
        fixture.store.defaults.set(try JSONEncoder().encode(fixture.folder), forKey: "folder")
        XCTAssertThrowsError(try fixture.store.load())
        XCTAssertThrowsError(try fixture.store.disconnect())
        XCTAssertEqual(try Data(contentsOf: file), Data([0]))
        XCTAssertTrue(fixture.writes.isEmpty)
    }
}
