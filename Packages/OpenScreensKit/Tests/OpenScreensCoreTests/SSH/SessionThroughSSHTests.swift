#if os(macOS)

import Foundation
import RFBTestServer
import RFBTransport
import Testing
@testable import OpenScreensCore
@testable import OpenScreensUI

extension SSHTests.SSHIntegrationTests {

    /// A session whose tunnel failed is tried again with what was put right
    /// in the library meanwhile: first the port of the SSH server, then the
    /// key to sign in with.
    @Test func tryingAgainUsesTheTunnelTheLibraryHasNow() async throws {
        try await PrivateSSHServer.run { ssh in
            try await Self.tryAgain(through: ssh)
        }
    }

    @MainActor
    private static func tryAgain(through ssh: PrivateSSHServer) async throws {
        let screen = RFBTestServer(image: try #require(DemoDesktop.testCard()))
        let port = try await screen.start()
        defer { screen.stop() }

        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let model = AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: try #require(UserDefaults(suiteName: suite))),
            credentials: CredentialStore(storage: InMemorySecretStorage()))
        try model.knownHosts.trust(host: "127.0.0.1", port: ssh.port, key: ssh.hostKey)
        let unknown = try model.sshKeys.add(name: "Unknown", key: .generateEd25519())
        let authorized = try model.sshKeys.add(name: "Authorized", key: ssh.clientKey)

        var computer = Computer(
            name: "Test", host: "127.0.0.1", port: Int(port), kind: .other,
            settings: .defaults(for: .other))
        // Nothing there speaks SSH: it is the screen's own port.
        computer.ssh = SSHSettings(
            isEnabled: true, port: Int(port), username: ssh.username,
            authentication: .key, keyID: unknown.id)
        let id = model.library.add(computer).id
        let session = model.sessions.open(computer)
        defer { model.sessions.close(session) }

        session.start()
        guard case .failed(let withoutServer) = try await outcome(of: session) else {
            Issue.record("\(session.phase)")
            return
        }

        model.library.update(id) { $0.ssh.port = ssh.port }
        session.retry()
        guard case .failed(let withoutKey) = try await outcome(of: session) else {
            Issue.record("\(session.phase)")
            return
        }
        #expect(withoutKey != withoutServer)

        model.library.update(id) { $0.ssh.keyID = authorized.id }
        session.retry()
        #expect(try await outcome(of: session) == .connected)
        #expect(screen.events.contains(.connected))
    }

    /// Routes the SSH tunnel through the proxy to the SSH server. Rejected
    /// proxy credentials must fail the session rather than prompt for SSH
    /// credentials.
    @Test(arguments: [ProxyKind.http, .socks5])
    func aSessionsTunnelGoesThroughTheProxy(kind: ProxyKind) async throws {
        try await PrivateSSHServer.run { ssh in
            try await Self.connectThroughProxy(kind, and: ssh)
        }
    }

    @MainActor
    private static func connectThroughProxy(_ kind: ProxyKind, and ssh: PrivateSSHServer) async throws {
        let screen = RFBTestServer(image: try #require(DemoDesktop.testCard()))
        let port = try await screen.start()
        defer { screen.stop() }
        let proxy = try ProxyTestServer(
            .relay(toPort: ssh.port), signIn: .init(username: "me", password: "right"))
        defer { proxy.close() }

        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let model = AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: try #require(UserDefaults(suiteName: suite))),
            credentials: CredentialStore(storage: InMemorySecretStorage()))
        try model.knownHosts.trust(host: "computer.invalid", port: 2022, key: ssh.hostKey)
        let key = try model.sshKeys.add(name: "Authorized", key: ssh.clientKey)

        var computer = Computer(
            name: "Test", host: "computer.invalid", port: Int(port), kind: .other,
            settings: .defaults(for: .other))
        computer.settings.quality = .highPerformance
        computer.ssh = SSHSettings(
            isEnabled: true, port: 2022, username: ssh.username,
            authentication: .key, keyID: key.id)
        computer.proxy = ProxySettings(kind: kind, host: "127.0.0.1", port: Int(proxy.port), username: "me")
        let id = model.library.add(computer).id
        try model.credentials.setPassword("wrong", for: id, kind: .proxy)
        let session = model.sessions.open(try #require(model.library.computer(id)))
        defer { model.sessions.close(session) }

        session.start()
        #expect(try await outcome(of: session)
            == .failed(ConnectionProxyError.signInFailed.message(connectingTo: .sshServer)))
        #expect(!screen.events.contains(.connected))

        try model.credentials.setPassword("right", for: id, kind: .proxy)
        session.retry()
        #expect(try await outcome(of: session) == .connected)
        #expect(Set(proxy.targets) == ["computer.invalid:2022"])
        #expect(session.fallbackReason?.contains("SSH") == true)
        #expect(!session.engine.configuration.requiresServerIdentity)
    }

    /// How an attempt to connect ends.
    @MainActor
    private static func outcome(of session: RemoteSession) async throws -> RemoteSession.Phase {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            switch session.phase {
            case .failed, .connected: return session.phase
            default: try await Task.sleep(for: .milliseconds(10))
            }
        }
        return session.phase
    }
}

#endif
