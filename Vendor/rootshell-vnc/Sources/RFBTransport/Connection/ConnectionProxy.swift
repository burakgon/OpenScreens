import Foundation
import Network

/// Proxy configuration for a connection, overriding the system proxy settings.
///
/// Target hostnames are sent directly to the proxy for remote DNS resolution.
/// Direct failover is disabled: if the proxy fails, the connection fails
/// instead of falling back to a direct connection.
///
/// - Important: Network.framework **always** bypasses the proxy for
///   `localhost`, `127.0.0.1`, and **any of this device's own local IP
///   addresses**, regardless of this configuration.
/// - Note: On macOS 27.3, Network.framework's SOCKS5 client discards the
///   target server's initial bytes (such as a VNC or SSH server's opening
///   banner) if they arrive back-to-back with the SOCKS5 proxy's connection
///   reply, causing the handshake to hang. This reproduces when both are
///   sent immediately and disappears with a 50-microsecond gap. HTTP CONNECT
///   proxies are not affected.
public struct ConnectionProxy: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        /// An HTTP proxy that is asked to `CONNECT`.
        case httpConnect
        /// A SOCKS proxy, version 5.
        case socks5
    }

    public var kind: Kind
    public var host: String
    public var port: UInt16
    /// Proxy authentication username. Authentication is enabled when non-empty.
    public var username: String?
    public var password: String?

    public init(
        kind: Kind,
        host: String,
        port: UInt16,
        username: String? = nil,
        password: String? = nil
    ) {
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    /// Configures `parameters` to route connections through this proxy.
    public func apply(to parameters: NWParameters) {
        let context = NWParameters.PrivacyContext(description: "Connection proxy")
        context.proxyConfigurations = [configuration]
        parameters.setPrivacyContext(context)
    }

    /// Returns the `NWEndpoint` to dial through this proxy to reach `host`.
    ///
    /// Network.framework omits the required brackets around IPv6 addresses in
    /// HTTP `CONNECT` requests (sending `CONNECT 2001:db8::1:5900` instead of
    /// `CONNECT [2001:db8::1]:5900`). Wrapping the address in brackets and
    /// passing it as a hostname string (`NWEndpoint.Host.name`) rather than a
    /// parsed IP address forces Network.framework to send the brackets verbatim.
    /// SOCKS5 encodes IPv6 addresses as raw bytes, so brackets are not added for
    /// SOCKS5.
    public func endpoint(host: String, port: UInt16) -> NWEndpoint {
        let host = Self.unbracketed(host)
        let target: NWEndpoint.Host = kind == .httpConnect && IPv6Address(host) != nil
            ? .name("[\(host)]", nil)
            : NWEndpoint.Host(host)
        return .hostPort(host: target, port: NWEndpoint.Port(rawValue: port) ?? .any)
    }

    private var configuration: ProxyConfiguration {
        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(Self.unbracketed(host)),
            port: NWEndpoint.Port(rawValue: port) ?? .any)
        var configuration = switch kind {
        case .httpConnect: ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .socks5: ProxyConfiguration(socksv5Proxy: endpoint)
        }
        if let username, !username.isEmpty {
            configuration.applyCredential(username: username, password: password ?? "")
        }
        configuration.allowFailover = false
        return configuration
    }

    private static func unbracketed(_ host: String) -> String {
        guard host.first == "[", host.last == "]" else { return host }
        return String(host.dropFirst().dropLast())
    }
}

/// Redacts `username` and `password` from descriptions, logs, and `dump()`.
extension ConnectionProxy: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let name = switch kind {
        case .httpConnect: "HTTP"
        case .socks5: "SOCKS5"
        }
        let signsIn = username?.isEmpty == false
        return "\(name) proxy \(host):\(port)" + (signsIn ? " with a sign-in" : "")
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["kind": kind, "host": host, "port": port])
    }
}

/// Failure reasons for a connection made through a ``ConnectionProxy``,
/// inferred from Network.framework errors.
///
/// Network.framework does not expose the proxy's raw reply, only its own
/// error codes. Observed mappings on macOS 27.3:
///
/// | What happens                                 | HTTP         | SOCKS5                 |
/// |----------------------------------------------|--------------|------------------------|
/// | Nothing listens at the proxy's address       | ECONNREFUSED | ECONNREFUSED           |
/// | The proxy's name does not exist              | NoSuchRecord | NoSuchRecord           |
/// | A sign-in is needed and none was given       | EAUTH        | EINVAL                 |
/// | The sign-in is wrong                         | EAUTH        | EAUTH                  |
/// | Refused, or the computer cannot be reached   | ENOTCONN     | EINVAL                 |
/// | The proxy hangs up without an answer         | EINVAL       | ECONNRESET, or nothing |
/// | The proxy, or what it dials, does not answer | nothing      | nothing                |
public enum ConnectionProxyError: Error, Sendable, Equatable {
    /// The proxy itself refused the connection, or its name does not exist.
    case proxyUnreachable
    /// The proxy wants a sign-in, or did not take the one it was given.
    case signInFailed
    /// The proxy answered that it would not or could not connect to the
    /// computer. An HTTP proxy only: 403 and 502 look the same from here.
    case computerUnreachable
    /// Nobody answered in time. Whether that was the proxy or the computer
    /// behind it is not known.
    case timedOut
    /// Any other failure. With a SOCKS proxy this is also a sign-in that is
    /// needed and was not given, and a computer that cannot be reached:
    /// they cannot be told apart.
    case failed

    /// Maps a terminal connection error to a `ConnectionProxyError`.
    public init(_ error: any Error, through kind: ConnectionProxy.Kind) {
        let networkError: NWError? = switch error {
        case let error as NWError: error
        case let error as POSIXError: .posix(error.code)
        default: nil
        }
        if let networkError, let known = Self(waiting: networkError, through: kind) {
            self = known
        } else if case .dns = networkError {
            // The proxy looks up the computer, so the only name that is
            // looked up here is its own.
            self = .proxyUnreachable
        } else {
            self = .failed
        }
    }

    /// Maps a transient waiting-state error to a `ConnectionProxyError`, or
    /// returns `nil` if the connection may still succeed.
    ///
    /// Network.framework does not fail a connection when a proxy rejects it; it
    /// transitions to `.waiting` for a network change. Because normal connections
    /// can also enter `.waiting` briefly (for example, `ENETDOWN` on an IPv6
    /// address when no IPv6 route exists), only errors known to be final are
    /// mapped here.
    public init?(waiting error: NWError, through kind: ConnectionProxy.Kind) {
        switch error {
        case .posix(.ECONNREFUSED):
            self = .proxyUnreachable
        case .posix(.EAUTH):
            self = .signInFailed
        case .posix(.ENOTCONN) where kind == .httpConnect:
            self = .computerUnreachable
        case .posix(.EINVAL), .posix(.ECONNRESET):
            self = .failed
        case .posix(.ETIMEDOUT):
            self = .timedOut
        case .dns(DNSServiceErrorType(kDNSServiceErr_NoSuchRecord)):
            self = .proxyUnreachable
        default:
            return nil
        }
    }

    /// Whether an immediate retry may succeed. An unreachable proxy may be
    /// behind an on-demand VPN, whereas a proxy that actively rejected the
    /// connection will likely return the same rejection.
    public var isWorthRetrying: Bool {
        switch self {
        case .proxyUnreachable, .timedOut: true
        case .signInFailed, .computerUnreachable, .failed: false
        }
    }
}

extension ConnectionProxyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .proxyUnreachable: "The proxy could not be reached."
        case .signInFailed: "The proxy did not accept the sign-in, or needs one."
        case .computerUnreachable: "The proxy could not connect to the computer."
        case .timedOut: "The connection through the proxy timed out."
        case .failed: "The connection through the proxy failed."
        }
    }
}
