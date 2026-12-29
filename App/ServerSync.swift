import Foundation
#if SWIFT_PACKAGE
import ImponoCore
#endif

enum ServerError: LocalizedError {
    case connection, changed, invalid
    case historyDirectory, historyMarker, createHistory, writeHistory
    var errorDescription: String? {
        switch self {
        case .connection: tr(.serverError)
        case .changed: tr(.hostChanged)
        case .invalid: tr(.invalidServer)
        case .historyDirectory: tr(.historyDirectory)
        case .historyMarker: tr(.historyMarker)
        case .createHistory: tr(.createHistoryError)
        case .writeHistory: tr(.writeHistoryError)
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

    // A read-only parent test never claims that history creation will work.
    // Joining with a key checks the very same marker as Enable sync.
    @discardableResult
    func testConnection(joiningWith key: Data? = nil) async throws -> String? {
        let files = try connect(key == nil ? .parent : .existingHistory)
        if let key {
            try validateHistory(files, key: key)
        } else {
            _ = try files.list()
        }
        return (files as? SFTPFiles)?.parent
    }

    private func validateHistory(_ files: any ServerFiles, key: Data) throws {
        let names: Set<String>
        do { names = try files.list() }
        catch ServerError.connection { throw ServerError.historyDirectory }
        guard names.contains("key.impono") else { throw ServerError.historyMarker }
        let marker: Data
        do { marker = try files.read("key.impono", limit: 28) }
        catch ServerError.connection { throw ServerError.historyMarker }
        guard marker.count == 28 else { throw ServerError.historyMarker }
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try marker.write(to: root.appendingPathComponent("key.impono"))
        _ = try Archive(root, secret: key, create: false)
    }

    func prepare(key: Data, joining: Bool) async throws {
        guard key.count == 32 else { throw StorageError.wrongKey }
        if joining {
            try validateHistory(connect(.existingHistory), key: key)
            return
        }
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try Archive(root, secret: key)
        let data = try Data(contentsOf: root.appendingPathComponent("key.impono"))
        let files = try connect(.createHistory)
        do { try files.publish("key.impono", data: data) }
        catch ServerError.connection { throw ServerError.writeHistory }
    }

    private static func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        return root
    }

    // Only ciphertext enters the temporary directory. Reuse Vault's deletion and
    // retention rules while avoiding a full download on every polling interval.
    func sync(vault: Vault, key: Data, days: Int, limitMB: Int = 0,
              direction: SyncDirection = .both,
              onTransfer: @Sendable @escaping () -> Void = {}) async throws -> Vault.Snapshot {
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
        let downloads = direction.contains(.download) ?
            live.subtracting(local.active).subtracting(local.deleted).subtracting(removed) : []
        if !downloads.isEmpty { onTransfer() }
        for id in downloads {
            try Task.checkCancellation()
            let url = staged.url(id)
            try files.read(url.lastPathComponent, limit: 160 * 1024 * 1024).write(to: url)
            let clip = try staged.load(id)
            guard clip.date >= History.cutoff(days: days), try FileTransfer.allowed(clip, limitMB: limitMB) else { continue }
            for (index, entry) in try FileTransfer.parse(clip).enumerated() {
                try entry.parts(id: id, index: index) { name, count in
                    try files.read(name, limit: count + 28).write(to: root.appendingPathComponent(name))
                }
            }
        }
        let snapshot = try await vault.merge(staged, days: days, listedIDs: live, limitMB: limitMB, direction: direction) {
            if downloads.isEmpty { onTransfer() }
        }
        guard direction.contains(.upload) else { return snapshot }
        // Publish the authenticated tombstone before removing the encrypted clip.
        for id in try staged.ids(deleted: true) {
            try Task.checkCancellation()
            let url = staged.url(id, deleted: true)
            if !removed.contains(id) { try files.publish(url.lastPathComponent, data: Data(contentsOf: url)) }
            for name in names where FileTransfer.isPart(name, of: id) { try files.delete(name) }
            if live.contains(id) { try files.delete(staged.url(id).lastPathComponent) }
        }
        for id in try staged.ids().subtracting(live).subtracting(removed) {
            try Task.checkCancellation()
            let url = staged.url(id)
            for (index, entry) in try FileTransfer.parse(staged.load(id)).enumerated() {
                try entry.parts(id: id, index: index) { name, count in
                    let part = root.appendingPathComponent(name)
                    if names.contains(name) {
                        // A previous upload may have stopped before publishing its manifest.
                        let prior = try files.read(name, limit: count + 28)
                        try prior.write(to: part)
                        _ = try staged.readPart(name, count: count)
                    } else {
                        try files.publish(name, data: Data(contentsOf: part))
                    }
                }
            }
            try files.publish(url.lastPathComponent, data: Data(contentsOf: url))
        }
        return snapshot
    }
}

extension Folder {
    func synchronize(vault: Vault, key: Data, days: Int, limitMB: Int = 0,
                     direction: SyncDirection = .both,
                     onTransfer: @Sendable @escaping () -> Void = {}) async throws -> Vault.Snapshot {
        guard let credential else {
            return try await vault.sync(self, key: key, days: days, limitMB: limitMB, direction: direction, onTransfer: onTransfer)
        }
        guard let data = try Keys.value(credential) else { throw StorageError.missingKey }
        let server = try JSONDecoder().decode(ServerProfile.self, from: data)
        return try await server.sync(vault: vault, key: key, days: days, limitMB: limitMB, direction: direction, onTransfer: onTransfer)
    }
}

protocol ServerFiles: AnyObject {
    func list() throws -> Set<String>
    func read(_ name: String, limit: Int) throws -> Data
    func publish(_ name: String, data: Data) throws
    func delete(_ name: String) throws
}
