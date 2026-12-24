import Darwin
import Foundation

/// A small proxy on 127.0.0.1 that speaks HTTP `CONNECT` and SOCKS5, notes
/// what it is asked for, and stands in for the computer behind it itself.
///
/// Tests should target a non-loopback hostname such as `computer.invalid`,
/// because `localhost` and `127.0.0.1` bypass the proxy.
final class FakeProxyServer: @unchecked Sendable {
    enum Behaviour {
        /// Connects, and then sends these bytes and, where it `echoes`,
        /// whatever is sent to it.
        case connect(greeting: Data, echoes: Bool = true)
        /// Sends these raw bytes immediately after receiving a request or greeting, then stalls.
        case say(Data)
        /// Sends these raw bytes (if non-empty) and closes the connection immediately.
        case sayAndHangUp(Data)
        /// Turns the connection down, with this status or SOCKS reply.
        case refuse(httpStatus: Int = 502, socksReply: UInt8 = 5)
        /// Hangs up once it was asked.
        case hangUp
        /// Takes the connection and never says anything.
        case staySilent
    }

    struct SignIn: Equatable {
        var username: String
        var password: String
    }

    let port: UInt16
    private let behaviour: Behaviour
    private let signIn: SignIn?
    private let pieceLength: Int?
    private let boundAddress: Data
    private let httpAnswer: String
    private let lock = NSLock()
    private var listener: Int32
    private var fronts: [TLSFront] = []
    private var clients: Set<Int32> = []
    private var recordedTargets: [String] = []
    private var recordedSignIns: [SignIn] = []
    private var recordedRequests: [String] = []
    private var recordedConnections = 0

    /// - Parameters:
    ///   - signIn: What has to be signed in with, if anything.
    ///   - pieceLength: Sends what it says in two parts, the first this
    ///     long, with a moment between them.
    ///   - boundAddress: What a SOCKS proxy says it connects from, with the
    ///     byte for its kind.
    ///   - httpAnswer: Raw HTTP response sent when an HTTP CONNECT succeeds.
    init(
        _ behaviour: Behaviour, signIn: SignIn? = nil, pieceLength: Int? = nil,
        boundAddress: Data = Data([1, 0, 0, 0, 0]),
        httpAnswer: String = "HTTP/1.1 200 Connection established\r\n\r\n"
    ) throws {
        self.behaviour = behaviour
        self.signIn = signIn
        self.pieceLength = pieceLength
        self.boundAddress = boundAddress
        self.httpAnswer = httpAnswer
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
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
        Thread.detachNewThread { [weak self] in
            while true {
                let client = Darwin.accept(listener, nil, nil)
                guard client >= 0 else { return }
                guard let self, self.keep(client) else {
                    Darwin.close(client)
                    return
                }
                Thread.detachNewThread { [weak self] in
                    self?.serve(client)
                    self?.finish(client)
                }
            }
        }
    }

    deinit { close() }

    /// What it was asked to connect to, as it was written: `name:port`.
    var targets: [String] { lock.withLock { recordedTargets } }
    /// Raw HTTP requests received by the fake proxy.
    var requests: [String] { lock.withLock { recordedRequests } }
    var signIns: [SignIn] { lock.withLock { recordedSignIns } }
    var connections: Int { lock.withLock { recordedConnections } }

    /// Returns a local port that terminates TLS and forwards to ``port``.
    func tlsPort(certificate: TLSFront.Certificate = .valid) throws -> UInt16 {
        try lock.withLock {
            // If already closed, return the dead port so connections fail as expected.
            guard listener >= 0 else { return port }
            let front = try TLSFront(toPort: port, certificate: certificate)
            fronts.append(front)
            return front.port
        }
    }

    func close() {
        let fronts = lock.withLock {
            // Shutting down unblocks reader threads, which close their own sockets.
            for client in clients { _ = shutdown(client, SHUT_RDWR) }
            if listener >= 0 { Darwin.close(listener) }
            listener = -1
            defer { self.fronts = [] }
            return self.fronts
        }
        fronts.forEach { $0.close() }
    }

    private func keep(_ client: Int32) -> Bool {
        var on: Int32 = 1
        _ = setsockopt(
            client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(
            client, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        return lock.withLock {
            guard listener >= 0 else { return false }
            recordedConnections += 1
            clients.insert(client)
            return true
        }
    }

    private func finish(_ client: Int32) {
        lock.withLock {
            clients.remove(client)
            Darwin.close(client)
        }
    }

    private func serve(_ client: Int32) {
        if case .staySilent = behaviour {
            while read(1, from: client) != nil {}
            return
        }
        guard let first = read(1, from: client) else { return }
        if case .say(let words) = behaviour {
            send(words, to: client)
            while read(1, from: client) != nil {}
            return
        }
        if case .sayAndHangUp(let words) = behaviour { return send(words, to: client) }
        let isConnected = first[0] == 5 ? serveSOCKS(client) : serveHTTP(client, first: first)
        guard isConnected, case .connect(_, let echoes) = behaviour else { return }
        while let byte = read(1, from: client) {
            if echoes { send(byte, to: client) }
        }
    }

    // MARK: HTTP

    private func serveHTTP(_ client: Int32, first: Data) -> Bool {
        var head = first
        while true {
            while !head.suffix(4).elementsEqual(Data("\r\n\r\n".utf8)) {
                guard let byte = read(1, from: client) else { return false }
                head.append(byte)
            }
            let text = String(decoding: head, as: UTF8.self)
            lock.withLock { recordedRequests.append(text) }
            let lines = text.components(separatedBy: "\r\n")
            head = Data()
            let request = lines[0].split(separator: " ")
            guard request.count == 3, request[0] == "CONNECT" else { return false }
            note(target: String(request[1]))

            let given = lines.first { $0.lowercased().hasPrefix("proxy-authorization: basic ") }
                .flatMap { Data(base64Encoded: String($0.split(separator: " ")[2])) }
                .map { String(decoding: $0, as: UTF8.self).split(separator: ":", maxSplits: 1) }
                .map { SignIn(username: String($0[0]), password: String($0[1])) }
            if let given { note(signIn: given) }
            if let signIn {
                guard given == signIn else {
                    reply(407, headers: ["Proxy-Authenticate: Basic realm=\"test\""], to: client)
                    continue
                }
            }
            switch behaviour {
            case .connect(let greeting, _):
                send(Data(httpAnswer.utf8) + greeting, to: client)
                return true
            case .refuse(let status, _):
                reply(status, to: client)
            case .hangUp, .staySilent, .say, .sayAndHangUp:
                return false
            }
        }
    }

    private func reply(_ status: Int, headers: [String] = [], to client: Int32) {
        let lines = ["HTTP/1.1 \(status) No"] + headers + ["Content-Length: 0", "", ""]
        send(Data(lines.joined(separator: "\r\n").utf8), to: client)
    }

    // MARK: SOCKS

    private func serveSOCKS(_ client: Int32) -> Bool {
        guard let count = read(1, from: client),
              let methods = read(Int(count[0]), from: client) else { return false }
        let method: UInt8 = signIn == nil ? 0 : 2
        guard methods.contains(method) else {
            send(Data([5, 0xff]), to: client)
            return false
        }
        send(Data([5, method]), to: client)
        if let signIn {
            guard read(1, from: client) != nil,
                  let username = readString(from: client),
                  let password = readString(from: client) else { return false }
            let given = SignIn(username: username, password: password)
            note(signIn: given)
            send(Data([1, given == signIn ? 0 : 1]), to: client)
            guard given == signIn else { return false }
        }
        guard let request = read(4, from: client) else { return false }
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
        guard let host, let port = read(2, from: client) else { return false }
        note(target: "\(host):\(Int(port[0]) << 8 | Int(port[1]))")
        let code: UInt8
        var said = Data()
        switch behaviour {
        case .connect(let greeting, _): (code, said) = (0, greeting)
        case .refuse(_, let reply): code = reply
        case .hangUp, .staySilent, .say, .sayAndHangUp: return false
        }
        // Send the SOCKS5 reply and the target's initial greeting in a single write
        // to exercise the coalesced-read case.
        send(Data([5, code, 0]) + boundAddress + Data([0, 0]) + said, to: client)
        return code == 0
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

    private func send(_ data: Data, to client: Int32) {
        let first = data.prefix(pieceLength ?? data.count)
        for part in [first, data.dropFirst(first.count)] where !part.isEmpty {
            _ = part.withUnsafeBytes { Darwin.send(client, $0.baseAddress, $0.count, 0) }
            if part.count < data.count { usleep(3000) }
        }
    }
}
