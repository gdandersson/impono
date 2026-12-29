import XCTest
import ImponoCore
@testable import Impono

final class ServerTests: XCTestCase {
    func testValidationAndLegacySettings() throws {
        var config = ServerProfile(service: "FTP", host: "nas.local", port: "21", username: "test", password: "p")
        XCTAssertTrue(config.valid)
        config.path = "/vault/../other"
        XCTAssertFalse(config.valid)
        config.path = "/vault"
        config.username = "test\r\nNOOP"
        XCTAssertFalse(config.valid)
        config.username = "test"
        config.port = "65536"
        XCTAssertFalse(config.valid)
        config.port = "22"
        config.service = "SFTP"
        XCTAssertFalse(config.valid)
        let old = Data(#"{"name":"Cloud","bookmark":"AA==","provider":"iCloud Drive"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(Folder.self, from: old).credential)
    }

    @MainActor private func checkNAS(_ server: ServerProfile, port: String) async throws {
        var nas = server
        nas.port = port
        nas.path = "."
        let fixture = SyncStoreTests.Fixture()
        let store = fixture.store
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        let key = try XCTUnwrap(store.savedKey())
        do {
            try await nas.testConnection(joiningWith: key)
            XCTFail("Missing history accepted")
        } catch let failure as SFTPFailure {
            XCTAssertEqual(failure.step, .missingServerHistory)
            XCTAssertEqual(failure.status, 2)
        }
        do {
            _ = try await store.connect(server: nas, key: key, joining: false, allowed: { true })
            XCTFail("Created a folder above the writable share")
        } catch let failure as SFTPFailure {
            XCTAssertEqual(failure.step, .createDenied)
            XCTAssertEqual(failure.path, "/Impono History")
            XCTAssertEqual(failure.status, 3)
        }
        let listing = try await SFTPFiles.browse(nas)
        XCTAssertEqual(listing.parent, "/")
        XCTAssertEqual(listing.folders, ["home"])
        XCTAssertNil(try store.load().folder)
        XCTAssertEqual(fixture.secrets, ["Sync": key])
        nas.path = listing.parent + (try XCTUnwrap(listing.folders.first))
        _ = try await store.connect(server: nas, key: key, joining: false, allowed: { true })
        XCTAssertNotNil(try fixture.store.load().folder)
        XCTAssertEqual(try fixture.store.savedKey(), key)
        try await nas.testConnection(joiningWith: key)
    }

    @MainActor func testLoopbackServers() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let phase = env["IMPONO_SERVER_TEST"] else { throw XCTSkip("Use Scripts/check-servers.py") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = Data(0..<32)
        for service in ["FTP", "SFTP"] {
            var profile = ServerProfile(service: service, host: "127.0.0.1", port: try XCTUnwrap(env[service + "_PORT"]),
                                        username: "fixture", password: "local test", path: "/Test folder")
            if service == "SFTP" {
                profile.fingerprint = "SHA256:incorrect"
                do {
                    try await profile.testConnection()
                    XCTFail("Connection test trusted an unexpected host key")
                } catch ServerError.changed {}
                do {
                    try await profile.prepare(key: secret, joining: true)
                    XCTFail("Unverified host accepted")
                } catch ServerError.changed {}
                profile.fingerprint = try await SFTPFiles.fingerprint(profile)
                XCTAssertEqual(profile.fingerprint, env["SFTP_PIN"])
            }
            try await profile.testConnection()
            if phase == "create" {
                if service == "SFTP" {
                    try await checkNAS(profile, port: XCTUnwrap(env["NAS_PORT"]))
                    var login = profile
                    login.path = "."
                    let parent = try await login.testConnection()
                    XCTAssertEqual(parent, "/")
                    let listing = try await SFTPFiles.browse(login)
                    XCTAssertEqual(listing.parent, "/")
                    XCTAssertTrue(listing.folders.contains("home"))
                    XCTAssertTrue(listing.folders.contains("Test folder"))
                    XCTAssertFalse(listing.folders.contains("sample.txt"))
                    XCTAssertFalse(listing.folders.contains(".."))
                    XCTAssertFalse(listing.folders.contains("Impono History"))
                    var home = login
                    home.path = "/home"
                    let children = try await SFTPFiles.browse(home)
                    XCTAssertTrue(children.folders.isEmpty)
                    try await home.prepare(key: secret, joining: false)
                    try await home.testConnection(joiningWith: secret)
                    try await login.prepare(key: secret, joining: false)
                    try await login.testConnection(joiningWith: secret)
                    for (path, step) in [("/Read only", Message.createDenied),
                                         ("/No upload", .writeHistoryError), ("/No rename", .renameHistoryError)] {
                        login.path = path
                        try await login.testConnection()
                        do {
                            try await login.prepare(key: secret, joining: false)
                            XCTFail("Unexpectedly created a history")
                        } catch let failure as SFTPFailure {
                            XCTAssertEqual(failure.step, step)
                            XCTAssertEqual(failure.path, path + "/Impono History")
                            XCTAssertEqual(failure.status, 3)
                        }
                    }
                }
                do {
                    try await profile.testConnection(joiningWith: secret)
                    XCTFail("Connection test accepted a missing history")
                } catch ServerError.historyDirectory {} catch let failure as SFTPFailure {
                    XCTAssertEqual(failure.step, .missingServerHistory)
                    XCTAssertEqual(failure.status, 2)
                    XCTAssertEqual(failure.path, "/Test folder/Impono History")
                }
                var invalid = profile
                invalid.path = "/Not present"
                do {
                    try await invalid.testConnection()
                    XCTFail("Connection test accepted a missing directory")
                } catch ServerError.connection {} catch let failure as SFTPFailure {
                    XCTAssertEqual(failure.step, .historyDirectory)
                }
                invalid = profile
                invalid.password = "invalid fixture password"
                do {
                    try await invalid.testConnection()
                    XCTFail("Connection test accepted invalid credentials")
                } catch ServerError.connection {}
            }
            let vault = Vault()
            _ = try await vault.initialize(Archive(root.appendingPathComponent(service), secret: Keys.random()), days: 30)
            if phase == "create" {
                try await profile.prepare(key: secret, joining: false)
                do {
                    try await profile.prepare(key: Keys.random(), joining: false)
                    XCTFail("Existing history was overwritten")
                } catch ServerError.createHistory {} catch let failure as SFTPFailure {
                    XCTAssertEqual(failure.step, .createHistoryError)
                }
                try await profile.testConnection(joiningWith: secret)
                do {
                    try await profile.testConnection(joiningWith: Keys.random())
                    XCTFail("Connection test accepted a wrong key")
                } catch StorageError.wrongKey {}
                let input = root.appendingPathComponent("Mac file.bin")
                try Data(repeating: 81, count: 4_194_309).write(to: input)
                _ = try await vault.insert(Clip(source: "Finder", kind: .file, text: input.path,
                    items: [["public.file-url": Data(input.absoluteString.utf8)]]), files: [input])
                try FileManager.default.removeItem(at: input)
                for text in ["Swift 🌱", "Delete me"] {
                    _ = try await vault.insert(Clip(source: "Swift", kind: .text, text: text,
                                                   items: [["public.utf8-plain-text": Data(text.utf8),
                                                            "public.rtf": Data(repeating: 65, count: 131073)]]))
                }
            } else {
                try await profile.prepare(key: secret, joining: true)
                // Simulate an update that lost the old preferences but kept the
                // sync key. Exercise real remote validation with fake Keychain I/O.
                let fixture = SyncStoreTests.Fixture()
                let store = fixture.store
                var invalid = profile
                invalid.password = "wrong password"
                for (server, candidate) in [(invalid, secret), (profile, Keys.random())] {
                    do {
                        _ = try await store.connect(server: server, key: candidate, joining: true, allowed: { true })
                        XCTFail("Recovery accepted invalid credentials or key")
                    } catch ServerError.connection {} catch StorageError.wrongKey {}
                    XCTAssertTrue(fixture.writes.isEmpty)
                    XCTAssertEqual(try store.savedKey(), secret)
                    XCTAssertNil(try store.load().folder)
                }
                let saved = try XCTUnwrap(store.savedKey())
                let connected = try await store.connect(server: profile, key: saved, joining: true, allowed: { true })
                let account = try XCTUnwrap(connected.credential)
                XCTAssertEqual(fixture.writes, [account])
                XCTAssertEqual(try fixture.store.load().folder?.credential, account)
                XCTAssertEqual(try fixture.store.savedKey(), secret)
                let recovered = try JSONDecoder().decode(ServerProfile.self, from: XCTUnwrap(fixture.secrets[account]))
                XCTAssertEqual(recovered.fingerprint, profile.fingerprint)
                try await recovered.prepare(key: saved, joining: true)
                var other = profile
                other.path = "/Other"
                try await other.prepare(key: secret, joining: true)
                do {
                    try await profile.prepare(key: Keys.random(), joining: true)
                    XCTFail("Wrong key accepted")
                } catch StorageError.wrongKey {}
            }
            let transfer = expectation(description: "\(service) \(phase) started")
            if phase == "create" {
                _ = try await profile.sync(vault: vault, key: secret, days: 30, direction: .download) {
                    XCTFail("A download check must not upload queued clips")
                }
            }
            let result = try await profile.sync(vault: vault, key: secret, days: 30,
                                                direction: phase == "create" ? .upload : .download) { transfer.fulfill() }
            await fulfillment(of: [transfer], timeout: 1)
            _ = try await profile.sync(vault: vault, key: secret, days: 30) { XCTFail("Idle server poll") }
            XCTAssertEqual(Set(result.rows.map(\.text)), phase == "create" ?
                           ["Swift 🌱", "Delete me", "Mac file.bin"] : ["Swift 🌱", "Windows ✓", "PC file.bin"])
            if phase != "create" {
                let file = try XCTUnwrap(result.rows.first { $0.kind == .file })
                let pasted = try await vault.forPaste(file.id)
                let url = try XCTUnwrap(URL(dataRepresentation: XCTUnwrap(pasted.items.first?["public.file-url"]), relativeTo: nil))
                XCTAssertEqual(try Data(contentsOf: url), Data(repeating: 67, count: 4_194_310))
                let windows = try XCTUnwrap(result.rows.first { $0.text == "Windows ✓" })
                let payload = try await vault.fetch(windows.id)
                XCTAssertEqual(payload.items.first?["public.rtf"], Data(repeating: 66, count: 131073))
                let id = try XCTUnwrap(result.rows.first { $0.text == "Swift 🌱" }?.id)
                _ = try await vault.delete([id,file.id])
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
                let after = try await profile.sync(vault: vault, key: secret, days: 30)
                XCTAssertEqual(after.rows.map(\.text), ["Windows ✓"])
            }
        }
    }
}
