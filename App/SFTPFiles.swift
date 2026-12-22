import Foundation
import CSSH2

private final class SSHConnection {
    static let initialized = libssh2_init(0)
    let socket: ServerSocket
    let session: OpaquePointer
    let fingerprint: String

    init(_ profile: ServerProfile) throws {
        guard Self.initialized == 0 else { throw ServerError.connection }
        socket = try ServerSocket(profile)
        guard let session = libssh2_session_init_ex(nil, nil, nil, nil) else { throw ServerError.connection }
        libssh2_session_set_timeout(session, 15000)
        guard libssh2_session_handshake(session, socket.fd) == 0,
              let hash = libssh2_hostkey_hash(session, LIBSSH2_HOSTKEY_HASH_SHA256) else {
            libssh2_session_free(session)
            throw ServerError.connection
        }
        self.session = session
        fingerprint = "SHA256:" + Data(bytes: hash, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    deinit { libssh2_session_free(session) }
}

struct SFTPFailure: LocalizedError {
    let step: Message
    let path: String
    let status: UInt

    var errorDescription: String? {
        let code = status == 0 ? "" : " (SFTP \(status))"
        return tr(step) + code + "\n" + path
    }
}

final class SFTPFiles: ServerFiles {
    let parent: String
    private let connection: SSHConnection
    private let channel: OpaquePointer
    private let directory: String

    static func fingerprint(_ profile: ServerProfile) async throws -> String {
        try SSHConnection(profile).fingerprint
    }

    init(_ profile: ServerProfile, target: ServerDirectory) throws {
        connection = try SSHConnection(profile)
        guard connection.fingerprint == profile.fingerprint else { throw ServerError.changed }
        try Task.checkCancellation()
        guard libssh2_userauth_password_ex(connection.session, profile.username, UInt32(profile.username.utf8.count),
                                          profile.password, UInt32(profile.password.utf8.count), nil) == 0,
              let channel = libssh2_sftp_init(connection.session) else { throw ServerError.connection }
        self.channel = channel
        parent = Self.resolve(profile.path, channel: channel)
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        directory = target == .parent ? parent : prefix + "Impono History"
        if target == .createHistory {
            // Ask for a direct child of the login directory first. Some servers
            // require the absolute spelling returned by REALPATH instead.
            if profile.path == ".", parent.hasPrefix("/"), mkdir("Impono History") { return }
            if mkdir(directory) { return }
            let failure = failure(.createHistoryError)
            // A previous attempt can leave an empty directory if the first
            // upload failed. Never replace a marker or any existing content.
            guard let entries = try? list(), entries.subtracting([".", ".."]).isEmpty else { throw failure }
        }
    }

    private func mkdir(_ path: String) -> Bool {
        libssh2_sftp_mkdir_ex(channel, path, UInt32(path.utf8.count), 0o700) == 0
    }

    // SFTP REALPATH uses the server's view of the login directory, including
    // chroots. Servers without REALPATH retain the original relative path.
    private static func resolve(_ path: String, channel: OpaquePointer) -> String {
        guard !path.hasPrefix("/") else { return path }
        var bytes = [CChar](repeating: 0, count: 4096)
        let capacity = UInt32(bytes.count)
        let count = libssh2_sftp_symlink_ex(channel, path, UInt32(path.utf8.count),
                                             &bytes, capacity, LIBSSH2_SFTP_REALPATH)
        guard count > 0, count < capacity,
              let resolved = String(bytes: bytes.prefix(Int(count)).map({ UInt8(bitPattern: $0) }), encoding: .utf8),
              resolved.hasPrefix("/"), !resolved.contains("\0") else { return path }
        return resolved
    }

    private func failure(_ step: Message) -> SFTPFailure {
        let status = libssh2_sftp_last_error(channel)
        if step == .createHistoryError, status == LIBSSH2_FX_PERMISSION_DENIED {
            return SFTPFailure(step: .createDenied, path: directory, status: status)
        }
        if step == .historyDirectory, directory != parent,
           status == LIBSSH2_FX_NO_SUCH_FILE || status == LIBSSH2_FX_NO_SUCH_PATH {
            return SFTPFailure(step: .missingServerHistory, path: directory, status: status)
        }
        return SFTPFailure(step: step, path: directory, status: status)
    }

    deinit { libssh2_sftp_shutdown(channel) }

    func list() throws -> Set<String> {
        try entries(foldersOnly: false)
    }

    static func browse(_ profile: ServerProfile) async throws -> (parent: String, folders: [String]) {
        guard profile.service == "SFTP", profile.valid else { throw ServerError.invalid }
        try Task.checkCancellation()
        let files = try SFTPFiles(profile, target: .parent)
        let folders = try files.entries(foldersOnly: true).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return (files.parent, folders)
    }

    private func entries(foldersOnly: Bool) throws -> Set<String> {
        guard let handle = libssh2_sftp_open_ex(channel, directory, UInt32(directory.utf8.count), 0, 0,
                                                LIBSSH2_SFTP_OPENDIR) else { throw failure(.historyDirectory) }
        defer { libssh2_sftp_close_handle(handle) }
        var entries = Set<String>()
        var bytes = [CChar](repeating: 0, count: 4096)
        var total = 0
        while true {
            try Task.checkCancellation()
            var attrs = LIBSSH2_SFTP_ATTRIBUTES()
            let n = libssh2_sftp_readdir_ex(handle, &bytes, bytes.count, nil, 0, &attrs)
            if n == 0 { return entries }
            guard n > 0 else { throw failure(.historyDirectory) }
            total += Int(n)
            guard total <= 16 * 1024 * 1024 else { throw ServerError.connection }
            let raw = bytes.prefix(Int(n)).map { UInt8(bitPattern: $0) }
            if foldersOnly {
                guard attrs.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0,
                      attrs.permissions & UInt(LIBSSH2_SFTP_S_IFMT) == UInt(LIBSSH2_SFTP_S_IFDIR),
                      let name = String(bytes: raw, encoding: .utf8),
                      name != ".", name != "..", !name.contains("/"),
                      name.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
                entries.insert(name)
            } else {
                entries.insert(String(decoding: raw, as: UTF8.self))
            }
        }
    }

    func read(_ name: String, limit: Int) throws -> Data {
        let path = directory + "/" + name
        guard let handle = libssh2_sftp_open_ex(channel, path, UInt32(path.utf8.count), UInt(LIBSSH2_FXF_READ),
                                                0, LIBSSH2_SFTP_OPENFILE) else { throw ServerError.connection }
        defer { libssh2_sftp_close_handle(handle) }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 65536)
        while true {
            try Task.checkCancellation()
            let n = bytes.withUnsafeMutableBytes { libssh2_sftp_read(handle, $0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count) }
            if n == 0 { return data }
            guard n > 0, data.count + n <= limit else { throw ServerError.connection }
            data.append(bytes, count: n)
        }
    }

    func publish(_ name: String, data: Data) throws {
        let temporary = directory + "/" + UUID().uuidString + ".tmp"
        let path = directory + "/" + name
        let flags = UInt(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_EXCL)
        guard let handle = libssh2_sftp_open_ex(channel, temporary, UInt32(temporary.utf8.count), flags,
                                                0o600, LIBSSH2_SFTP_OPENFILE) else { throw failure(.writeHistoryError) }
        do {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    try Task.checkCancellation()
                    let start = bytes.baseAddress!.advanced(by: offset).assumingMemoryBound(to: CChar.self)
                    let n = libssh2_sftp_write(handle, start, bytes.count - offset)
                    guard n > 0 else { throw failure(.writeHistoryError) }
                    offset += n
                }
            }
        } catch {
            libssh2_sftp_close_handle(handle)
            libssh2_sftp_unlink_ex(channel, temporary, UInt32(temporary.utf8.count))
            throw error
        }
        guard libssh2_sftp_close_handle(handle) == 0 else {
            let error = failure(.writeHistoryError)
            libssh2_sftp_unlink_ex(channel, temporary, UInt32(temporary.utf8.count))
            throw error
        }
        guard libssh2_sftp_rename_ex(channel, temporary, UInt32(temporary.utf8.count),
                                     path, UInt32(path.utf8.count), 0) == 0 else {
            let error = failure(.renameHistoryError)
            libssh2_sftp_unlink_ex(channel, temporary, UInt32(temporary.utf8.count))
            throw error
        }
    }

    func delete(_ name: String) throws {
        let path = directory + "/" + name
        guard libssh2_sftp_unlink_ex(channel, path, UInt32(path.utf8.count)) == 0 else { throw ServerError.connection }
    }
}
