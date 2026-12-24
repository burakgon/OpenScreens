import Darwin
import Foundation

/// A minimal loopback (127.0.0.1) proxy server for tests. It auto-detects HTTP
/// `CONNECT` and SOCKS5, records requested targets and credentials, and relays
/// every target to a fixed local port.
///
/// Tests must connect to a non-loopback hostname such as `computer.invalid`,
/// because `localhost` and `127.0.0.1` bypass the proxy.
public final class ProxyTestServer: @unchecked Sendable {
    public enum Behaviour: Sendable {
        /// Relays traffic to the given port on 127.0.0.1, or rejects the
        /// request if nothing is listening there.
        case relay(toPort: Int)
        /// Rejects every proxy request.
        case refuse
        /// Accepts TCP connections and never sends a response.
        case staySilent
    }

    public struct SignIn: Equatable, Sendable {
        public var username: String
        public var password: String

        public init(username: String, password: String) {
            self.username = username
            self.password = password
        }
    }

    public let port: UInt16
    private let behaviour: Behaviour
    private let signIn: SignIn?
    private let lock = NSLock()
    private var listener: Int32
    private var fronts: [TLSFront] = []
    private var sockets: Set<Int32> = []
    private var recordedTargets: [String] = []
    private var recordedSignIns: [SignIn] = []

    /// - Parameter signIn: Required proxy credentials, or `nil` to allow
    ///   unauthenticated requests.
    public init(_ behaviour: Behaviour, signIn: SignIn? = nil) throws {
        self.behaviour = behaviour
        self.signIn = signIn
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = Self.loopback(port: 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address -> Int32 in
                guard Darwin.bind(listener, address, length) == 0,
                      Darwin.listen(listener, 16) == 0 else { return -1 }
                return getsockname(listener, address, &length)
            }
        }
        guard result == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(listener)
            throw POSIXError(code)
        }
        self.listener = listener
        port = UInt16(bigEndian: address.sin_port)
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
        Thread.detachNewThread { [weak self] in
            while true {
                var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                _ = poll(&waiting, 1, 100)
                guard let self, self.acceptWaiting() else { return }
            }
        }
    }

    /// Accepts a pending client connection, if one is ready.
    ///
    /// Holds `lock` around `accept` to prevent closing and reusing the
    /// listener file descriptor concurrently (which could accept on another
    /// proxy's listener).
    ///
    /// - Returns: `true` if the proxy is still open.
    private func acceptWaiting() -> Bool {
        let (isOpen, client) = lock.withLock {
            listener >= 0 ? (true, Darwin.accept(listener, nil, nil)) : (false, -1)
        }
        guard client >= 0 else { return isOpen }
        // Clear O_NONBLOCK inherited from the listening socket.
        _ = fcntl(client, F_SETFL, 0)
        guard keep(client) else {
            Darwin.close(client)
            return false
        }
        Thread.detachNewThread { [weak self] in
            self?.serve(client)
            self?.finish(client)
        }
        return true
    }

    deinit { close() }

    /// Requested target addresses in `host:port` form.
    public var targets: [String] { lock.withLock { recordedTargets } }
    /// All proxy credentials presented by clients, whether valid or invalid.
    public var signIns: [SignIn] { lock.withLock { recordedSignIns } }

    /// Returns a local port that terminates TLS and forwards to ``port``.
    public func tlsPort(certificate: TLSFront.Certificate = .valid) throws -> UInt16 {
        try lock.withLock {
            // If already closed, return the dead port so connections fail as expected.
            guard listener >= 0 else { return port }
            let front = try TLSFront(toPort: port, certificate: certificate)
            fronts.append(front)
            return front.port
        }
    }

    /// Shuts down active relayed connections and stops accepting new ones.
    public func close() {
        let fronts = lock.withLock {
            // Unblock active readers; their worker threads own closing the FDs.
            for socket in sockets { _ = shutdown(socket, SHUT_RDWR) }
            if listener >= 0 { Darwin.close(listener) }
            listener = -1
            defer { self.fronts = [] }
            return self.fronts
        }
        fronts.forEach { $0.close() }
    }

    private static func loopback(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
        return address
    }

    /// - Returns: `true` if the proxy is still open and took ownership of the
    ///   socket; `false` if the caller must close it.
    private func keep(_ socket: Int32) -> Bool {
        var on: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        _ = setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, size)
        _ = setsockopt(socket, IPPROTO_TCP, TCP_NODELAY, &on, size)
        return lock.withLock {
            guard listener >= 0 else { return false }
            sockets.insert(socket)
            return true
        }
    }

    private func finish(_ socket: Int32) {
        lock.withLock {
            sockets.remove(socket)
            Darwin.close(socket)
        }
    }

    private func serve(_ client: Int32) {
        if case .staySilent = behaviour {
            while read(1, from: client) != nil {}
            return
        }
        guard let first = read(1, from: client),
              let computer = first[0] == 5 ? serveSOCKS(client) : serveHTTP(client, first: first)
        else { return }
        let answered = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            Self.carry(from: computer, to: client)
            answered.signal()
        }
        Self.carry(from: client, to: computer)
        answered.wait()
        finish(computer)
    }

    /// Connects to the local target port configured by `.relay(toPort:)`.
    private func dial() -> Int32? {
        guard case .relay(let port) = behaviour, let port = UInt16(exactly: port) else { return nil }
        let computer = socket(AF_INET, SOCK_STREAM, 0)
        var address = Self.loopback(port: port)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                Darwin.connect(computer, address, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0, keep(computer) else {
            Darwin.close(computer)
            return nil
        }
        return computer
    }

    /// Copies bytes from `source` to `sink` until EOF or error.
    private static func carry(from source: Int32, to sink: Int32) {
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.recv(source, &bytes, bytes.count, 0)
            guard count > 0, send(bytes[..<count], to: sink) else { break }
        }
        _ = shutdown(sink, SHUT_WR)
        // Also shut down reading from `source` so the peer is not left blocked
        // if `sink` closed first.
        _ = shutdown(source, SHUT_RD)
    }

    // MARK: HTTP

    /// - Returns: The connection to the computer, if one was made.
    private func serveHTTP(_ client: Int32, first: Data) -> Int32? {
        var head = first
        while true {
            while !head.suffix(4).elementsEqual(Data("\r\n\r\n".utf8)) {
                guard let byte = read(1, from: client) else { return nil }
                head.append(byte)
            }
            let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
            head = Data()
            let request = lines[0].split(separator: " ")
            guard request.count == 3, request[0] == "CONNECT" else { return nil }
            note(target: String(request[1]))

            if let signIn {
                let given = lines.first { $0.lowercased().hasPrefix("proxy-authorization: basic ") }
                    .flatMap { Data(base64Encoded: String($0.split(separator: " ")[2])) }
                    .map { String(decoding: $0, as: UTF8.self) }
                    .flatMap { text in
                        text.firstIndex(of: ":").map {
                            SignIn(username: String(text[..<$0]), password: String(text[text.index(after: $0)...]))
                        }
                    }
                if let given { note(signIn: given) }
                guard given == signIn else {
                    reply(407, headers: ["Proxy-Authenticate: Basic realm=\"test\""], to: client)
                    continue
                }
            }
            if let computer = dial() {
                Self.send(Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8), to: client)
                return computer
            }
            reply(502, to: client)
        }
    }

    private func reply(_ status: Int, headers: [String] = [], to client: Int32) {
        let lines = ["HTTP/1.1 \(status) No"] + headers + ["Content-Length: 0", "", ""]
        Self.send(Data(lines.joined(separator: "\r\n").utf8), to: client)
    }

    // MARK: SOCKS

    /// - Returns: The connection to the computer, if one was made.
    private func serveSOCKS(_ client: Int32) -> Int32? {
        guard let count = read(1, from: client),
              let methods = read(Int(count[0]), from: client) else { return nil }
        let method: UInt8 = signIn == nil ? 0 : 2
        guard methods.contains(method) else {
            Self.send(Data([5, 0xff]), to: client)
            return nil
        }
        Self.send(Data([5, method]), to: client)
        if let signIn {
            guard read(1, from: client) != nil,
                  let username = readString(from: client),
                  let password = readString(from: client) else { return nil }
            let given = SignIn(username: username, password: password)
            note(signIn: given)
            Self.send(Data([1, given == signIn ? 0 : 1]), to: client)
            guard given == signIn else { return nil }
        }
        guard let request = read(4, from: client) else { return nil }
        let host: String?
        switch request[3] {
        case 1:
            host = read(4, from: client).map { $0.map(String.init).joined(separator: ".") }
        case 3:
            host = readString(from: client)
        default:
            host = read(16, from: client).map { address in
                "ipv6:" + address.map { String(format: "%02x", $0) }.joined()
            }
        }
        guard let host, let port = read(2, from: client) else { return nil }
        note(target: "\(host):\(Int(port[0]) << 8 | Int(port[1]))")
        let computer = dial()
        Self.send(Data([5, computer == nil ? 5 : 0, 0, 1, 0, 0, 0, 0, 0, 0]), to: client)
        return computer
    }

    private func readString(from client: Int32) -> String? {
        guard let count = read(1, from: client) else { return nil }
        return read(Int(count[0]), from: client).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: Bytes

    private func note(target: String) { lock.withLock { recordedTargets.append(target) } }
    private func note(signIn: SignIn) { lock.withLock { recordedSignIns.append(signIn) } }

    private func read(_ count: Int, from client: Int32) -> Data? {
        guard count > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: count)
        guard Darwin.recv(client, &bytes, count, MSG_WAITALL) == count else { return nil }
        return Data(bytes)
    }

    /// - Returns: `true` if all bytes were written.
    @discardableResult
    private static func send(_ data: some ContiguousBytes, to sink: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.send(sink, bytes.baseAddress! + sent, bytes.count - sent, 0)
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }
}
