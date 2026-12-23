import CoreGraphics
import Foundation
import OpenScreensCore
import RFBTestServer
import RFBTransport
import Testing
@testable import rootshellVNC
@testable import OpenScreensUI

/// Tests for sessions to computers configured with a proxy. Because
/// "computer.invalid" is unresolvable, any successful connection must have
/// gone through the proxy. Proxy-plus-SSH coverage lives in
/// `SessionThroughSSHTests`.
@Suite(.serialized)
struct SessionThroughProxyTests {
    nonisolated private static let kinds: [ProxyKind] = [.http, .socks5]
    private static let signIn = ProxyTestServer.SignIn(username: "me", password: "right")

    /// A saved computer that is reached through `proxy`.
    private func add(
        to model: AppModel, port: UInt16, through proxy: UInt16, kind: ProxyKind,
        password: String? = nil, configure: (inout Computer) -> Void = { _ in }
    ) throws -> Computer {
        var computer = SessionTesting.computer(port: port)
        computer.host = "computer.invalid"
        computer.proxy = ProxySettings(
            kind: kind, host: "127.0.0.1", port: Int(proxy), username: password == nil ? "" : "me")
        configure(&computer)
        let added = model.library.add(computer)
        if let password {
            try model.credentials.setPassword(password, for: added.id, kind: .proxy)
        }
        return added
    }

    private func outcome(of session: RemoteSession) async -> RemoteSession.Phase {
        _ = await SessionTesting.waitUntil(timeout: .seconds(20)) {
            session.phase == .connected || session.hasFailed || session.isAskingToSignIn
        }
        return session.phase
    }

    private func giveUpAfterOneTry(_ session: RemoteSession) {
        session.engine.configuration.reconnectionPolicy = VNCReconnectionPolicy(
            maximumAttempts: 1, initialDelay: 0)
    }

    @Test(arguments: kinds, [nil, "right"])
    func connectsThroughTheProxy(kind: ProxyKind, password: String?) async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        defer { server.stop() }
        let proxy = try ProxyTestServer(
            .relay(toPort: Int(port)), signIn: password == nil ? nil : Self.signIn)
        defer { proxy.close() }
        let model = try SessionTesting.model()
        let session = model.sessions.open(
            try add(to: model, port: port, through: proxy.port, kind: kind, password: password))
        defer { model.sessions.close(session) }

        session.start()

        #expect(await outcome(of: session) == .connected)
        #expect(Set(proxy.targets) == ["computer.invalid:\(port)"])
        #expect(proxy.signIns.last == (password == nil ? nil : Self.signIn))
        // The proxy protects nothing, and nothing says that it does.
        await session.sampleStatistics()
        #expect(session.statistics != nil)
        #expect(session.statistics?.encryption?.localizedCaseInsensitiveContains("proxy") != true)
    }

    /// It is the proxy that wants another password, not the computer.
    @Test(arguments: kinds, [ScreenSharingProtocol.vnc, .rdp])
    func aSignInTheProxyDoesNotTakeIsAFailure(kind: ProxyKind, over screenSharing: ScreenSharingProtocol) async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        defer { server.stop() }
        let proxy = try ProxyTestServer(.relay(toPort: Int(port)), signIn: Self.signIn)
        defer { proxy.close() }
        let model = try SessionTesting.model()
        let computer = try add(to: model, port: port, through: proxy.port, kind: kind, password: "wrong") {
            $0.remoteProtocol = screenSharing
            if screenSharing == .rdp {
                $0.kind = .windows
                $0.username = "someone"
            }
        }
        try model.credentials.setPassword("the computer's", for: computer.id)
        let session = model.sessions.open(computer)
        defer { model.sessions.close(session) }

        session.start()

        #expect(await outcome(of: session) == .failed(ConnectionProxyError.signInFailed.message()))
        // The proxy responded, ruling out missing local network permission.
        #expect(!session.mayLackLocalNetwork)
        #expect(proxy.signIns.last?.password == "wrong")
        #expect(!server.events.contains(.connected))
    }

    @Test(arguments: kinds)
    func aProxyThatIsDownIsAFailure(kind: ProxyKind) async throws {
        let model = try SessionTesting.model()
        let session = model.sessions.open(
            try add(to: model, port: 5900, through: closedPort(), kind: kind))
        defer { model.sessions.close(session) }

        session.start()

        #expect(await outcome(of: session) == .failed(ConnectionProxyError.proxyUnreachable.message()))
        // The connection was actively refused, ruling out missing local network permission.
        #expect(!session.mayLackLocalNetwork)
    }

    /// Verifies that an untrusted proxy certificate fails the session with no bypass
    /// and sends no request or credentials to the proxy.
    @Test func aProxyWhoseCertificateIsNotTrustedIsAFailure() async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        defer { server.stop() }
        let proxy = try ProxyTestServer(.relay(toPort: Int(port)))
        defer { proxy.close() }
        let model = try SessionTesting.model()
        let session = model.sessions.open(
            try add(to: model, port: port, through: proxy.tlsPort(), kind: .https, password: "secret"))
        defer { model.sessions.close(session) }

        session.start()

        #expect(await outcome(of: session) == .failed(
            "The proxy's certificate is not trusted, or does not match its address."))
        #expect(!session.mayLackLocalNetwork)
        #expect(proxy.targets.isEmpty)
        #expect(proxy.signIns.isEmpty)
    }

    /// Even when the target computer is directly reachable, invalid or
    /// unsupported proxy settings must fail instead of falling back to a
    /// direct connection.
    @Test func settingsThatCannotBeUsedAreNotGoneAround() async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        defer { server.stop() }
        let newer = try JSONDecoder().decode(
            ProxySettings.self, from: Data(#"{"kind":"carrier-pigeon","host":"127.0.0.1","port":1}"#.utf8))
        for (settings, reason) in [
            (ProxySettings(kind: .socks5), ProxySettingsError.invalidAddress),
            (ProxySettings(kind: .http, host: "127.0.0.1", port: 70_000), .invalidAddress),
            (newer, .unsupportedKind),
        ] {
            let model = try SessionTesting.model()
            var computer = SessionTesting.computer(port: port)
            computer.proxy = settings
            let session = model.sessions.open(model.library.add(computer))
            defer { model.sessions.close(session) }

            session.start()
            #expect(session.phase == .failed(reason.localizedDescription))
            session.retry()
            #expect(session.phase == .failed(reason.localizedDescription))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!server.events.contains(.connected))
    }

    /// Retrying after configuring an invalid proxy must fail rather than reuse
    /// the engine's previous direct transport.
    @Test func aLostConnectionIsNotTakenUpAroundAProxySetSince() async throws {
        let first = try SessionTesting.server()
        let port = try await first.start()
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: port))
        let session = model.sessions.open(computer)
        defer { model.sessions.close(session) }
        session.start()
        try #require(await outcome(of: session) == .connected)
        giveUpAfterOneTry(session)
        first.stop()
        try #require(await SessionTesting.waitUntil { session.hasFailed })

        let second = try await SessionTesting.serve(at: port)
        defer { second.stop() }
        model.library.update(computer.id) { $0.proxy = ProxySettings(kind: .http) }
        for _ in 0..<2 {
            session.retry()
            #expect(await outcome(of: session)
                == .failed(ProxySettingsError.invalidAddress.localizedDescription))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!second.events.contains(.connected))
    }

    /// Both the engine's own reconnections and those a changed setting needs.
    @Test(arguments: kinds)
    func reconnectionsGoThroughTheProxyAgain(kind: ProxyKind) async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        let proxy = try ProxyTestServer(.relay(toPort: Int(port)))
        defer { proxy.close() }
        let model = try SessionTesting.model()
        let session = model.sessions.open(
            try add(to: model, port: port, through: proxy.port, kind: kind))
        defer { model.sessions.close(session) }
        session.start()
        try #require(await outcome(of: session) == .connected)
        #expect(proxy.targets.count == 1)

        session.update { $0.colorDepth = .thousands }
        #expect(await SessionTesting.waitUntil {
            proxy.targets.count == 2 && session.phase == .connected
        })

        session.engine.configuration.reconnectionPolicy = VNCReconnectionPolicy(
            maximumAttempts: 20, initialDelay: 0.2, maximumDelay: 0.2)
        server.stop()
        try #require(await SessionTesting.waitUntil { session.phase != .connected })
        let again = try await SessionTesting.serve(at: port)
        defer { again.stop() }
        #expect(await SessionTesting.waitUntil { session.phase == .connected })
        #expect(again.events.contains(.connected))
        #expect(proxy.targets.count >= 3)
        #expect(Set(proxy.targets) == ["computer.invalid:\(port)"])
    }

    /// Reconnection failures report the proxy error, and retrying picks up the
    /// current proxy password from the credential store.
    @Test(arguments: kinds)
    func tryingAgainUsesTheProxysPasswordAsItIsNow(kind: ProxyKind) async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        let proxy = try ProxyTestServer(.relay(toPort: Int(port)), signIn: Self.signIn)
        defer { proxy.close() }
        let model = try SessionTesting.model()
        let computer = try add(to: model, port: port, through: proxy.port, kind: kind, password: "right")
        let session = model.sessions.open(computer)
        defer { model.sessions.close(session) }
        session.start()
        try #require(await outcome(of: session) == .connected)
        giveUpAfterOneTry(session)
        server.stop()
        try #require(await SessionTesting.waitUntil(timeout: .seconds(20)) { session.hasFailed })
        #expect(session.phase == .failed(ConnectionProxyError.computerUnreachable.message()))

        let again = try await SessionTesting.serve(at: port)
        defer { again.stop() }
        try model.credentials.setPassword("wrong", for: computer.id, kind: .proxy)
        session.retry()
        #expect(await SessionTesting.waitUntil {
            session.phase == .failed(ConnectionProxyError.signInFailed.message())
        })
        #expect(!again.events.contains(.connected))

        try model.credentials.setPassword("right", for: computer.id, kind: .proxy)
        session.retry()
        #expect(await SessionTesting.waitUntil { session.phase == .connected })
    }

    /// High Performance mode uses UDP, which would bypass the proxy, so the
    /// session falls back to Standard mode and reports why.
    @Test func highPerformanceRunsInStandardAndSaysWhy() async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        defer { server.stop() }
        let proxy = try ProxyTestServer(.relay(toPort: Int(port)))
        defer { proxy.close() }
        let model = try SessionTesting.model()
        let session = model.sessions.open(
            try add(to: model, port: port, through: proxy.port, kind: .socks5) {
                $0.settings.quality = .highPerformance
            })
        defer { model.sessions.close(session) }

        session.start()
        #expect(await outcome(of: session) == .connected)
        #expect(session.engine.configuration.videoQualityMode == .standard)
        #expect(session.activeQuality == .standard)
        #expect(session.fallbackReason == "High Performance is not available through a proxy.")

        session.update { $0.quality = .standard }
        #expect(session.fallbackReason == nil)
        try #require(await SessionTesting.waitUntil {
            proxy.targets.count == 2 && session.phase == .connected
        })
        session.update { $0.quality = .highPerformance }
        #expect(session.engine.configuration.videoQualityMode == .standard)
        #expect(session.fallbackReason != nil)
    }

    /// A proxy does not verify the remote computer and could impersonate it,
    /// so server identity verification must remain enforced.
    @Test(arguments: kinds)
    func aKnownComputerStillHasToProveWhoItIs(kind: ProxyKind) async throws {
        // It has no certificate or key to offer.
        let server = try SessionTesting.server()
        let port = try await server.start()
        defer { server.stop() }
        let proxy = try ProxyTestServer(.relay(toPort: Int(port)))
        defer { proxy.close() }
        let model = try SessionTesting.model()
        try model.trustedServers.trust(
            host: "computer.invalid", port: Int(port),
            key: ServerIdentity.certificate(der: Data("known".utf8)))
        let session = model.sessions.open(
            try add(to: model, port: port, through: proxy.port, kind: kind))
        defer { model.sessions.close(session) }

        session.start()

        guard case .failed(let message) = await outcome(of: session) else {
            Issue.record("\(session.phase)")
            return
        }
        #expect(message.hasPrefix("computer.invalid protected its connections"))
        #expect(session.engine.configuration.requiresServerIdentity)
        #expect(!server.events.contains(.authenticated))
    }
}
