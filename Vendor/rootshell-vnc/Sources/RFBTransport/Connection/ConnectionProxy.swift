import Foundation
import Network
import NIOCore
import NIOTransportServices
import Security

/// Proxy configuration for a connection, overriding the system proxy settings.
///
/// Every target host, including loopback addresses such as `localhost` and
/// `127.0.0.1`, is sent to the proxy and resolved there. If the proxy fails,
/// so does the connection: it is never made directly instead.
public struct ConnectionProxy: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        /// An HTTP CONNECT proxy. Only HTTP Basic authentication is supported;
        /// proxies requiring Digest or NTLM fail with ``ConnectionProxyError/signInFailed``.
        case httpConnect
        /// An HTTP CONNECT proxy reached over TLS. The proxy's certificate must
        /// match ``host`` and be trusted by the system (including user-trusted
        /// CAs). TLS terminates at the proxy and does not encrypt traffic beyond it.
        case httpsConnect
        /// A SOCKS proxy, version 5.
        case socks5
    }

    public var kind: Kind
    public var host: String
    public var port: UInt16
    /// Proxy authentication username. Authentication is enabled when non-empty.
    public var username: String?
    public var password: String?
    /// DER certificates to trust instead of the system's when connecting to an
    /// ``Kind/httpsConnect`` proxy. Only for tests.
    var testAnchors: [Data] = []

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

    /// Connects to `host` through this proxy.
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
    /// - Throws: ``ConnectionProxyError`` if dialing or the proxy handshake fails.
    public func connect<Output: Sendable>(
        _ bootstrap: NIOTSConnectionBootstrap,
        toHost host: String,
        port: UInt16,
        timeout: TimeAmount,
        configureParameters: @escaping @Sendable (NWParameters) -> Void = { _ in },
        channelInitializer: @escaping @Sendable (any Channel) -> EventLoopFuture<Output>
    ) async throws -> Output {
        let host = Self.unbracketed(host)
        let usesTLS = kind == .httpsConnect
        let bootstrap = usesTLS ? bootstrap.tlsOptions(tlsOptions()) : bootstrap
        let refusal = ConnectionRefusalHandler { error in
            ConnectionProxyError(waiting: error) != nil || (usesTLS && Self.endsTLS(error))
        }
        let handshake = ProxyHandshakeHandler(
            try handshake(toHost: host, port: port), deadline: .now() + timeout)
        let endpoint = Self.endpoint(host: self.host, port: self.port)

        do {
            let output = try await bootstrap
                .connectTimeout(timeout)
                .configureNWParameters { parameters in
                    configureParameters(parameters)
                    // This is the proxy to go through, not another one the
                    // system is set to use on the way to it.
                    parameters.preferNoProxies = true
                }
                .connect(endpoint: endpoint) { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(refusal)
                        try channel.pipeline.syncOperations.addHandler(handshake)
                    }.flatMap {
                        channelInitializer(channel)
                    }
                }
            try await handshake.waitUntilDone()
            return output
        } catch let error as ConnectionProxyError {
            throw error
        } catch {
            throw ConnectionProxyError(error, waiting: refusal.lastError)
        }
    }

    /// Returns TLS options for the proxy connection. By default, the system
    /// validates the certificate against the proxy host.
    private func tlsOptions() -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        guard !testAnchors.isEmpty else { return options }
        let anchors = testAnchors
        sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, trust, complete in
            let trust = sec_trust_copy_ref(trust).takeRetainedValue()
            let certificates = anchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            SecTrustSetAnchorCertificates(trust, certificates as CFArray)
            complete(SecTrustEvaluateWithError(trust, nil))
        }, .global(qos: .userInitiated))
        return options
    }

    /// Returns `true` if a waiting-state error indicates the peer closed the
    /// connection during the TLS handshake (e.g., a plain HTTP proxy). Without
    /// this, Network.framework would stay in `.waiting` until the network changes.
    private static func endsTLS(_ error: NWError) -> Bool {
        error == .posix(.EPIPE) || error == .posix(.ECONNRESET)
    }

    /// Builds the proxy handshake for `host` and `port`.
    /// Throws ``ConnectionProxyError/invalidRequest`` if the host or credentials
    /// cannot be encoded for the selected proxy protocol.
    private func handshake(toHost host: String, port: UInt16) throws -> any ProxyHandshake {
        let host = try Self.requestHost(for: host)
        switch kind {
        case .httpConnect, .httpsConnect:
            // HTTP Basic auth separates username and password with the first colon.
            guard username?.contains(":") != true else {
                throw ConnectionProxyError.invalidRequest
            }
            return HTTPConnectHandshake(
                host: host, port: port, username: username, password: password)
        case .socks5:
            // SOCKS5 encodes host, username, and password lengths as a single byte (max 255).
            guard [host, username ?? "", password ?? ""].allSatisfy({ $0.utf8.count <= 255 }) else {
                throw ConnectionProxyError.invalidRequest
            }
            return SOCKSHandshake(
                host: host, port: port, username: username, password: password)
        }
    }

    /// Validates and normalizes `host` for a proxy request, returning an IP
    /// address or a Punycode-encoded ASCII hostname free of request delimiters.
    static func requestHost(for host: String) throws -> String {
        guard host.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7f }) else {
            throw ConnectionProxyError.invalidRequest
        }
        if case .name = NWEndpoint.Host(host) {
            var name = host
            if !host.utf8.allSatisfy({ $0 < 0x80 }) {
                // Convert internationalized hostnames to Punycode (`xn--...`).
                // Invalid labels fall back to percent-encoding and are rejected below.
                var components = URLComponents()
                components.host = host
                name = components.encodedHost ?? ""
            }
            // IPv6 addresses with an unknown zone ID parse as `.name` in
            // Network.framework and are rejected here because of `%`.
            guard !name.isEmpty,
                  name.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7f }),
                  !name.contains(where: { ":/?#@[]%\\".contains($0) })
            else { throw ConnectionProxyError.invalidRequest }
            return name
        }
        // Zone IDs identify a local network interface and are not meaningful to the proxy.
        guard !host.contains("%") else { throw ConnectionProxyError.invalidRequest }
        return host
    }

    private static func endpoint(host: String, port: UInt16) -> NWEndpoint {
        .hostPort(
            host: NWEndpoint.Host(unbracketed(host)),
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
        case .httpsConnect: "HTTPS"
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

/// Errors reported when establishing a connection through a ``ConnectionProxy``.
public enum ConnectionProxyError: Error, Sendable, Equatable {
    /// The proxy itself refused the connection, or its name does not exist.
    case proxyUnreachable
    /// The ``ConnectionProxy/Kind/httpsConnect`` proxy's certificate is
    /// untrusted, expired, or does not match ``ConnectionProxy/host``. No
    /// request or credentials were sent.
    case certificateNotTrusted
    /// The proxy wants a sign-in, or did not take the one it was given.
    case signInFailed
    /// The proxy answered that it would not or could not connect to the
    /// computer.
    case computerUnreachable
    /// Nobody answered in time. Whether that was the proxy or the computer
    /// behind it is not known.
    case timedOut
    /// The target host or credentials cannot be sent to the proxy: for example,
    /// an invalid hostname, an IPv6 address with a local zone ID (such as
    /// `fe80::1%en0`), an HTTP Basic username containing `:`, or a SOCKS5 host,
    /// username, or password exceeding 255 UTF-8 bytes.
    case invalidRequest
    /// Any other failure, such as the proxy closing the connection
    /// unexpectedly, reporting an internal error, or sending a malformed reply.
    case failed

    /// Maps a failed connection error to a `ConnectionProxyError`.
    ///
    /// - Parameter waiting: The last thing the connection was said to be
    ///   waiting for. It says more than the error of one that was given up
    ///   because of it, or that ran out of time over it.
    init(_ error: any Error, waiting: NWError?) {
        let ended: NWError? = switch error {
        case let error as NWError: error
        case let error as POSIXError: .posix(error.code)
        default: nil
        }
        for error in [waiting, ended].compactMap({ $0 }) {
            if let known = Self(waiting: error) {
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

    /// Maps a terminal waiting-state error from Network.framework to a
    /// ``ConnectionProxyError``, or returns `nil` if the connection may still succeed.
    ///
    /// Network.framework does not fail a refused connection immediately; it
    /// enters the waiting state until the network changes. Transient waiting
    /// errors return `nil` so only terminal errors abort the attempt.
    init?(waiting error: NWError) {
        switch error {
        case .posix(.ECONNREFUSED), .dns(DNSServiceErrorType(kDNSServiceErr_NoSuchRecord)):
            self = .proxyUnreachable
        case .posix(.ETIMEDOUT):
            self = .timedOut
        case .tls(let status):
            // Network.framework reports most of these as `errSSLBadCert`.
            switch status {
            case errSSLBadCert, errSSLXCertChainInvalid, errSSLUnknownRootCert, errSSLNoRootCert,
                 errSSLCertExpired, errSSLCertNotYetValid, errSSLHostNameMismatch:
                self = .certificateNotTrusted
            default:
                self = .failed
            }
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
        case .certificateNotTrusted, .signInFailed, .computerUnreachable, .invalidRequest, .failed: false
        }
    }
}

extension ConnectionProxyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .proxyUnreachable: "The proxy could not be reached."
        case .certificateNotTrusted: "The proxy's certificate is not trusted, or does not match its address."
        case .signInFailed: "The proxy did not accept the sign-in, or needs one."
        case .computerUnreachable: "The proxy could not connect to the computer."
        case .timedOut: "The connection through the proxy timed out."
        case .invalidRequest: "The proxy cannot be asked to connect to this address with this sign-in."
        case .failed: "The connection through the proxy failed."
        }
    }
}
