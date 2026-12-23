#if os(macOS)

import Foundation
import RFBProtocol
import RFBTestServer
import Testing
@testable import RFBTransport
@testable import OpenScreensCore
@testable import OpenScreensUI

extension ProxyTestServer {
    /// Builds a `ConnectionProxy` targeting this server, using TLS with the test
    /// CA trusted when `kind` is `.httpsConnect`.
    func proxy(_ kind: ConnectionProxy.Kind, username: String? = nil, password: String? = nil) throws -> ConnectionProxy {
        var proxy = ConnectionProxy(
            kind: kind, host: "127.0.0.1", port: kind == .httpsConnect ? try tlsPort() : port,
            username: username, password: password)
        proxy.testAnchors = [TLSFront.authority]
        return proxy
    }
}

extension SSHTests.SSHIntegrationTests {

    /// Verifies that the proxy connects only to the SSH server; the SSH server
    /// then opens the tunnel to the target computer.
    @Test(arguments: ConnectionProxy.Kind.allCases, ["", "gateway.invalid"])
    func aTunnelGoesThroughTheProxy(kind: ConnectionProxy.Kind, sshHost: String) async throws {
        try await PrivateSSHServer.run { server in
            let echo = try await LoopbackServer.start(.echo)
            defer { echo.stop() }
            let proxy = try ProxyTestServer(.relay(toPort: server.port))
            defer { proxy.close() }
            let provider = SSHTunnelFactory(
                sshHost: sshHost,
                sshPort: 2022,
                username: server.username,
                credential: .key(server.clientKey),
                knownHosts: KnownHostsStore(fileURL: nil),
                hostKeyPolicy: SSHClient.knownHostsPolicy(trustUnknownHosts: true),
                proxy: try proxy.proxy(kind)
            ).provider

            // "computer.invalid" does not resolve, so when `sshHost` is empty
            // this only succeeds if the tunnel connects to the SSH server's
            // own loopback.
            let computer = sshHost.isEmpty ? "computer.invalid" : "127.0.0.1"
            let connection = try await provider(computer, UInt16(echo.port))
            try await connection.connect()
            let payload = Data.testPattern(count: 1024 * 1024)
            async let received = connection.read(exactly: payload.count)
            try await connection.send(payload)
            #expect(try await received == payload)
            #expect(proxy.targets == [(sshHost.isEmpty ? computer : sshHost) + ":2022"])
            await connection.close()
            #expect(await server.waitForSessionCount(0))
        }
    }

    @Test(arguments: ConnectionProxy.Kind.allCases)
    func theEngineShakesHandsThroughAProxyAndATunnel(kind: ConnectionProxy.Kind) async throws {
        try await PrivateSSHServer.run { server in
            let desktop = try await LoopbackServer.start(.remoteDesktop(name: "Test Desktop"))
            defer { desktop.stop() }
            let proxy = try ProxyTestServer(.relay(toPort: server.port))
            defer { proxy.close() }
            let provider = SSHTunnelFactory(
                username: server.username,
                credential: .key(server.clientKey),
                knownHosts: KnownHostsStore(fileURL: nil),
                hostKeyPolicy: SSHClient.knownHostsPolicy(trustUnknownHosts: true),
                proxy: try proxy.proxy(kind)
            ).provider
            let session = TransportSession(
                host: "computer.invalid",
                port: UInt16(desktop.port),
                password: "",
                connection: try await provider("computer.invalid", UInt16(desktop.port)),
                securityPolicy: .none)
            try await session.connect()
            #expect(await session.handshakeInfo.negotiatedVersion == .v3_8)
            await session.disconnect()
        }
    }
}

extension SSHTests {
    @Suite("SSH through a proxy", .timeLimit(.minutes(1)))
    struct SSHThroughProxyTests {
        private static func connect(
            to host: String, port: Int = 22, through proxy: ConnectionProxy?,
            knownHosts: KnownHostsStore = KnownHostsStore(fileURL: nil),
            hostKeyPolicy: @escaping SSHHostKeyPolicy = { _ in true },
            timeout: Duration = .seconds(10)
        ) async throws -> SSHClient {
            try await SSHClient.connect(
                host: host, port: port, username: "tester", credential: .password("anything"),
                knownHosts: knownHosts, hostKeyPolicy: hostKeyPolicy, proxy: proxy, timeout: timeout)
        }

        @Test(arguments: ConnectionProxy.Kind.allCases)
        func theHostKeyIsTheServersAndNotTheProxys(kind: ConnectionProxy.Kind) async throws {
            try await SFTPTestServer.run { server in
                let signIn = ProxyTestServer.SignIn(username: "me", password: "right")
                let proxy = try ProxyTestServer(.relay(toPort: server.port), signIn: signIn)
                defer { proxy.close() }
                let knownHosts = KnownHostsStore(fileURL: nil)
                let asked = Recorder<String>()
                let client = try await Self.connect(
                    to: "computer.invalid", port: 2022,
                    through: proxy.proxy(kind, username: "me", password: "right"),
                    knownHosts: knownHosts,
                    hostKeyPolicy: { challenge in
                        asked.record("\(challenge.host):\(challenge.port)")
                        return (try? challenge.trust()) == .trusted
                    })
                #expect(asked.values == ["computer.invalid:2022"])
                #expect(try knownHosts.all().map { "\($0.host):\($0.port)" } == ["computer.invalid:2022"])
                #expect(client.host == "computer.invalid")
                #expect(Set(proxy.targets) == ["computer.invalid:2022"])
                #expect(proxy.signIns.last == signIn)
                await client.close()
            }
        }

        /// Verifies that proxy failures are surfaced directly without falling
        /// back to a direct connection (which would fail DNS resolution for
        /// `computer.invalid`). That Network.framework itself does not fall
        /// back is covered by transport engine tests.
        @Test(arguments: ConnectionProxy.Kind.allCases)
        func aProxyThatFailsIsNotGoneAround(kind: ConnectionProxy.Kind) async throws {
            try await SFTPTestServer.run { server in
                let picky = try ProxyTestServer(
                    .relay(toPort: server.port), signIn: .init(username: "me", password: "right"))
                defer { picky.close() }
                let refusing = try ProxyTestServer(.refuse)
                defer { refusing.close() }
                let silent = try ProxyTestServer(.staySilent)
                defer { silent.close() }
                let gone = try ProxyTestServer(.refuse)
                gone.close()

                func failure(
                    through server: ProxyTestServer, password: String? = nil, timeout: Duration = .seconds(10)
                ) async -> SSHError? {
                    await #expect(throws: SSHError.self) {
                        try await Self.connect(
                            to: "computer.invalid",
                            through: server.proxy(
                                kind, username: password.map { _ in "me" }, password: password),
                            timeout: timeout)
                    }
                }
                #expect(await failure(through: picky, password: "wrong") == .proxyFailed(.signInFailed))
                #expect(await failure(through: picky) == .proxyFailed(.signInFailed))
                #expect(await failure(through: refusing) == .proxyFailed(.computerUnreachable))
                #expect(await failure(through: silent, timeout: .seconds(1)) == .proxyFailed(.timedOut))
                #expect(await failure(through: gone) == .proxyFailed(.proxyUnreachable))
                #expect(server.connectionCount == 0)
            }
        }

        /// Verifies that an untrusted proxy certificate fails with
        /// `.certificateNotTrusted` before any request is sent to the proxy.
        @Test func aProxyWhoseCertificateIsNotTrustedIsNotUsed() async throws {
            let proxy = try ProxyTestServer(.refuse)
            defer { proxy.close() }
            let untrusted = ConnectionProxy(
                kind: .httpsConnect, host: "127.0.0.1", port: try proxy.tlsPort(),
                username: "me", password: "right")
            await #expect(throws: SSHError.proxyFailed(.certificateNotTrusted)) {
                try await Self.connect(to: "computer.invalid", through: untrusted)
            }
            #expect(proxy.targets.isEmpty)
        }

        /// Verifies that the target computer's TLS handshake runs inside the proxy's TLS tunnel.
        @Test func aComputersTLSGoesThroughAProxyOverTLS() async throws {
            let echo = try await LoopbackServer.start(.echo)
            defer { echo.stop() }
            let computer = try TLSFront(toPort: UInt16(echo.port))
            defer { computer.close() }
            let proxy = try ProxyTestServer(.relay(toPort: Int(computer.port)))
            defer { proxy.close() }
            let connection = TCPConnection(
                host: "computer.invalid", port: 5900, proxy: try proxy.proxy(.httpsConnect))
            try await connection.connect()
            let asked = Recorder<String>()
            try await connection.startTLS(configuration: RFBTLSConfiguration(
                serverHostname: "computer.invalid", serverPort: 5900,
                certificateValidationHandler: { request in
                    asked.record(request.host)
                    return .acceptOnce
                }))
            #expect(asked.values == ["computer.invalid"])
            let payload = Data.testPattern(count: 1024 * 1024)
            async let received = connection.read(exactly: payload.count)
            try await connection.send(payload)
            #expect(try await received == payload)
            await connection.close()
        }

        @Test func anAddressOnlyThisDeviceKnowsIsNotAskedFor() async throws {
            await #expect(throws: SSHError.proxyFailed(.invalidRequest)) {
                try await Self.connect(
                    to: "fe80::1%en0", through: ConnectionProxy(kind: .httpConnect, host: "127.0.0.1", port: 9))
            }
        }

        /// Loopback addresses are sent through the proxy rather than bypassing it.
        @Test func aLoopbackServerGoesThroughTheProxy() async throws {
            let gone = try ProxyTestServer(.refuse)
            gone.close()
            let deadProxy = ConnectionProxy(kind: .socks5, host: "127.0.0.1", port: gone.port)
            try await SFTPTestServer.run { server in
                await #expect(throws: SSHError.proxyFailed(.proxyUnreachable)) {
                    try await Self.connect(to: "127.0.0.1", port: server.port, through: deadProxy)
                }
                #expect(server.connectionCount == 0)

                let working = try ProxyTestServer(.relay(toPort: server.port))
                defer { working.close() }
                let proxy = ConnectionProxy(kind: .socks5, host: "127.0.0.1", port: working.port)
                try await Self.connect(to: "127.0.0.1", port: server.port, through: proxy).close()
                #expect(server.connectionCount == 1)
                #expect(working.targets == ["127.0.0.1:\(server.port)"])
            }
        }

        @Test func cancellingEndsTheWaitForAProxy() async throws {
            let silent = try ProxyTestServer(.staySilent)
            defer { silent.close() }
            let proxy = ConnectionProxy(kind: .socks5, host: "127.0.0.1", port: silent.port)
            let attempt = Task { try await Self.connect(to: "computer.invalid", through: proxy) }
            try await Task.sleep(for: .milliseconds(200))
            attempt.cancel()
            await #expect(throws: CancellationError.self) { try await attempt.value }
        }
    }

    @MainActor
    @Suite("The Files window through a proxy", .timeLimit(.minutes(1)))
    struct FileBrowserThroughProxyTests {
        private let credentials = CredentialStore(storage: InMemorySecretStorage())

        private func waitUntil(_ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(20)
            while ContinuousClock.now < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }

        private func browser(
            host: String = "computer.invalid", port: Int = 22, proxy: ProxySettings
        ) throws -> FileBrowser {
            var computer = Computer(name: "Test", host: host, kind: .other, proxy: proxy)
            computer.ssh.isEnabled = true
            computer.ssh.port = port
            computer.ssh.username = "tester"
            try credentials.setPassword("anything", for: computer.id, kind: .ssh)
            if !proxy.username.isEmpty {
                try credentials.setPassword("right", for: computer.id, kind: .proxy)
            }
            return FileBrowser(
                computer: computer, credentials: credentials,
                sshKeys: SSHKeyStore(storage: InMemorySecretStorage()),
                knownHosts: KnownHostsStore(fileURL: nil))
        }

        private func shows(_ names: [String], _ browser: FileBrowser) -> Bool {
            browser.phase == .ready && !browser.isLoading && browser.items.map(\.name) == names
        }

        private func failure(of browser: FileBrowser) async -> String? {
            var message: String?
            _ = await waitUntil {
                if case .failed(let text) = browser.phase { message = text }
                return message != nil
            }
            return message
        }

        @Test(arguments: [ProxyKind.http, .socks5])
        func theConnectionAndTheNextOneGoThroughTheProxy(kind: ProxyKind) async throws {
            try await SFTPTestServer.run { server in
                server.volume.addFile("notes.txt")
                let proxy = try ProxyTestServer(
                    .relay(toPort: server.port), signIn: .init(username: "me", password: "right"))
                defer { proxy.close() }
                let browser = try browser(proxy: ProxySettings(
                    kind: kind, host: "127.0.0.1", port: Int(proxy.port), username: "me"))
                defer { browser.close() }

                browser.start()
                try #require(await waitUntil { if case .hostKey = browser.phase { true } else { false } })
                guard case .hostKey(let prompt) = browser.phase else { return }
                #expect(prompt.host == "computer.invalid")
                #expect(prompt.port == 22)
                browser.answerHostKey(trust: true)
                try #require(await waitUntil { shows(["notes.txt"], browser) })

                server.volume.addFile("later.txt")
                await server.dropConnections()
                browser.refresh()
                #expect(await waitUntil { shows(["later.txt", "notes.txt"], browser) })
                #expect(server.connectionCount == 2)
                #expect(Set(proxy.targets) == ["computer.invalid:22"])

                // Once the proxy is closed, reconnecting fails rather than
                // bypassing the proxy.
                proxy.close()
                await server.dropConnections()
                browser.refresh()
                #expect(await failure(of: browser)
                    == "The proxy could not be reached. Check its address and port.")
                #expect(server.connectionCount == 2)
            }
        }

        /// Reports the proxy's refusal rather than blaming the target computer
        /// or suggesting that SSH be enabled.
        @Test func aProxyThatRefusesIsWhatIsTold() async throws {
            let proxy = try ProxyTestServer(.refuse)
            defer { proxy.close() }
            let browser = try browser(proxy: ProxySettings(
                kind: .http, host: "127.0.0.1", port: Int(proxy.port)))
            defer { browser.close() }
            browser.start()
            #expect(await failure(of: browser) == "The proxy could not connect to the SSH server.")
        }

        /// Fails before connecting even though the target computer is
        /// reachable directly.
        @Test func aProxyThatCannotBeUsedStopsTheConnection() async throws {
            try await SFTPTestServer.run { server in
                let browser = try browser(
                    host: "127.0.0.1", port: server.port,
                    proxy: ProxySettings(kind: .http, host: ""))
                defer { browser.close() }
                browser.start()
                #expect(await failure(of: browser) == ProxySettingsError.invalidAddress.localizedDescription)
                #expect(server.connectionCount == 0)
            }
        }
    }
}

#endif
