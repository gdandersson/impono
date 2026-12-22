import Foundation

enum ServerError: LocalizedError {
    case connection, changed, invalid
    var errorDescription: String? {
        switch self {
        case .connection: tr(.serverError)
        case .changed: tr(.hostChanged)
        case .invalid: tr(.invalidServer)
        }
    }
}

enum ServerDirectory {
    case parent, createHistory, existingHistory
}

struct ServerProfile: Codable, Sendable {
    var service = "SFTP"
    var host = ""
    var port = "22"
    var username = ""
    var password = ""
    var path = "."
    var fingerprint = ""

    var directory: String { (path.hasSuffix("/") ? path : path + "/") + "Impono History" }

    var endpointValid: Bool {
        !host.isEmpty && !host.contains(where: { $0.isWhitespace || $0.isNewline || "/@?#\\\0".contains($0) })
            && (UInt16(port) ?? 0) > 0 && port.allSatisfy(\.isNumber)
    }

    var valid: Bool {
        endpointValid && !username.isEmpty && !password.isEmpty && !path.isEmpty
            && [username, password, path].allSatisfy { $0.rangeOfCharacter(from: .controlCharacters) == nil }
            && !path.split(separator: "/").contains("..")
            && (service == "FTP" || (service == "SFTP" && fingerprint.hasPrefix("SHA256:")))
    }

    private func connect(_ directory: ServerDirectory) throws -> any ServerFiles {
        guard valid else { throw ServerError.invalid }
        try Task.checkCancellation()
        if service == "FTP" { return try FTPFiles(self, target: directory) }
        return try SFTPFiles(self, target: directory)
    }

    // Test the configured parent even before a history or sync key exists.
    func testConnection() async throws {
        _ = try connect(.parent).list()
    }

    func prepare(key: Data, joining: Bool) async throws {
        guard key.count == 32 else { throw StorageError.wrongKey }
        let files = try connect(joining ? .existingHistory : .createHistory)
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sentinel = root.appendingPathComponent("key.impono")
        if joining {
            try files.read("key.impono", limit: 28).write(to: sentinel)
            _ = try Archive(root, secret: key, create: false)
        } else {
            _ = try Archive(root, secret: key)
            try files.publish("key.impono", data: Data(contentsOf: sentinel))
        }
    }

    func configure(key: Data, joining: Bool) async throws -> Folder {
        // Confirm that both secrets can be saved before creating a remote history.
        guard key.count == 32 else { throw StorageError.wrongKey }
        let id = "Server-" + UUID().uuidString
        try Keys.save(JSONEncoder().encode(self), as: id)
        do {
            try Keys.save(key, as: "Sync")
            try await prepare(key: key, joining: joining)
            let folder = Folder(provider: service, name: "\(host):\(port) · \(path)", credential: id)
            UserDefaults.standard.set(try JSONEncoder().encode(folder), forKey: "folder")
            return folder
        } catch {
            try? Keys.forget(id)
            throw error
        }
    }

    private static func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        return root
    }

    // Only ciphertext enters the temporary directory. Reuse Vault's deletion and
    // retention rules while avoiding a full download on every polling interval.
    func sync(vault: Vault, key: Data, days: Int) async throws -> Vault.Snapshot {
        let files = try connect(.existingHistory)
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try files.read("key.impono", limit: 28).write(to: root.appendingPathComponent("key.impono"))
        let staged = try Archive(root, secret: key, create: false)
        let names = try files.list()
        guard names.contains("key.impono") else { throw StorageError.notFound }
        func ids(_ suffix: String) -> Set<UUID> {
            Set(names.compactMap { name in
                guard name.hasSuffix(suffix), let id = UUID(uuidString: String(name.dropLast(suffix.count))),
                      name == id.uuidString + suffix else { return nil }
                return id
            })
        }
        let live = ids(".clip"), removed = ids(".removed")
        let local = try await vault.localIndex()
        for id in removed.intersection(local.active.union(live)) {
            try Task.checkCancellation()
            let url = staged.url(id, deleted: true)
            try files.read(url.lastPathComponent, limit: 28).write(to: url)
            _ = try staged.open(url)
        }
        for id in live.subtracting(local.active).subtracting(local.deleted).subtracting(removed) {
            try Task.checkCancellation()
            let url = staged.url(id)
            try files.read(url.lastPathComponent, limit: 160 * 1024 * 1024).write(to: url)
        }
        let snapshot = try await vault.merge(staged, days: days, listedIDs: live)
        // Publish the authenticated tombstone before removing the encrypted clip.
        for id in try staged.ids(deleted: true) {
            try Task.checkCancellation()
            let url = staged.url(id, deleted: true)
            if !removed.contains(id) { try files.publish(url.lastPathComponent, data: Data(contentsOf: url)) }
            if live.contains(id) { try files.delete(staged.url(id).lastPathComponent) }
        }
        for id in try staged.ids().subtracting(live).subtracting(removed) {
            try Task.checkCancellation()
            let url = staged.url(id)
            try files.publish(url.lastPathComponent, data: Data(contentsOf: url))
        }
        return snapshot
    }
}

extension Folder {
    func synchronize(vault: Vault, key: Data, days: Int) async throws -> Vault.Snapshot {
        guard let credential else { return try await vault.sync(self, key: key, days: days) }
        guard let data = try Keys.value(credential) else { throw StorageError.missingKey }
        let server = try JSONDecoder().decode(ServerProfile.self, from: data)
        return try await server.sync(vault: vault, key: key, days: days)
    }
}

protocol ServerFiles: AnyObject {
    func list() throws -> Set<String>
    func read(_ name: String, limit: Int) throws -> Data
    func publish(_ name: String, data: Data) throws
    func delete(_ name: String) throws
}
