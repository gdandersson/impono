import Foundation
#if SWIFT_PACKAGE
import ImponoCore
#endif

// The .clip contains only basenames and decimal byte lengths for file copies.
// Each part is sealed by Archive with its full filename as authenticated data.
struct FileTransfer {
    static let nameKey = FilePreview.nameKey
    static let sizeKey = FilePreview.sizeKey
    static let chunkSize = 4 * 1024 * 1024
    let name: String
    let size: Int

    var record: [String: Data] {
        [Self.nameKey: Data(name.utf8), Self.sizeKey: Data(String(size).utf8)]
    }

    init(name: String, size: Int) throws {
        guard size >= 0, !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { throw StorageError.invalid }
        self.name = name
        self.size = size
    }

    static func parse(_ clip: Clip) throws -> [FileTransfer] {
        guard clip.items.contains(where: { $0[nameKey] != nil || $0[sizeKey] != nil }) else { return [] }
        guard clip.kind == .file else { throw StorageError.invalid }
        return try clip.items.map { item in
            guard item.count == 2, let bytes = item[nameKey], let name = String(data: bytes, encoding: .utf8),
                  let length = item[sizeKey], let size = Int(String(decoding: length, as: UTF8.self)) else {
                throw StorageError.invalid
            }
            return try FileTransfer(name: name, size: size)
        }
    }

    static func fits(_ lengths: [Int], limitMB: Int) -> Bool {
        guard limitMB > 0 else { return true }
        var available = min(limitMB, Int.max / 1_048_576) * 1_048_576
        for length in lengths {
            guard length <= available else { return false }
            available -= length
        }
        return true
    }

    static func allowed(_ clip: Clip, limitMB: Int) throws -> Bool {
        // Never follow a path supplied by another machine or a legacy clipboard.
        guard !clip.items.contains(where: { $0["public.file-url"] != nil }) else { return false }
        let files = try parse(clip)
        if !files.isEmpty { return fits(files.map(\.size), limitMB: limitMB) }
        let bytes = clip.items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }
        return fits([max(bytes, clip.text.utf8.count)], limitMB: limitMB)
    }

    func parts(id: UUID, index: Int, _ body: (String, Int) throws -> Void) throws {
        var offset = 0
        while offset < size {
            try Task.checkCancellation()
            let count = min(Self.chunkSize, size - offset)
            try body("\(id.uuidString)-\(index)-\(offset).filepart", count)
            offset += count
        }
    }

    static func isPart(_ name: String, of id: UUID) -> Bool {
        guard name.hasPrefix(id.uuidString + "-"), name.hasSuffix(".filepart") else { return false }
        let fields = name.dropFirst(37).dropLast(9).split(separator: "-", omittingEmptySubsequences: false)
        return fields.count == 2 && fields.allSatisfy { UInt64($0) != nil }
    }
}

extension Archive {
    func removeParts(_ id: UUID) throws {
        for name in try files.contentsOfDirectory(atPath: root.path) where FileTransfer.isPart(name, of: id) {
            try files.removeItem(at: root.appendingPathComponent(name))
        }
    }

    // Only the live Finder capture supplies URLs. History and server metadata
    // are never used as instructions to read a local file.
    func snapshotFiles(_ clip: Clip, urls: [URL], limitMB: Int, syncFiles: Bool = true) throws -> Clip {
        guard clip.kind == .file, !urls.isEmpty, urls.count == clip.items.count else { return clip }
        let scopes = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scopes.forEach { $0.stopAccessingSecurityScopedResource() } }
        var entries = [FileTransfer]()
        for url in urls {
            guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else { return clip }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return clip }
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else { return clip }
            entries.append(try FileTransfer(name: url.lastPathComponent, size: size))
        }
        guard syncFiles, FileTransfer.fits(entries.map(\.size), limitMB: limitMB) else {
            let items = zip(clip.items, entries).map { record, entry in
                var local = record
                local[FilePreview.localSizeKey] = Data(String(entry.size).utf8)
                return local
            }
            return Clip(id: clip.id, date: clip.date, source: clip.source, bundleID: clip.bundleID,
                        kind: .file, text: clip.text, items: items)
        }
        do {
            for (index, entry) in entries.enumerated() {
                let input = try FileHandle(forReadingFrom: urls[index])
                defer { try? input.close() }
                try entry.parts(id: clip.id, index: index) { name, count in
                    guard let data = try input.read(upToCount: count), data.count == count else { throw StorageError.invalid }
                    try seal(data, root.appendingPathComponent(name))
                }
                guard try input.read(upToCount: 1) == nil else { throw StorageError.invalid }
            }
            return Clip(id: clip.id, date: clip.date, source: clip.source, bundleID: clip.bundleID,
                        kind: .file, text: entries.map(\.name).joined(separator: "\n"), items: entries.map(\.record))
        } catch {
            try? removeParts(clip.id)
            throw error
        }
    }

    func readPart(_ name: String, count: Int) throws -> Data {
        let url = root.appendingPathComponent(name)
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == count + 28 else { throw StorageError.invalid }
        let data = try open(url)
        guard data.count == count else { throw StorageError.invalid }
        return data
    }

    func transfer(_ clip: Clip, from source: Archive) throws {
        // Publish the manifest last. An interrupted transfer can retry the same parts.
        for (index, entry) in try FileTransfer.parse(clip).enumerated() {
            try entry.parts(id: clip.id, index: index) { name, count in
                try seal(source.readPart(name, count: count), root.appendingPathComponent(name))
            }
        }
        try put(clip)
    }

    func preparePaste(_ clip: Clip) throws -> Clip {
        let entries = try FileTransfer.parse(clip)
        guard !entries.isEmpty else { return clip }
        let cache = files.temporaryDirectory.appendingPathComponent("ImponoPaste", isDirectory: true)
        try files.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let base = cache.appendingPathComponent("\(clip.id)-\(UUID())", isDirectory: true)
        try files.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            var records = [[String: Data]]()
            for (index, entry) in entries.enumerated() {
                let dir = base.appendingPathComponent(String(index), isDirectory: true)
                try files.createDirectory(at: dir, withIntermediateDirectories: false)
                let url = dir.appendingPathComponent(entry.name)
                try Data().write(to: url, options: .withoutOverwriting)
                let output = try FileHandle(forWritingTo: url)
                defer { try? output.close() }
                try entry.parts(id: clip.id, index: index) { name, count in
                    try output.write(contentsOf: readPart(name, count: count))
                }
                records.append(["public.file-url": Data(url.absoluteString.utf8)])
            }
            return Clip(id: clip.id, date: clip.date, source: clip.source, bundleID: clip.bundleID,
                        kind: .file, text: clip.text, items: records)
        } catch {
            try? files.removeItem(at: base)
            throw error
        }
    }

    static func cleanPastes(id: UUID? = nil) {
        let manager = FileManager.default
        let cache = manager.temporaryDirectory.appendingPathComponent("ImponoPaste", isDirectory: true)
        guard let list = try? manager.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for url in list {
            let name = url.lastPathComponent
            guard name.count == 73, let owner = UUID(uuidString: String(name.prefix(36))),
                  name.hasPrefix(owner.uuidString + "-"), UUID(uuidString: String(name.suffix(36))) != nil else { continue }
            let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
            if id == owner || (id == nil && (created?.timeIntervalSinceNow ?? 0) < -3600) {
                try? manager.removeItem(at: url)
            }
        }
    }
}
