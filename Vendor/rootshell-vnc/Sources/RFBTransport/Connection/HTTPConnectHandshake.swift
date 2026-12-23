import Foundation
import Network
import NIOCore

/// Implements the HTTP `CONNECT` tunnel handshake (RFC 9110).
struct HTTPConnectHandshake: ProxyHandshake {
    private enum State {
        case statusLine
        /// Reading response headers after a status line; header values are ignored.
        case headers(isInterim: Bool)
    }

    /// Maximum number of response bytes accepted before aborting an unterminated
    /// handshake.
    static let maximumLength = 64 * 1024

    let greeting: ByteBuffer
    private var state = State.statusLine
    private var length = 0

    /// - Parameters:
    ///   - host: A validated IP address or ASCII hostname without HTTP delimiters.
    ///   - username: Optional Basic auth username (must not contain `:`).
    init(host: String, port: UInt16, username: String?, password: String?) {
        let isIPv6 = if case .ipv6 = NWEndpoint.Host(host) { true } else { false }
        let target = isIPv6 ? "[\(host)]:\(port)" : "\(host):\(port)"
        var lines = ["CONNECT \(target) HTTP/1.1", "Host: \(target)"]
        if let username, !username.isEmpty {
            // Send Basic credentials preemptively so the handshake completes in a
            // single request/response round trip.
            let signIn = Data("\(username):\(password ?? "")".utf8).base64EncodedString()
            lines.append("Proxy-Authorization: Basic \(signIn)")
        }
        greeting = ByteBuffer(string: (lines + ["", ""]).joined(separator: "\r\n"))
    }

    mutating func receive(
        _ buffer: inout ByteBuffer
    ) throws(ConnectionProxyError) -> ProxyHandshakeStep {
        while true {
            if case .statusLine = state { try Self.checkBeginning(of: buffer) }
            guard let line = Self.readLine(from: &buffer) else {
                guard length + buffer.readableBytes <= Self.maximumLength else { throw .failed }
                return .wait
            }
            length += line.count + 2
            guard length <= Self.maximumLength else { throw .failed }

            switch state {
            case .statusLine:
                let status = try Self.status(in: line)
                switch status {
                case 101:
                    // 101 Switching Protocols was not requested.
                    throw .failed
                case 100..<200:
                    state = .headers(isInterim: true)
                case 200..<300:
                    state = .headers(isInterim: false)
                default:
                    throw Self.error(for: status)
                }
            case .headers(let isInterim):
                guard line.isEmpty else { continue }
                // Per RFC 9110, a 2xx response to CONNECT has no message body;
                // any remaining bytes belong to the tunneled connection.
                guard isInterim else { return .done }
                state = .statusLine
            }
        }
    }

    /// Fails fast if the peer is not speaking HTTP/1.x, avoiding waiting
    /// indefinitely for a newline from a non-HTTP server.
    private static func checkBeginning(
        of buffer: ByteBuffer
    ) throws(ConnectionProxyError) {
        let expected = Data("HTTP/1.".utf8)
        let beginning = buffer.readableBytesView.prefix(expected.count)
        guard expected.starts(with: beginning) else { throw .failed }
    }

    /// Reads the next complete line from `buffer`, stripping the trailing `\n` or `\r\n`.
    private static func readLine(from buffer: inout ByteBuffer) -> [UInt8]? {
        let view = buffer.readableBytesView
        guard let end = view.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
        var line = buffer.readBytes(length: end - view.startIndex + 1) ?? []
        line.removeLast()
        if line.last == UInt8(ascii: "\r") { line.removeLast() }
        return line
    }

    /// Parses the 3-digit HTTP status code from a status line (e.g. `HTTP/1.1 200 OK`).
    private static func status(in line: [UInt8]) throws(ConnectionProxyError) -> Int {
        let parts = line.split(
            separator: UInt8(ascii: " "), maxSplits: 2, omittingEmptySubsequences: false)
        let versions = ["HTTP/1.0", "HTTP/1.1"]
        guard parts.count >= 2,
              versions.contains(String(decoding: parts[0], as: UTF8.self)),
              parts[1].count == 3,
              parts[1].allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
              let status = Int(String(decoding: parts[1], as: UTF8.self)),
              status >= 100
        else { throw .failed }
        return status
    }

    private static func error(for status: Int) -> ConnectionProxyError {
        switch status {
        case 407: .signInFailed
        // Proxy does not support CONNECT or HTTP/1.1.
        case 501, 505: .failed
        // Target forbidden, not found, or unreachable (some proxies return 500
        // when the upstream host cannot be reached).
        case 403, 404, 500..<600: .computerUnreachable
        default: .failed
        }
    }
}
