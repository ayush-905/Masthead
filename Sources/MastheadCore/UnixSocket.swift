import Darwin
import Foundation

public struct SocketError: Error, CustomStringConvertible {
    public let message: String
    public let code: Int32

    init(_ message: String, code: Int32 = errno) {
        self.message = message
        self.code = code
    }

    public var description: String { "\(message): \(String(cString: strerror(code))) (\(code))" }
}

/// Thin wrappers over POSIX Unix-domain sockets. Lines are JSON objects ending in "\n".
public enum UnixSocket {
    /// Largest line either side accepts. A Write tool request carries the whole file, so this is generous.
    public static let maxLineBytes = 16 * 1024 * 1024

    public static func connect(path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("socket") }
        disableSigpipe(fd)
        var address = try makeAddress(path: path)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let error = SocketError("connect \(path)")
            Darwin.close(fd)
            throw error
        }
        return fd
    }

    /// Binds a listening socket that only this user can open: the folder is 0700 and the socket 0600.
    /// Refuses if another process is already listening on the path.
    public static func listen(path: String) throws -> Int32 {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(folder, 0o700)

        if FileManager.default.fileExists(atPath: path) {
            if let existing = try? connect(path: path) {
                Darwin.close(existing)
                throw SocketError("another Masthead is already running on \(path)", code: EADDRINUSE)
            }
            unlink(path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("socket") }
        disableSigpipe(fd)
        var address = try makeAddress(path: path)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let error = SocketError("bind \(path)")
            Darwin.close(fd)
            throw error
        }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            let error = SocketError("listen")
            Darwin.close(fd)
            throw error
        }
        return fd
    }

    public static func writeLine(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw SocketError("write")
                }
                offset += written
            }
        }
    }

    /// Reads up to the first newline. Returns nil if the other side closed first or the time ran out.
    /// `timeoutMs` below zero waits forever.
    public static func readLine(_ fd: Int32, timeoutMs: Int) throws -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let deadline = timeoutMs < 0 ? nil : Date().addingTimeInterval(Double(timeoutMs) / 1000)

        while true {
            var waitMs: Int32 = -1
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { return nil }
                waitMs = Int32(min(remaining * 1000, Double(Int32.max)))
            }
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pollFD, 1, waitMs)
            if ready < 0 {
                if errno == EINTR { continue }
                throw SocketError("poll")
            }
            if ready == 0 { return nil }

            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                throw SocketError("read")
            }
            if count == 0 { return nil }
            buffer.append(contentsOf: chunk[0..<count])
            if let newline = buffer.firstIndex(of: 0x0A) {
                return buffer.subdata(in: buffer.startIndex..<newline)
            }
            if buffer.count > maxLineBytes {
                throw SocketError("line longer than \(maxLineBytes) bytes", code: EMSGSIZE)
            }
        }
    }

    /// The user id of the process on the other end, so the app can refuse anyone but its own user.
    public static func peerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    private static func disableSigpipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func makeAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else {
            throw SocketError("socket path is \(bytes.count) bytes, the limit is \(capacity - 1)", code: ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }
}
