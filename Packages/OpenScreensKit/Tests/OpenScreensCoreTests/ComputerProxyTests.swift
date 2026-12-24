import Foundation
import RFBTransport
import Testing
@testable import OpenScreensCore

/// Tests converting a computer's proxy settings into a `ConnectionProxy` and
/// formatting proxy errors.
@Suite struct ComputerProxyTests {
    /// A mock keychain storage that always fails with `errSecInteractionNotAllowed`.
    private struct LockedStorage: SecretStorage {
        func data(account: String) throws -> Data? { throw SecretStorageError(status: errSecInteractionNotAllowed) }
        func set(_ data: Data?, account: String) throws {}
        func accounts() throws -> [String] { [] }
    }

    private let credentials = CredentialStore(storage: InMemorySecretStorage())

    private func computer(_ proxy: ProxySettings) -> Computer {
        Computer(name: "Studio", host: "studio.example", proxy: proxy)
    }

    @Test func withoutAProxyThereIsNone() throws {
        #expect(try computer(ProxySettings()).connectionProxy(credentials: credentials) == nil)
        // Stale fields and an inaccessible keychain are ignored when proxying
        // is turned off.
        let off = computer(ProxySettings(kind: .off, host: "proxy.example", port: 0, username: "me"))
        #expect(try off.connectionProxy(credentials: CredentialStore(storage: LockedStorage())) == nil)
    }

    @Test func whatIsSetIsWhatIsUsed() throws {
        #expect(try computer(ProxySettings(kind: .http, host: " proxy.example "))
            .connectionProxy(credentials: credentials)
            == ConnectionProxy(kind: .httpConnect, host: "proxy.example", port: 8080))

        #expect(try computer(ProxySettings(kind: .https, host: "proxy.example"))
            .connectionProxy(credentials: credentials)
            == ConnectionProxy(kind: .httpsConnect, host: "proxy.example", port: 443))

        let signsIn = computer(ProxySettings(kind: .socks5, host: "10.0.0.1", port: 9050, username: "me"))
        try credentials.setPassword("for the screen", for: signsIn.id)
        #expect(try signsIn.connectionProxy(credentials: credentials)
            == ConnectionProxy(kind: .socks5, host: "10.0.0.1", port: 9050, username: "me"))
        try credentials.setPassword("for the proxy", for: signsIn.id, kind: .proxy)
        #expect(try signsIn.connectionProxy(credentials: credentials) == ConnectionProxy(
            kind: .socks5, host: "10.0.0.1", port: 9050, username: "me", password: "for the proxy"))
    }

    /// Never `nil`, which would be a direct connection.
    @Test(arguments: [
        ProxySettings(kind: .http, host: "  "),
        ProxySettings(kind: .socks5, host: "proxy.example", port: 0),
        ProxySettings(kind: .http, host: "proxy.example", port: 65536),
    ])
    func aProxyThatIsNotAllThereIsAnError(_ proxy: ProxySettings) {
        #expect(throws: ProxySettingsError.invalidAddress) {
            try computer(proxy).connectionProxy(credentials: credentials)
        }
    }

    @Test func aKindFromANewerVersionIsAnError() throws {
        let proxy = try JSONDecoder().decode(
            ProxySettings.self, from: Data(#"{"kind":"masque","host":"proxy.example","port":443}"#.utf8))
        #expect(throws: ProxySettingsError.unsupportedKind) {
            try computer(proxy).connectionProxy(credentials: credentials)
        }
    }

    @Test func aPasswordThatCannotBeReadIsAnError() throws {
        let locked = CredentialStore(storage: LockedStorage())
        let error = #expect(throws: ProxySettingsError.self) {
            try computer(ProxySettings(kind: .http, host: "proxy.example", username: "me"))
                .connectionProxy(credentials: locked)
        }
        #expect(error?.localizedDescription.hasPrefix(
            "The saved proxy password could not be read from the keychain. Keychain error") == true)
        // No proxy username is set, so the keychain is not queried.
        #expect(try computer(ProxySettings(kind: .http, host: "proxy.example"))
            .connectionProxy(credentials: locked) != nil)
    }

    @Test func aFailureSaysWhatTheProxyCouldNotReach() {
        #expect(ConnectionProxyError.computerUnreachable.message()
            == "The proxy could not connect to the computer.")
        #expect(SSHError.proxyFailed(.computerUnreachable).localizedDescription
            == "The proxy could not connect to the SSH server.")
        #expect(SSHError.proxyFailed(.proxyUnreachable).localizedDescription
            == "The proxy could not be reached. Check its address and port.")
    }
}
