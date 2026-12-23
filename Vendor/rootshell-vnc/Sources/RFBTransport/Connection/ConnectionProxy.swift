import Foundation
import Network
import NIOCore
import NIOTransportServices

/// Proxy configuration for a connection, overriding the system proxy settings.
///
/// Target hostnames are sent directly to the proxy for remote DNS resolution.
/// Direct failover is disabled: if the proxy fails, the connection fails
/// instead of falling back to a direct connection.
///
/// `localhost`, subdomains of `.localhost`, and loopback IP addresses always
/// bypass the proxy and connect directly, since they refer to this device
/// rather than the proxy's host.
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

    /// Connects to `host` through this proxy, or directly if `host` refers to
    /// this device.
    ///
    /// Handlers added by `channelInitializer` do not need to be proxy-aware:
    /// they receive `channelActive` only after the proxy has connected to the
    /// target, and the first inbound bytes they read are from the target. If
    /// the connection fails, the handlers are removed without seeing
    /// `channelActive`.
    ///
    /// - Parameters:
    ///   - bootstrap: The NIO bootstrap used to dial. Its `connectTimeout`,
    ///     `channelInitializer`, and `configureNWParameters` are overridden.
    ///   - timeout: Total timeout covering both dialing and the proxy handshake.
    /// - Returns: The result of `channelInitializer` once the connection is ready.
    /// - Throws: ``ConnectionProxyError`` for proxied connections, or the
    ///   underlying error for direct connections (failing immediately with
    ///   `NWError.posix(.ECONNREFUSED)` on refusal).
    public func connect<Output: Sendable>(
        _ bootstrap: NIOTSConnectionBootstrap,
        toHost host: String,
        port: UInt16,
        timeout: TimeAmount,
        configureParameters: @escaping @Sendable (NWParameters) -> Void = { _ in },
        channelInitializer: @escaping @Sendable (any Channel) -> EventLoopFuture<Output>
    ) async throws -> Output {
        let host = Self.unbracketed(host)
        let isDirect = Self.isThisDevice(host)
        if !isDirect { try check(host) }
        let kind = kind
        let refusal = ConnectionRefusalHandler { error in
            isDirect
                ? error == .posix(.ECONNREFUSED)
                : ConnectionProxyError(waiting: error, through: kind) != nil
        }
        let handshake: SOCKSHandshakeHandler? = !isDirect && kind == .socks5
            ? SOCKSHandshakeHandler(
                SOCKSHandshake(
                    host: host, port: port, username: username, password: password),
                deadline: .now() + timeout)
            : nil

        let endpoint: NWEndpoint
        if isDirect {
            endpoint = .hostPort(
                host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
        } else {
            endpoint = switch kind {
            case .httpConnect: Self.connectEndpoint(host: host, port: port)
            case .socks5: self.endpoint
            }
        }

        do {
            let output = try await bootstrap
                .connectTimeout(timeout)
                .configureNWParameters { parameters in
                    configureParameters(parameters)
                    guard !isDirect else { return }
                    switch kind {
                    case .httpConnect:
                        apply(to: parameters)
                    case .socks5:
                        // Connect directly to the SOCKS5 proxy without routing through any
                        // system-configured proxy.
                        parameters.preferNoProxies = true
                    }
                }
                .connect(endpoint: endpoint) { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(refusal)
                        if let handshake {
                            try channel.pipeline.syncOperations.addHandler(handshake)
                        }
                    }.flatMap {
                        channelInitializer(channel)
                    }
                }
            try await handshake?.waitUntilDone()
            return output
        } catch let error as ConnectionProxyError {
            throw error
        } catch {
            if isDirect { throw refusal.wasRefused ? NWError.posix(.ECONNREFUSED) : error }
            throw ConnectionProxyError(error, waiting: refusal.lastError, through: kind)
        }
    }

    /// Returns `true` if `host` refers to this device and should bypass the proxy.
    static func isThisDevice(_ host: String) -> Bool {
        let host = unbracketed(host)
        switch NWEndpoint.Host(host) {
        case .ipv4(let address):
            return address.rawValue.first == 127
        case .ipv6(let address):
            return address.isLoopback || address.asIPv4?.rawValue.first == 127
        default:
            var name = host.lowercased()
            if name.hasSuffix(".") { name.removeLast() }
            return name == "localhost" || name.hasSuffix(".localhost")
        }
    }

    /// Validates the target host and credentials before dialing the proxy.
    private func check(_ host: String) throws {
        // IPv6 zone IDs identify a local network interface and are meaningless to a proxy.
        if let zone = host.firstIndex(of: "%"), IPv6Address(String(host[..<zone])) != nil {
            throw ConnectionProxyError.invalidRequest
        }
        guard !host.isEmpty else { throw ConnectionProxyError.invalidRequest }
        // SOCKS5 length-prefixes hostnames, usernames, and passwords with a single byte.
        if kind == .socks5,
           [host, username ?? "", password ?? ""].contains(where: { $0.utf8.count > 255 }) {
            throw ConnectionProxyError.invalidRequest
        }
    }

    /// Configures `parameters` to route connections through this HTTP CONNECT proxy.
    ///
    /// Network.framework handles HTTP CONNECT proxies reliably. It is not used
    /// for SOCKS5 because on macOS 27.3 it drops the target server's initial
    /// bytes when they arrive in the same read as the SOCKS5 reply.
    func apply(to parameters: NWParameters) {
        var configuration = ProxyConfiguration(httpCONNECTProxy: endpoint)
        if let username, !username.isEmpty {
            configuration.applyCredential(username: username, password: password ?? "")
        }
        configuration.allowFailover = false
        let context = NWParameters.PrivacyContext(description: "Connection proxy")
        context.proxyConfigurations = [configuration]
        parameters.setPrivacyContext(context)
    }

    /// Returns the target `NWEndpoint` to dial through an HTTP CONNECT proxy.
    ///
    /// Network.framework omits brackets around IPv6 addresses in `CONNECT`
    /// requests (sending `CONNECT 2001:db8::1:5900`). Passing a bracketed
    /// hostname string (`NWEndpoint.Host.name`) forces it to emit
    /// `CONNECT [2001:db8::1]:5900` verbatim.
    private static func connectEndpoint(host: String, port: UInt16) -> NWEndpoint {
        .hostPort(
            host: IPv6Address(host) != nil ? .name("[\(host)]", nil) : NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .any)
    }

    /// The proxy itself.
    private var endpoint: NWEndpoint {
        .hostPort(
            host: NWEndpoint.Host(Self.unbracketed(host)),
            port: NWEndpoint.Port(rawValue: port) ?? .any)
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
/// SOCKS5 errors are parsed directly from the proxy's reply. For HTTP
/// CONNECT proxies, Network.framework only surfaces its own error codes;
/// observed mappings on macOS 27.3:
///
/// | What happens                               | Error        |
/// |--------------------------------------------|--------------|
/// | Nothing listens at the proxy's address     | ECONNREFUSED |
/// | The proxy's name does not exist            | NoSuchRecord |
/// | A sign-in is needed, or is wrong           | EAUTH        |
/// | Refused, or the computer cannot be reached | ENOTCONN     |
/// | The proxy hangs up without an answer       | EINVAL       |
/// | The proxy does not answer                  | nothing      |
public enum ConnectionProxyError: Error, Sendable, Equatable {
    /// The proxy itself refused the connection, or its name does not exist.
    case proxyUnreachable
    /// The proxy wants a sign-in, or did not take the one it was given.
    case signInFailed
    /// The proxy answered that it would not or could not connect to the
    /// computer.
    case computerUnreachable
    /// Nobody answered in time. Whether that was the proxy or the computer
    /// behind it is not known.
    case timedOut
    /// The request cannot be sent to the proxy: a username, password, or
    /// hostname exceeds the 255-byte SOCKS5 limit, or the target is an IPv6
    /// address with a local zone ID (such as `fe80::1%en0`).
    case invalidRequest
    /// Any other failure, such as the proxy closing the connection
    /// unexpectedly, reporting an internal error, or sending a malformed reply.
    case failed

    /// Maps a failed connection error to a `ConnectionProxyError`.
    ///
    /// - Parameter waiting: The last `WaitingForConnectivity` error observed
    ///   before the connection was aborted or timed out, which is often more
    ///   specific than the final cancellation or timeout error.
    init(_ error: any Error, waiting: NWError?, through kind: ConnectionProxy.Kind) {
        let ended: NWError? = switch error {
        case let error as NWError: error
        case let error as POSIXError: .posix(error.code)
        default: nil
        }
        for error in [waiting, ended].compactMap({ $0 }) {
            if let known = Self(waiting: error, through: kind) {
                self = known
                return
            }
            // The proxy looks up the computer, so the only name that is
            // looked up here is its own.
            if case .dns = error {
                self = .proxyUnreachable
                return
            }
        }
        if case ChannelError.connectTimeout = error {
            self = .timedOut
        } else {
            self = .failed
        }
    }

    /// Maps a transient waiting-state error to a `ConnectionProxyError`, or
    /// returns `nil` if the connection may still succeed.
    ///
    /// Network.framework does not fail a connection when a proxy rejects it;
    /// instead it transitions to `.waiting` for a network change. Because
    /// healthy connections can also enter `.waiting` briefly (for example,
    /// `ENETDOWN` on an IPv6 address when no IPv6 route exists), only errors
    /// known to be terminal are mapped here.
    init?(waiting error: NWError, through kind: ConnectionProxy.Kind) {
        switch error {
        case .posix(.ECONNREFUSED):
            self = .proxyUnreachable
        case .posix(.EAUTH) where kind == .httpConnect:
            self = .signInFailed
        case .posix(.ENOTCONN) where kind == .httpConnect:
            self = .computerUnreachable
        case .posix(.EINVAL) where kind == .httpConnect:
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
        case .signInFailed, .computerUnreachable, .invalidRequest, .failed: false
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
        case .invalidRequest: "The proxy cannot be asked to connect to this address with this sign-in."
        case .failed: "The connection through the proxy failed."
        }
    }
}
