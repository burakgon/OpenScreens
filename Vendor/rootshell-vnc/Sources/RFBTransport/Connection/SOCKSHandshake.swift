import Foundation
import Network
import NIOCore

/// What is said to a SOCKS5 proxy (RFC 1928) before it lets the bytes of a
/// connection through, with its sign-in by name and password (RFC 1929).
struct SOCKSHandshake: ProxyHandshake {
    private enum State {
        case choosingMethod
        case signingIn
        case connecting
    }

    private static let version: UInt8 = 5
    private static let noSignIn: UInt8 = 0
    private static let passwordSignIn: UInt8 = 2

    private let host: String
    private let port: UInt16
    private let signIn: (username: String, password: String)?
    private var state = State.choosingMethod

    /// `host`, `username`, and `password` must each be at most 255 UTF-8 bytes.
    init(host: String, port: UInt16, username: String?, password: String?) {
        self.host = host
        self.port = port
        signIn = username.flatMap { $0.isEmpty ? nil : ($0, password ?? "") }
    }

    /// The initial SOCKS5 greeting advertising supported authentication methods.
    var greeting: ByteBuffer {
        let methods = signIn == nil ? [Self.noSignIn] : [Self.noSignIn, Self.passwordSignIn]
        return ByteBuffer(bytes: [Self.version, UInt8(methods.count)] + methods)
    }

    mutating func receive(
        _ buffer: inout ByteBuffer
    ) throws(ConnectionProxyError) -> ProxyHandshakeStep {
        let start = buffer.readerIndex
        switch state {
        case .choosingMethod:
            guard let version: UInt8 = buffer.getInteger(at: start) else { return .wait }
            guard version == Self.version else { throw .failed }
            guard let answer = buffer.readBytes(length: 2) else { return .wait }
            switch answer[1] {
            case Self.noSignIn:
                state = .connecting
                return .send(request)
            case Self.passwordSignIn:
                guard let signIn else { throw .signInFailed }
                state = .signingIn
                var message = ByteBuffer(bytes: [1])
                Self.write(signIn.username, to: &message)
                Self.write(signIn.password, to: &message)
                return .send(message)
            case 0xff:
                // No acceptable authentication method: the proxy requires credentials
                // or an unsupported auth method.
                throw .signInFailed
            default:
                throw .failed
            }

        case .signingIn:
            // RFC 1929 specifies version 1, but some proxies echo 5; only the
            // status byte matters.
            guard let answer = buffer.readBytes(length: 2) else { return .wait }
            guard answer[1] == 0 else { throw .signInFailed }
            state = .connecting
            return .send(request)

        case .connecting:
            guard let version: UInt8 = buffer.getInteger(at: start) else { return .wait }
            guard version == Self.version else { throw .failed }
            guard let result: UInt8 = buffer.getInteger(at: start + 1) else { return .wait }
            // Some proxies omit the bound address/port on error replies.
            guard result == 0 else { throw Self.error(for: result) }
            guard let kind: UInt8 = buffer.getInteger(at: start + 3) else { return .wait }
            let addressLength: Int
            switch kind {
            case 1: addressLength = 4
            case 4: addressLength = 16
            case 3:
                guard let length: UInt8 = buffer.getInteger(at: start + 4) else { return .wait }
                addressLength = 1 + Int(length)
            default: throw .failed
            }
            // Discard BND.ADDR and BND.PORT; they are not needed.
            guard buffer.readSlice(length: 4 + addressLength + 2) != nil else { return .wait }
            return .done
        }
    }

    private var request: ByteBuffer {
        var message = ByteBuffer(bytes: [Self.version, 1, 0])
        switch NWEndpoint.Host(host) {
        case .ipv4(let address):
            message.writeInteger(UInt8(1))
            message.writeBytes(address.rawValue)
        case .ipv6(let address):
            message.writeInteger(UInt8(4))
            message.writeBytes(address.rawValue)
        default:
            // Let the proxy resolve the hostname.
            message.writeInteger(UInt8(3))
            Self.write(host, to: &message)
        }
        message.writeInteger(port)
        return message
    }

    private static func write(_ text: String, to message: inout ByteBuffer) {
        message.writeInteger(UInt8(text.utf8.count))
        message.writeString(text)
    }

    private static func error(for result: UInt8) -> ConnectionProxyError {
        switch result {
        // 2: not allowed by ruleset, 3: network unreachable, 4: host unreachable,
        // 5: connection refused, 6: TTL expired.
        case 2, 3, 4, 5, 6: .computerUnreachable
        // 1: general SOCKS server failure, 7: command not supported,
        // 8: address type not supported.
        default: .failed
        }
    }
}
