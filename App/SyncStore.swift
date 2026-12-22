import Foundation

/// A connection becomes active only when its private, atomic settings file is
/// committed. Credentials and encryption keys never go into the file.
@MainActor
struct SyncStore {
    struct State: Codable {
        let version: Int
        let folder: Folder?
        let keyID: UUID?

        init(folder: Folder? = nil, keyID: UUID? = nil) {
            version = 1
            self.folder = folder
            self.keyID = keyID
        }

        // Older versions stored the sole sync key in the "Sync" account.
        var account: String { keyID.map { "Sync-" + $0.uuidString } ?? "Sync" }
    }

    var defaults = UserDefaults.standard
    var directory: URL?
    var readKey: (String) throws -> Data? = Keys.read
    var addSecret: (Data, String) throws -> Void = Keys.add
    var removeSecret: (String) throws -> Void = Keys.forget

    private func location() throws -> URL {
        let base = try directory ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Impono")
        return base.appendingPathComponent("Sync.json")
    }

    private func commit(_ state: State) throws {
        let file = try location()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
        // The file is authoritative, even after an explicit disconnect.
        defaults.removeObject(forKey: "folder")
    }

    func load() throws -> State {
        let file = try location()
        do {
            let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
            guard state.version == 1 else { throw StorageError.invalid }
            return state
        } catch CocoaError.fileReadNoSuchFile {
            guard defaults.object(forKey: "folder") != nil else { return State() }
            guard let data = defaults.data(forKey: "folder") else { throw StorageError.invalid }
            let state = State(folder: try JSONDecoder().decode(Folder.self, from: data))
            try commit(state)
            return state
        }
    }

    func savedKey() throws -> Data? {
        try readKey(load().account)
    }

    func connect(server: ServerProfile, key: Data, joining: Bool,
                 allowed: () -> Bool) async throws -> Folder {
        let folder = Folder(provider: server.service, name: "\(server.host):\(server.port) · \(server.path)",
                            credential: "Server-" + UUID().uuidString)
        return try await connect(folder, key: key, joining: joining, profile: JSONEncoder().encode(server), allowed: allowed) {
            try await server.prepare(key: key, joining: joining)
        }
    }

    func connect(_ folder: Folder, key: Data, joining: Bool, profile: Data? = nil, allowed: () -> Bool,
                 prepare: () async throws -> Void) async throws -> Folder {
        let previous = try load()
        guard previous.folder == nil, allowed() else { throw CancellationError() }
        guard key.count == 32 else { throw StorageError.wrongKey }
        let existing = try readKey(previous.account)
        let next = State(folder: folder, keyID: existing == nil || existing == key ? previous.keyID : UUID())
        // Joining only reads and authenticates the remote marker. A bad
        // password, pin or archive key must fail before any Keychain change.
        if joining { try await prepare() }
        try Task.checkCancellation()
        guard allowed() else { throw CancellationError() }
        var staged: [String] = []
        do {
            // Creating needs a recoverable key before the first remote write.
            // Add only new accounts. Never overwrite an earlier sync key.
            if existing != key {
                try addSecret(key, next.account)
                staged.append(next.account)
            }
            if let profile, let credential = folder.credential {
                try addSecret(profile, credential)
                staged.append(credential)
            }
            if !joining {
                try await prepare()
                // If activation fails, retain the key for the created archive.
                staged.removeAll { $0 == next.account }
                try Task.checkCancellation()
                guard allowed() else { throw CancellationError() }
            }
            try commit(next)
            return folder
        } catch {
            for account in staged { try? removeSecret(account) }
            throw error
        }
    }

    func disconnect() throws -> String? {
        let state = try load()
        try commit(State(keyID: state.keyID))
        guard let id = state.folder?.credential, id.hasPrefix("Server-"),
              UUID(uuidString: String(id.dropFirst("Server-".count))) != nil else { return nil }
        return id
    }
}
