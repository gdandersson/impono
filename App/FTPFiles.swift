import Darwin
import Foundation

/// A bounded TCP connection for the FTP control/data channels and libssh2.
final class ServerSocket {
    let fd: Int32
    private var peer: Data

    init(_ profile: ServerProfile) throws {
        guard profile.endpointValid else { throw ServerError.invalid }
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        hints.ai_flags = AI_NUMERICSERV
        var addresses: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(profile.host, profile.port, &hints, &addresses) == 0,
              let first = addresses else { throw ServerError.connection }
        defer { freeaddrinfo(first) }
        var current = addresses
        while let entry = current?.pointee {
            try Task.checkCancellation()
            if let socket = Self.open(entry.ai_addr, entry.ai_addrlen) {
                fd = socket
                peer = Data(bytes: entry.ai_addr, count: Int(entry.ai_addrlen))
                return
            }
            current = entry.ai_next
        }
        throw ServerError.connection
    }

    // Always use the control peer, ignoring addresses supplied by PASV.
    init(peer control: ServerSocket, port: UInt16) throws {
        var address = control.peer
        guard port > 0 else { throw ServerError.connection }
        // Both sockaddr_in and sockaddr_in6 store the network-order port at offset 2.
        address[2] = UInt8(port >> 8)
        address[3] = UInt8(port & 255)
        guard let socket = address.withUnsafeBytes({ bytes in
            Self.open(bytes.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(bytes.count))
        }) else { throw ServerError.connection }
        peer = address
        fd = socket
    }

    private static func open(_ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32? {
        let fd = socket(Int32(address.pointee.sa_family), SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var ready = false
        defer { if !ready { close(fd) } }
        var yes: Int32 = 1
        var timeout = timeval(tv_sec: 15, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        if Darwin.connect(fd, address, length) != 0 {
            var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var error: Int32 = 0
            var count: socklen_t = 4
            guard errno == EINPROGRESS, poll(&event, 1, 10000) > 0,
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &count) == 0, error == 0 else { return nil }
        }
        guard fcntl(fd, F_SETFL, 0) == 0 else { return nil }
        ready = true
        return fd
    }

    deinit { close(fd) }

    func send(_ bytes: Data) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let n = Darwin.send(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, 0)
                guard n > 0 else { throw ServerError.connection }
                offset += n
            }
        }
    }

    func receive(limit: Int) throws -> Data {
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 65536)
        while true {
            try Task.checkCancellation()
            let n = recv(fd, &bytes, bytes.count, 0)
            if n == 0 { return data }
            guard n > 0, data.count + n <= limit else { throw ServerError.connection }
            data.append(bytes, count: n)
        }
    }
}

final class FTPFiles: ServerFiles {
    private let control: ServerSocket
    private var pending = Data()

    init(_ profile: ServerProfile, target: ServerDirectory) throws {
        control = try ServerSocket(profile)
        _ = try command(nil, [220])
        if try command("USER " + profile.username, [230,331]).hasPrefix("331") {
            _ = try command("PASS " + profile.password, [230])
        }
        _ = try command("TYPE I", [200])
        _ = try command("CWD " + profile.path, [250])
        if target == .parent { return }
        if target == .createHistory {
            do { _ = try command("MKD Impono History", [250,257]) }
            catch ServerError.connection { throw ServerError.createHistory }
        }
        do { _ = try command("CWD Impono History", [250]) }
        catch ServerError.connection { throw ServerError.historyDirectory }
    }

    private func command(_ text: String?, _ codes: [Int]) throws -> String {
        if let text { try control.send(Data((text + "\r\n").utf8)) }
        var multiline: String?
        for _ in 0..<128 {
            while !pending.contains(10) {
                try Task.checkCancellation()
                var bytes = [UInt8](repeating: 0, count: 4096)
                let n = recv(control.fd, &bytes, bytes.count, 0)
                guard n > 0, pending.count < 65536 else { throw ServerError.connection }
                pending.append(bytes, count: n)
            }
            let end = pending.firstIndex(of: 10)!
            let line = String(decoding: pending[..<end], as: UTF8.self)
            pending.removeSubrange(...end)
            if let multiline, !line.hasPrefix(multiline) { continue }
            guard let code = Int(line.prefix(3)), codes.contains(code) else { throw ServerError.connection }
            if line.dropFirst(3).first != "-" { return line }
            multiline = "\(code) "
        }
        throw ServerError.connection
    }

    private func transfer(_ request: String, _ operation: (ServerSocket) throws -> Void) throws {
        let response = try command("EPSV", [229,500,501,502,504,522])
        let port: UInt16
        if response.hasPrefix("229") {
            guard let start = response.firstIndex(of: "("),
                  let end = response[start...].firstIndex(of: ")"),
                  let value = UInt16(response[start..<end].dropFirst(4).dropLast()) else { throw ServerError.connection }
            port = value
        } else {
            let line = try command("PASV", [227])
            let numbers = line.split(whereSeparator: { !$0.isNumber }).suffix(6).compactMap { UInt8($0) }
            guard numbers.count == 6 else { throw ServerError.connection }
            port = UInt16(numbers[4]) * 256 + UInt16(numbers[5])
        }
        let data = try ServerSocket(peer: control, port: port)
        _ = try command(request, [125,150])
        try operation(data)
        shutdown(data.fd, SHUT_RDWR)
        _ = try command(nil, [226,250])
    }

    func list() throws -> Set<String> {
        var bytes = Data()
        try transfer("NLST") { bytes = try $0.receive(limit: 16 * 1024 * 1024) }
        return Set(String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap {
            $0.split(separator: "/").last.map(String.init)
        })
    }

    func read(_ name: String, limit: Int) throws -> Data {
        var bytes = Data()
        try transfer("RETR " + name) { bytes = try $0.receive(limit: limit) }
        return bytes
    }

    func publish(_ name: String, data: Data) throws {
        let temp = UUID().uuidString + ".tmp"
        try transfer("STOR " + temp) { try $0.send(data) }
        _ = try command("RNFR " + temp, [350])
        _ = try command("RNTO " + name, [250])
    }

    func delete(_ name: String) throws { _ = try command("DELE " + name, [250]) }
}
