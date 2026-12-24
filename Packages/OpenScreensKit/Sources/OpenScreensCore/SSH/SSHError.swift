import Foundation
import Network
import NIOCore
import NIOSSH
import RFBTransport

/// Why an SSH connection could not be made, or stopped working.
public enum SSHError: Error, Equatable, Sendable {
    /// The network connection or the SSH handshake failed. The text names the
    /// underlying cause.
    case connectionFailed(String)

    /// The server did not answer in time.
    case timeout

    /// The proxy connection failed before reaching the SSH server.
    case proxyFailed(ConnectionProxyError)

    /// The host key policy declined the key the server presented.
    case hostKeyRejected(fingerprint: String)

    /// The key the server presented was declined because the record of
    /// trusted host keys could not be read, which leaves nothing to check
    /// the key against. The text says what is wrong with the record.
    case knownHostsUnreadable(String)

    /// The server did not let this user in.
    case authenticationFailed(AuthenticationFailure)

    /// The server refused to open a channel. For a tunnel this usually means
    /// nothing is listening on the target port, or that the server does not
    /// allow forwarding.
    case channelOpenRefused(String)

    /// The server does not offer the named subsystem (for example `sftp`).
    case subsystemUnavailable(String)

    /// The connection is closed.
    case closed

    /// The two ways signing in can fail.
    public enum AuthenticationFailure: Equatable, Sendable {
        /// The server accepts this kind of credential but rejected this one:
        /// a wrong password, or a key that is not authorised for the account.
        case credentialsRejected

        /// There is nothing left to try. The server does not accept the kind
        /// of credential that was offered; `serverAccepts` lists the methods
        /// it would have continued with (`publickey`, `password`, …), limited
        /// to the ones swift-nio-ssh understands.
        case noMoreMethods(serverAccepts: [String])
    }
}

extension SSHError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let reason):
            String(localized: "Could not connect over SSH: \(reason)")
        case .timeout:
            String(localized: "The SSH server did not respond in time.")
        case .proxyFailed(let error):
            error.message(connectingTo: .sshServer)
        case .hostKeyRejected(let fingerprint):
            String(localized: "The SSH server's identity was not accepted (\(fingerprint)).")
        case .knownHostsUnreadable(let reason):
            String(localized: "The SSH server's identity could not be checked. \(reason)")
        case .authenticationFailed(.credentialsRejected):
            String(localized: "The SSH server rejected the password or key.")
        case .authenticationFailed(.noMoreMethods(let serverAccepts)):
            if serverAccepts.isEmpty {
                String(localized: "The SSH server does not accept this sign-in method.")
            } else {
                String(localized: """
                    The SSH server does not accept this sign-in method. \
                    It accepts: \(serverAccepts.joined(separator: ", ")).
                    """)
            }
        case .channelOpenRefused(let reason):
            String(localized: "The SSH server could not open the connection: \(reason)")
        case .subsystemUnavailable(let name):
            String(localized: "The SSH server does not provide \(name).")
        case .closed:
            String(localized: "The SSH connection is closed.")
        }
    }
}

// MARK: - Translating lower-level errors

extension SSHError {
    /// Why a connection failed when the server answered at its address and
    /// nothing took the connection at the port.
    ///
    /// The words are in the user's language, so whoever needs to know that
    /// a failure was this one compares its reason with them, and does not
    /// look for a word in it.
    public static func refusal(port: Int) -> String {
        String(localized: """
            The server refused the connection on port \(String(port)). \
            Check that SSH (Remote Login) is turned on.
            """)
    }

    /// Describes an arbitrary error for an error message or a log line.
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as SSHError:
            return error.errorDescription ?? String(describing: error)
        case let error as NWError:
            return describe(error)
        default:
            // The structural form is kept next to the localized text because
            // the two carry different information, and for an error nobody
            // anticipated either may be the one that explains it.
            let structural = structuralDescription(of: error)
            let localized = error.localizedDescription
            return structural == localized ? structural : "\(structural) (\(localized))"
        }
    }

    /// An error as it prints, less what must not be shown.
    ///
    /// swift-nio-ssh words a protocol violation by printing the message that
    /// was out of place, contents and all. The contents of a message can be
    /// a piece of a file in transit, what the user is typing, or the password
    /// in a sign-in request, and an error's description ends up on screen
    /// and wherever errors are written down. The name of the message is the
    /// part that explains anything; the text is cut where its contents begin.
    private static func structuralDescription(of error: any Error) -> String {
        let description = String(describing: error)
        guard let error = error as? NIOSSHError, error.type == .protocolViolation,
              let contents = description.firstIndex(of: "(") else {
            return description
        }
        return String(description[..<contents])
    }

    /// Says what a Network.framework error means for a connection, in words,
    /// and keeps the code beside them. The code is what tells an unexplained
    /// drop apart afterwards: `ETIMEDOUT` is TCP keepalive giving up on a
    /// silent peer, `ECONNRESET` is the peer hanging up.
    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            "\(String(cString: strerror(code.rawValue))) (errno \(code.rawValue))"
        case .dns:
            String(localized: "The server's name could not be found (DNS error \(error.debugDescription))")
        default:
            error.debugDescription
        }
    }

    /// Maps whatever NIO, Network.framework or swift-nio-ssh reported while
    /// connecting and signing in onto this module's vocabulary.
    ///
    /// Cancellation is passed through untouched so callers can tell a
    /// cancelled task from a failed connection.
    static func translatingConnectFailure(_ error: any Error) -> any Error {
        switch error {
        case is SSHError, is CancellationError:
            return error
        case let error as ConnectionProxyError:
            return SSHError.proxyFailed(error)
        case ChannelError.connectTimeout:
            return SSHError.timeout
        case let error as NWError:
            if case .posix(.ETIMEDOUT) = error { return SSHError.timeout }
            return SSHError.connectionFailed(describe(error))
        case let error as NIOSSHError where error.type == .keyExchangeNegotiationFailure:
            // swift-nio-ssh speaks a deliberately small, modern set: Curve25519
            // and NIST ECDH, Ed25519 and ECDSA host keys, AES-GCM.
            return SSHError.connectionFailed(String(localized: """
                The server and OpenScreens have no SSH algorithms in common. \
                The server may only offer RSA host keys or legacy ciphers.
                """))
        default:
            return isClosure(error) ? SSHError.closed : SSHError.connectionFailed(describe(error))
        }
    }

    /// Maps a failure to open a channel on an established connection.
    static func translatingChannelFailure(_ error: any Error) -> any Error {
        switch error {
        case is SSHError, is CancellationError:
            return error
        case let error as NIOSSHError where error.type == .channelSetupRejected:
            return SSHError.channelOpenRefused(channelRejectionReason(error))
        default:
            return isClosure(error) ? SSHError.closed : SSHError.connectionFailed(describe(error))
        }
    }

    /// Whether `error` only says that the channel or connection is gone.
    static func isClosure(_ error: any Error) -> Bool {
        switch error {
        case ChannelError.ioOnClosedChannel, ChannelError.alreadyClosed, ChannelError.eof,
             ChannelError.outputClosed, ChannelError.inputClosed:
            true
        case ChannelPipelineError.notFound:
            // The pipeline is emptied when its channel closes, so a missing
            // handler means the connection went away first.
            true
        case let error as NIOSSHError:
            error.type == .tcpShutdown || error.type == .creatingChannelAfterClosure
        default:
            false
        }
    }

    /// Explains a rejected channel open.
    ///
    /// The server gives a reason code (RFC 4254 §5.1) and a text. The code is
    /// the dependable half: for a forwarding it is not allowed to make,
    /// OpenSSH's text is just "open failed". swift-nio-ssh keeps both private
    /// and only shows them in its description, as `…: Reason: <code> <text>`.
    private static func channelRejectionReason(_ error: NIOSSHError) -> String {
        let description = String(describing: error)
        guard let marker = description.range(of: "Reason: ") else { return description }
        let reason = description[marker.upperBound...]
        let parts = reason.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard let code = parts.first.flatMap({ UInt32($0) }) else { return String(reason) }
        let text = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""

        let meaning: String
        switch code {
        case 1:
            meaning = String(localized: "Not permitted by the server's configuration")
        case 2:
            // The server tried and failed; its text is the reason it got,
            // such as "Connection refused".
            return text.isEmpty ? String(localized: "The server could not reach the destination") : text
        case 3:
            meaning = String(localized: "Not supported by the server")
        case 4:
            meaning = String(localized: "The server is out of resources")
        default:
            meaning = String(localized: "Reason code \(String(code))")
        }
        return text.isEmpty ? meaning : "\(meaning) (\(text))"
    }
}
