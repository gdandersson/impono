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

final class SFTPFiles: ServerFiles {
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
        directory = target == .parent ? profile.path : profile.directory
        if target == .createHistory && libssh2_sftp_mkdir_ex(channel, directory, UInt32(directory.utf8.count), 0o700) != 0 {
            throw ServerError.connection
        }
    }

    deinit { libssh2_sftp_shutdown(channel) }

    func list() throws -> Set<String> {
        guard let handle = libssh2_sftp_open_ex(channel, directory, UInt32(directory.utf8.count), 0, 0,
                                                LIBSSH2_SFTP_OPENDIR) else { throw ServerError.connection }
        defer { libssh2_sftp_close_handle(handle) }
        var entries = Set<String>()
        var bytes = [CChar](repeating: 0, count: 4096)
        var total = 0
        while true {
            try Task.checkCancellation()
            let n = libssh2_sftp_readdir_ex(handle, &bytes, bytes.count, nil, 0, nil)
            if n == 0 { return entries }
            total += Int(n)
            guard n > 0, total <= 16 * 1024 * 1024 else { throw ServerError.connection }
            entries.insert(String(decoding: bytes.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self))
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
                                                0o600, LIBSSH2_SFTP_OPENFILE) else { throw ServerError.connection }
        do {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    try Task.checkCancellation()
                    let start = bytes.baseAddress!.advanced(by: offset).assumingMemoryBound(to: CChar.self)
                    let n = libssh2_sftp_write(handle, start, bytes.count - offset)
                    guard n > 0 else { throw ServerError.connection }
                    offset += n
                }
            }
        } catch {
            libssh2_sftp_close_handle(handle)
            libssh2_sftp_unlink_ex(channel, temporary, UInt32(temporary.utf8.count))
            throw error
        }
        guard libssh2_sftp_close_handle(handle) == 0,
              libssh2_sftp_rename_ex(channel, temporary, UInt32(temporary.utf8.count),
                                     path, UInt32(path.utf8.count), 0) == 0 else {
            libssh2_sftp_unlink_ex(channel, temporary, UInt32(temporary.utf8.count))
            throw ServerError.connection
        }
    }

    func delete(_ name: String) throws {
        let path = directory + "/" + name
        guard libssh2_sftp_unlink_ex(channel, path, UInt32(path.utf8.count)) == 0 else { throw ServerError.connection }
    }
}
