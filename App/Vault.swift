import Foundation
import CryptoKit
import Security
#if SWIFT_PACKAGE
import ImponoCore
#endif

enum StorageError: LocalizedError {
    case keychain(OSStatus), missingKey, wrongKey, folder, invalid, notFound
    var errorDescription: String? {
        switch self {
        case .keychain(let status): return tr(.keychain, String(status))
        case .missingKey: return tr(.missingKey)
        case .wrongKey: return tr(.wrongKey)
        case .folder: return tr(.folderError)
        case .invalid: return tr(.invalidFile)
        case .notFound: return tr(.notFound)
        }
    }
}

enum Keys {
    static func random() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "app.impono.mac",
         kSecAttrAccount as String: name]
    }

    static func read(_ name: String) throws -> Data? {
        let data = try value(name)
        guard data == nil || data?.count == 32 else { throw StorageError.missingKey }
        return data
    }

    static func value(_ name: String) throws -> Data? {
        var request = query(name)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw StorageError.keychain(status)
        }
        return data
    }

    static func forget(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.keychain(status) }
    }

    // A duplicate is a conflict, never permission to replace a retained sync key.
    static func add(_ data: Data, as name: String) throws {
        var request = query(name)
        request[kSecValueData as String] = data
        let status = SecItemAdd(request as CFDictionary, nil)
        guard status == errSecSuccess else { throw StorageError.keychain(status) }
    }

    static func save(_ data: Data, as name: String) throws {
        var request = query(name)
        request[kSecValueData as String] = data
        var status = SecItemAdd(request as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query(name) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw StorageError.keychain(status) }
    }
}

struct Folder: Codable, Sendable {
    let provider: String
    let bookmark: Data
    let name: String
    var credential: String?

    init(provider: String, name: String, credential: String) {
        self.provider = provider
        self.name = name
        self.credential = credential
        bookmark = Data()
    }

    init(provider: String, url: URL) throws {
        self.provider = provider
        name = url.lastPathComponent
        #if os(iOS)
        bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    func access<T>(_ action: (URL) throws -> T) throws -> T {
        var stale = false
        #if os(iOS)
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        #endif
        let url = try URL(resolvingBookmarkData: bookmark, options: options,
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        guard url.startAccessingSecurityScopedResource() else { throw StorageError.folder }
        defer { url.stopAccessingSecurityScopedResource() }
        return try action(url.appendingPathComponent("Impono History", isDirectory: true))
    }
}

/// Each file is independently authenticated, including its ID and purpose.
struct Archive {
    let root: URL
    let key: SymmetricKey
    let files = FileManager.default

    init(_ url: URL, secret: Data, create: Bool = true) throws {
        guard secret.count == 32 else { throw StorageError.wrongKey }
        root = url
        key = SymmetricKey(data: secret)
        let sentinel = root.appendingPathComponent("key.impono")
        if files.fileExists(atPath: root.path) {
            guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw StorageError.folder }
        }
        if files.fileExists(atPath: sentinel.path) {
            do { _ = try open(sentinel) } catch { throw StorageError.wrongKey }
        } else {
            guard create else { throw StorageError.notFound }
            try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard try ids().isEmpty, try ids(deleted: true).isEmpty else { throw StorageError.notFound }
            try seal(Data(), sentinel)
        }
    }

    func url(_ id: UUID, deleted: Bool = false) -> URL {
        root.appendingPathComponent(id.uuidString + (deleted ? ".removed" : ".clip"))
    }

    func seal(_ data: Data, _ destination: URL) throws {
        let box = try AES.GCM.seal(data, using: key, authenticating: Data(destination.lastPathComponent.utf8))
        guard let combined = box.combined else { throw StorageError.invalid }
        try combined.write(to: destination, options: .atomic)
    }

    func open(_ url: URL) throws -> Data {
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (attributes.fileSize ?? 0) <= 160 * 1024 * 1024 else { throw StorageError.invalid }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
        return try AES.GCM.open(box, using: key, authenticating: Data(url.lastPathComponent.utf8))
    }

    func ids(deleted: Bool = false) throws -> Set<UUID> {
        let suffix = deleted ? "removed" : "clip"
        return Set(try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap {
            $0.pathExtension == suffix ? UUID(uuidString: $0.deletingPathExtension().lastPathComponent) : nil
        })
    }

    func load(_ id: UUID) throws -> Clip {
        let clip = try PropertyListDecoder().decode(Clip.self, from: open(url(id)))
        guard clip.id == id else { throw StorageError.invalid }
        return clip
    }

    func put(_ clip: Clip) throws {
        try seal(PropertyListEncoder().encode(clip), url(clip.id))
    }

    func remove(_ id: UUID) throws {
        let marker = url(id, deleted: true)
        if !files.fileExists(atPath: marker.path) { try seal(Data(), marker) }
        let file = url(id)
        if files.fileExists(atPath: file.path) {
            if (try? load(id).kind) == .file { try removeParts(id) }
            try files.removeItem(at: file)
        }
    }
}

/// Only summaries stay in memory. All file operations are serialized off the UI thread.
actor Vault {
    private var archive: Archive?
    private var rows: [UUID: Summary] = [:]
    private var revision = 0

    struct Snapshot: Sendable {
        let revision: Int
        let rows: [Summary]
        var pendingRemovals = false
    }

    func start(days: Int) throws -> Snapshot {
        Archive.cleanPastes()
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        var url = base.appendingPathComponent("Impono/History", isDirectory: true)
        var secret = try Keys.read("Local History")
        if secret == nil {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("key.impono").path) {
                throw StorageError.missingKey
            }
            let generated = Keys.random()
            try Keys.save(generated, as: "Local History")
            secret = generated
        }
        guard let secret else { throw StorageError.missingKey }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        let store = try Archive(url, secret: secret)
        try url.setResourceValues(values)
        return try initialize(store, days: days)
    }

    func initialize(_ store: Archive, days: Int) throws -> Snapshot {
        archive = store
        rows = [:]
        let removed = try store.ids(deleted: true)
        for id in try store.ids() {
            if removed.contains(id) {
                _ = try store.open(store.url(id, deleted: true))
                try store.remove(id)
            } else {
                rows[id] = try store.load(id).summary
            }
        }
        return try prune(days)
    }

    private func local() throws -> Archive {
        guard let archive else { throw StorageError.missingKey }
        return archive
    }

    private func snapshot() -> Snapshot {
        revision += 1
        return Snapshot(revision: revision, rows: rows.values.sorted { $0.date > $1.date })
    }

    func insert(_ original: Clip, files: [URL] = [], limitMB: Int = 0, syncFiles: Bool = true) throws -> Snapshot {
        try capture(original, files: files, limitMB: limitMB, syncFiles: syncFiles).snapshot
    }

    func capture(_ original: Clip, files: [URL], limitMB: Int, syncFiles: Bool) throws -> (snapshot: Snapshot, syncable: Bool) {
        let store = try local()
        let clip = try store.snapshotFiles(original, urls: files, limitMB: limitMB, syncFiles: syncFiles)
        try store.put(clip)
        rows[clip.id] = clip.summary
        return (snapshot(), syncFiles && (try? FileTransfer.allowed(clip, limitMB: limitMB)) == true)
    }

    func fetch(_ id: UUID) throws -> Clip {
        guard rows[id] != nil else { throw StorageError.invalid }
        return try local().load(id)
    }

    func forPaste(_ id: UUID) throws -> Clip {
        try local().preparePaste(fetch(id))
    }

    func cleanPasteCache() { Archive.cleanPastes() }

    func delete(_ ids: Set<UUID>) throws -> Snapshot {
        let store = try local()
        for id in ids {
            if rows[id]?.kind == .file { Archive.cleanPastes(id: id) }
            try store.remove(id)
            rows[id] = nil
        }
        return snapshot()
    }

    func prune(_ days: Int) throws -> Snapshot {
        let cutoff = History.cutoff(days: days)
        return try delete(Set(rows.values.filter { $0.date < cutoff }.map(\.id)))
    }

    func prepare(_ folder: Folder, key: Data, joining: Bool) throws {
        try folder.access { url in
            _ = try Archive(url, secret: key, create: !joining)
        }
    }

    func sync(_ folder: Folder, key: Data, days: Int, limitMB: Int = 0,
              direction: SyncDirection = .both,
              onTransfer: @Sendable @escaping () -> Void = {}) throws -> Snapshot {
        try folder.access { url in
            var error: NSError?
            var result: Result<Snapshot, Error>?
            NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { url in
                result = Result { try merge(Archive(url, secret: key, create: false), days: days,
                                            limitMB: limitMB, direction: direction, onTransfer: onTransfer) }
            }
            if let error { throw error }
            guard let result else { throw StorageError.folder }
            return try result.get()
        }
    }

    // Immutable IDs make retries idempotent. Deletions win over stale offline replicas.
    func localIndex() throws -> (active: Set<UUID>, deleted: Set<UUID>) {
        (Set(rows.keys), try local().ids(deleted: true))
    }

    func merge(_ remote: Archive, days: Int, listedIDs: Set<UUID>? = nil, limitMB: Int = 0,
               direction: SyncDirection = .both,
               onTransfer: @Sendable @escaping () -> Void = {}) throws -> Snapshot {
        var begin: (() -> Void)? = onTransfer
        let store = try local()
        let removed = try store.ids(deleted: true)
        let remoteRemoved = try remote.ids(deleted: true)
        let remoteIDs = try listedIDs ?? remote.ids()
        let download = direction.contains(.download), upload = direction.contains(.upload)
        var pendingRemovals = false
        for id in remoteRemoved.intersection(Set(rows.keys).union(remoteIDs)) where download {
            try Task.checkCancellation()
            _ = try remote.open(remote.url(id, deleted: true))
            if rows[id]?.kind == .file { Archive.cleanPastes(id: id) }
            try store.remove(id)
            rows[id] = nil
            if upload && remoteIDs.contains(id) { try remote.remove(id) }
        }
        let cutoff = History.cutoff(days: days)
        for id in remoteIDs.subtracting(remoteRemoved) {
            try Task.checkCancellation()
            if removed.contains(id) {
                if upload { try remote.remove(id) }
                else { pendingRemovals = true }
            } else if download && rows[id] == nil {
                begin?()
                begin = nil
                let clip = try remote.load(id).forStorage(receivedViaSync: true)
                if clip.date < cutoff {
                    if upload { try remote.remove(id) }
                    else {
                        try store.remove(id)
                        pendingRemovals = true
                    }
                } else if try FileTransfer.allowed(clip, limitMB: limitMB) {
                    try store.transfer(clip, from: remote)
                    rows[id] = clip.summary
                }
            }
        }
        for row in Array(rows.values) {
            try Task.checkCancellation()
            if row.date < cutoff {
                if row.kind == .file { Archive.cleanPastes(id: row.id) }
                try store.remove(row.id)
                rows[row.id] = nil
                if remoteIDs.contains(row.id) {
                    if upload { try remote.remove(row.id) }
                    else { pendingRemovals = true }
                }
            } else if upload && !remoteIDs.contains(row.id) && !remoteRemoved.contains(row.id) {
                let clip = try store.load(row.id).forStorage(receivedViaSync: false)
                if try FileTransfer.allowed(clip, limitMB: limitMB) {
                    begin?()
                    begin = nil
                    try remote.transfer(clip, from: store)
                }
            }
        }
        var result = snapshot()
        result.pendingRemovals = pendingRemovals
        return result
    }
}
