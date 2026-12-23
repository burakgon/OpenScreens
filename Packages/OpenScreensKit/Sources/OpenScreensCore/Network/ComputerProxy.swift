import Foundation
import RFBTransport

// Resolves a computer's proxy settings into a `ConnectionProxy` and formats
// user-facing proxy errors. Shared by screen sharing, SSH, and file transfer.

/// An error raised before connecting when a computer's proxy settings cannot
/// be used.
public enum ProxySettingsError: Error, Equatable, Sendable {
    /// The proxy host is missing or the port is out of range.
    case invalidAddress
    /// The proxy kind is only supported by a newer version of OpenScreens.
    case unsupportedKind
    /// Reading the saved proxy password from the keychain failed. The
    /// associated string describes the keychain error.
    case passwordUnreadable(String)
}

extension ProxySettingsError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            String(localized: "The proxy for this computer needs an address and a valid port.")
        case .unsupportedKind:
            String(localized: "This version of OpenScreens does not support the kind of proxy set for this computer.")
        case .passwordUnreadable(let reason):
            String(localized: "The saved proxy password could not be read from the keychain. \(reason)")
        }
    }
}

extension Computer {
    /// Returns the proxy configured for this computer, or `nil` if proxying is
    /// disabled.
    ///
    /// - Throws: ``ProxySettingsError`` if a proxy is configured but cannot be
    ///   used. Returning `nil` would fall back to a direct connection, which
    ///   would violate the user's configuration.
    public func connectionProxy(credentials: CredentialStore) throws(ProxySettingsError) -> ConnectionProxy? {
        let kind: ConnectionProxy.Kind
        switch proxy.kind {
        case .off: return nil
        case .http: kind = .httpConnect
        case .https: kind = .httpsConnect
        case .socks5: kind = .socks5
        case .unsupported: throw .unsupportedKind
        }
        guard proxy.isValid, let port = proxy.effectivePort.flatMap({ UInt16(exactly: $0) }) else {
            throw .invalidAddress
        }

        let username = proxy.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty else {
            return ConnectionProxy(kind: kind, host: proxy.trimmedHost, port: port)
        }
        let password: String?
        do {
            password = try credentials.readPassword(for: id, kind: .proxy)
        } catch {
            throw .passwordUnreadable(error.localizedDescription)
        }
        // Allow an empty password: some proxies authenticate by username alone.
        return ConnectionProxy(
            kind: kind, host: proxy.trimmedHost, port: port, username: username, password: password)
    }
}

extension ConnectionProxyError {
    /// What the proxy was asked to connect to.
    public enum Destination: Sendable {
        case computer
        case sshServer
    }

    /// Returns a localized user-facing error message. The underlying transport
    /// error description is always in English.
    public func message(connectingTo destination: Destination = .computer) -> String {
        switch self {
        case .proxyUnreachable:
            String(localized: "The proxy could not be reached. Check its address and port.")
        case .certificateNotTrusted:
            String(localized: "The proxy's certificate is not trusted, or does not match its address.")
        case .signInFailed:
            String(localized: "The proxy did not accept the user name and password, or needs them to be set.")
        case .computerUnreachable:
            switch destination {
            case .computer: String(localized: "The proxy could not connect to the computer.")
            case .sshServer: String(localized: "The proxy could not connect to the SSH server.")
            }
        case .timedOut:
            String(localized: "The connection through the proxy timed out.")
        case .invalidRequest:
            String(localized: "The proxy cannot be used with this address, user name or password.")
        case .failed:
            String(localized: "The connection through the proxy failed.")
        }
    }
}
