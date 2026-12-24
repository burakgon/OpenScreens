import Network
import NIOCore
import NIOTLS
import NIOTransportServices
import XCTest
@testable import RFBTransport
import RFBProtocol

final class ConnectionProxyTests: XCTestCase {
    private let kinds = ConnectionProxy.Kind.allCases
    private let signIn = FakeProxyServer.SignIn(username: "someone", password: "s3cret:word")

    /// Builds a `ConnectionProxy` for `server`, wrapping it in TLS for `.httpsConnect`.
    private func makeProxy(
        _ server: FakeProxyServer, kind: ConnectionProxy.Kind,
        signIn: FakeProxyServer.SignIn? = nil,
        certificate: TLSFront.Certificate = .valid, isTrusted: Bool = true
    ) -> ConnectionProxy {
        var port = server.port
        if kind == .httpsConnect {
            do {
                port = try server.tlsPort(certificate: certificate)
            } catch {
                XCTFail("No TLS server: \(error)")
            }
        }
        var proxy = ConnectionProxy(
            kind: kind, host: "127.0.0.1", port: port,
            username: signIn?.username, password: signIn?.password)
        if isTrusted { proxy.testAnchors = [TLSFront.authority] }
        return proxy
    }

    private func makeConnection(
        to host: String = "computer.invalid",
        port: UInt16 = 5900,
        through server: FakeProxyServer,
        kind: ConnectionProxy.Kind,
        signIn: FakeProxyServer.SignIn? = nil,
        attempts: Int = 3,
        timeout: Int = 10
    ) -> TCPConnection {
        TCPConnection(
            host: host, port: port,
            proxy: makeProxy(server, kind: kind, signIn: signIn),
            maxDialAttempts: attempts,
            dialRetryBackoffNanos: 10_000_000,
            connectTimeoutSeconds: timeout)
    }

    /// Connects expecting a ``ConnectionProxyError`` and returns it.
    private func failure(
        _ connection: TCPConnection, file: StaticString = #filePath, line: UInt = #line
    ) async -> ConnectionProxyError? {
        do {
            try await connection.connect()
            await connection.close()
            XCTFail("It connected", file: file, line: line)
            return nil
        } catch {
            XCTAssertTrue(error is ConnectionProxyError, "\(error)", file: file, line: line)
            return error as? ConnectionProxyError
        }
    }

    // MARK: Connecting

    func testAConnectionIsMadeThroughTheProxy() async throws {
        for kind in kinds {
            let server = try FakeProxyServer(.connect(greeting: Data("RFB 003.008\n".utf8)))
            defer { server.close() }
            let connection = makeConnection(through: server, kind: kind)
            try await connection.connect()

            let greeting = try await connection.read(exactly: 12)
            XCTAssertEqual(String(decoding: greeting, as: UTF8.self), "RFB 003.008\n")
            try await connection.send(Data("hello".utf8))
            let echo = try await connection.read(exactly: 5)
            XCTAssertEqual(String(decoding: echo, as: UTF8.self), "hello")
            // The name is for the proxy to look up.
            XCTAssertEqual(server.targets, ["computer.invalid:5900"], "\(kind)")
            // Network.framework reports the proxy as the peer, so remoteEndpointHost()
            // must return nil to avoid sending UDP media to the proxy.
            let peer = await connection.remoteEndpointHost()
            XCTAssertNil(peer)
            await connection.close()
        }
    }

    func testTheProxyIsSignedInTo() async throws {
        for kind in kinds {
            let server = try FakeProxyServer(.connect(greeting: Data("!".utf8)), signIn: signIn)
            defer { server.close() }
            let connection = makeConnection(through: server, kind: kind, signIn: signIn)
            try await connection.connect()
            _ = try await connection.read(exactly: 1)
            XCTAssertEqual(server.signIns, [signIn], "\(kind)")
            await connection.close()
        }
    }

    /// A strict proxy does not take the address without its brackets.
    func testAnIPv6AddressIsWrittenAsEachKindOfProxyWantsIt() async throws {
        let bytes = "ipv6:20010db8000000000000000000000001:5900"
        for host in ["2001:db8::1", "[2001:db8::1]"] {
            for (kind, expected) in [
                (ConnectionProxy.Kind.httpConnect, "[2001:db8::1]:5900"),
                (.httpsConnect, "[2001:db8::1]:5900"), (.socks5, bytes),
            ] {
                let server = try FakeProxyServer(.connect(greeting: Data("!".utf8)))
                defer { server.close() }
                let connection = makeConnection(to: host, through: server, kind: kind)
                try await connection.connect()
                XCTAssertEqual(server.targets, [expected], "\(host) \(kind)")
                await connection.close()
            }
        }
    }

    func testASessionIsSignedInToThroughTheProxy() async throws {
        for kind in kinds {
            let server = try FakeProxyServer(
                .connect(greeting: ServerScript.signIn(), echoes: false))
            defer { server.close() }
            let session = TransportSession(
                host: "computer.invalid", port: 5900, password: "",
                connection: makeConnection(through: server, kind: kind))
            try await session.connect()
            XCTAssertEqual(server.targets, ["computer.invalid:5900"], "\(kind)")
            await session.disconnect()
        }
    }

    /// Verifies that fragmented SOCKS5 replies are reassembled across every
    /// possible split point, including the boundary before the server's banner.
    func testAnAnswerThatArrivesInPartsIsPutTogether() async throws {
        let greeting = Data("RFB 003.008\n".utf8)
        let addresses = [
            Data([1, 1, 2, 3, 4]),
            Data([3, 4]) + Data("here".utf8),
            Data([4]) + Data(repeating: 5, count: 16),
        ]
        for address in addresses {
            for length in 1..<(5 + address.count + greeting.count) {
                let server = try FakeProxyServer(
                    .connect(greeting: greeting), signIn: signIn,
                    pieceLength: length, boundAddress: address)
                defer { server.close() }
                let connection = makeConnection(through: server, kind: .socks5, signIn: signIn)
                try await connection.connect()
                let said = try await connection.read(exactly: greeting.count)
                XCTAssertEqual(said, greeting, "\(address.count) \(length)")
                try await connection.send(Data("hello".utf8))
                let echo = try await connection.read(exactly: 5)
                XCTAssertEqual(echo, Data("hello".utf8), "\(address.count) \(length)")
                await connection.close()
            }
        }
    }

    func testAnHTTPAnswerThatArrivesInPartsIsPutTogether() async throws {
        let greeting = Data("\r\n\r\nRFB 003.008\n".utf8)
        let answers = [
            "HTTP/1.0 200 OK\r\n\r\n",
            "HTTP/1.1 204\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n",
            "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early\r\nA: b\r\n\r\nHTTP/1.1 200 \r\n\r\n",
        ]
        for answer in answers {
            for length in 1...(answer.utf8.count + greeting.count) {
                let server = try FakeProxyServer(
                    .connect(greeting: greeting), pieceLength: length, httpAnswer: answer)
                defer { server.close() }
                let connection = makeConnection(through: server, kind: .httpConnect)
                try await connection.connect()
                let said = try await connection.read(exactly: greeting.count)
                XCTAssertEqual(said, greeting, "\(answer) \(length)")
                try await connection.send(Data("hello".utf8))
                let echo = try await connection.read(exactly: 5)
                XCTAssertEqual(echo, Data("hello".utf8), "\(answer) \(length)")
                await connection.close()
            }
        }
    }

    func testWhatAnHTTPProxyIsAsked() async throws {
        let signIn = FakeProxyServer.SignIn(username: "j\u{f6}rg", password: "a:b")
        for (host, target, credentials) in [
            ("computer.invalid", "computer.invalid:5900", nil),
            ("2001:db8::1", "[2001:db8::1]:5900", nil),
            ("b\u{fc}cher.invalid", "xn--bcher-kva.invalid:5900", signIn),
        ] {
            let server = try FakeProxyServer(.connect(greeting: Data()), signIn: credentials)
            defer { server.close() }
            let connection = makeConnection(
                to: host, through: server, kind: .httpConnect, signIn: credentials)
            try await connection.connect()
            let authorization = credentials == nil
                ? "" : "Proxy-Authorization: Basic asO2cmc6YTpi\r\n"
            XCTAssertEqual(server.requests, [
                "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\(authorization)\r\n",
            ])
            await connection.close()
        }
    }

    /// Local interface addresses are sent to the proxy rather than connected directly.
    func testAnotherAddressOfThisDeviceIsAskedOfTheProxy() async throws {
        guard let address = Self.networkAddress() else {
            throw XCTSkip("This device has no other address")
        }
        for kind in kinds {
            let server = try FakeProxyServer(.connect(greeting: Data()))
            defer { server.close() }
            let connection = makeConnection(to: address, through: server, kind: kind)
            try await connection.connect()
            XCTAssertEqual(server.targets, ["\(address):5900"], "\(kind)")
            await connection.close()
        }
    }

    private static func networkAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let entry = entry?.pointee, let address = entry.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET),
                  entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count),
                nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return String(cString: name)
        }
        return nil
    }

    func testAnIPv4AddressIsSentToASOCKSProxyAsOne() async throws {
        let server = try FakeProxyServer(.connect(greeting: Data()))
        defer { server.close() }
        let connection = makeConnection(to: "192.0.2.1", through: server, kind: .socks5)
        try await connection.connect()
        XCTAssertEqual(server.targets, ["192.0.2.1:5900"])
        await connection.close()
    }

    /// A client-first handler (such as SSH) must not write to the proxy before
    /// the tunnel to the target is established.
    func testHandlersHearNothingUntilTheComputerIsThere() async throws {
        let group = NIOTSEventLoopGroup(loopCount: 1)
        for kind in kinds {
            let server = try FakeProxyServer(
                .connect(greeting: Data("server".utf8)), signIn: signIn)
            defer { server.close() }
            let proxy = makeProxy(server, kind: kind, signIn: signIn)
            let speaker = FirstSpeaker(server)
            let channel = try await proxy.connect(
                NIOTSConnectionBootstrap(group: group),
                toHost: "computer.invalid", port: 22, timeout: .seconds(10)
            ) { channel in
                channel.pipeline.addHandler(speaker).map { channel }
            }
            for _ in 0..<500 where speaker.heard.count < 12 {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(speaker.targetsWhenActive, [["computer.invalid:22"]], "\(kind)")
            XCTAssertEqual(speaker.heard, "serverclient", "\(kind)")
            // The proxy's TLS event must not leak to downstream handlers.
            XCTAssertEqual(speaker.tlsEvents, 0, "\(kind)")
            try await channel.close()
            XCTAssertEqual(speaker.timesInactive, 1, "\(kind)")

            let refusing = try FakeProxyServer(.refuse())
            defer { refusing.close() }
            let unheard = FirstSpeaker(refusing)
            do {
                _ = try await makeProxy(refusing, kind: kind)
                    .connect(
                        NIOTSConnectionBootstrap(group: group),
                        toHost: "computer.invalid", port: 22, timeout: .seconds(10)
                    ) { channel in
                        channel.pipeline.addHandler(unheard).map { channel }
                    }
                XCTFail("It connected")
            } catch {
                XCTAssertEqual(error as? ConnectionProxyError, .computerUnreachable, "\(kind)")
            }
            XCTAssertEqual(unheard.targetsWhenActive, [], "\(kind)")
            XCTAssertEqual(unheard.timesInactive, 0, "\(kind)")
        }
        try await group.shutdownGracefully()
    }

    /// Loopback hosts and localhost names must go through the proxy rather than
    /// connecting directly.
    func testLoopbackAddressesGoThroughTheProxy() async throws {
        let computer = try FakeProxyServer(.staySilent)
        defer { computer.close() }
        let hosts = ["localhost", "computer.localhost", "127.0.0.1", "::1"]
        for kind in kinds {
            let server = try FakeProxyServer(.connect(greeting: Data()))
            defer { server.close() }
            for host in hosts {
                let connection = makeConnection(
                    to: host, port: computer.port, through: server, kind: kind)
                try await connection.connect()
                let peer = await connection.remoteEndpointHost()
                XCTAssertNil(peer, "\(host) \(kind)")
                await connection.close()
            }
            let expected = hosts.map {
                if $0 == "::1" {
                    return kind == .socks5
                        ? "ipv6:00000000000000000000000000000001:\(computer.port)"
                        : "[::1]:\(computer.port)"
                }
                return "\($0):\(computer.port)"
            }
            XCTAssertEqual(server.targets, expected, "\(kind)")
        }
        XCTAssertEqual(computer.connections, 0)
    }

    // MARK: Failing

    /// Rejects hostnames and usernames containing characters that could inject
    /// HTTP headers or alter the request target.
    func testNothingIsSlippedIntoTheRequest() async throws {
        let server = try FakeProxyServer(.connect(greeting: Data()))
        defer { server.close() }
        for host in [
            "", "a\r\nX: y", "a\nb", "a\rb", "a\0b", "a\tb", "a b", "a\u{7f}", "\u{e9} x",
            "a:80", "a/b", "a@b", "a?b", "a#b", "a%41", "192.0.2.1\r\nX: y", "2001:db8::1\n",
            "[2001:db8::1", "\u{e9}\u{3000}x", "\u{e9}..x", "fe80::1%nothing",
        ] {
            for kind in kinds {
                let error = await failure(makeConnection(to: host, through: server, kind: kind))
                XCTAssertEqual(error, .invalidRequest, "\(host.debugDescription) \(kind)")
            }
        }
        let error = await failure(makeConnection(
            through: server, kind: .httpConnect, signIn: .init(username: "a:b", password: "c")))
        XCTAssertEqual(error, .invalidRequest)
        XCTAssertEqual(server.connections, 0)
    }

    func testAnAnswerThatIsNotHTTPFailsAtOnce() async throws {
        let filler = String(repeating: "x", count: HTTPConnectHandshake.maximumLength)
        let interim = "HTTP/1.1 100 Continue\r\n\r\n"
        let answers: [(String, ConnectionProxyError)] = [
            ("\u{5}", .failed),
            ("SSH-2.0-OpenSSH_9.9\r\n", .failed),
            ("HTTP/2 200\r\n\r\n", .failed),
            ("HTTP/1.2 200 OK\r\n\r\n", .failed),
            ("HTTP/1.1  200 OK\r\n\r\n", .failed),
            ("HTTP/1.1 20 OK\r\n\r\n", .failed),
            ("HTTP/1.1 +20 OK\r\n\r\n", .failed),
            ("HTTP/1.1\r\n\r\n", .failed),
            ("\r\n", .failed),
            ("HTTP/1.1 101 Switching Protocols\r\n\r\n", .failed),
            // Unterminated headers, oversized header blocks, and excessive interim responses.
            ("HTTP/1.1 200 OK\r\nA: " + filler, .failed),
            ("HTTP/1.1 200 " + filler, .failed),
            ("HTTP/1.1 200 OK\r\n" + String(repeating: "A: b\r\n", count: 20_000), .failed),
            (String(repeating: interim, count: 4000), .failed),
            // Error status lines without trailing headers or blank line.
            ("HTTP/1.1 407 No\r\n", .signInFailed),
            ("HTTP/1.0 407 No\r\nProxy-Authenticate: Digest realm=\"x\"\r\n\r\n", .signInFailed),
            // Incomplete responses where the proxy stops sending.
            ("HTTP/1.1 200 OK\r\n", .timedOut),
            (interim, .timedOut),
        ]
        for (answer, expected) in answers {
            let server = try FakeProxyServer(.say(Data(answer.utf8)))
            defer { server.close() }
            let error = await failure(makeConnection(
                through: server, kind: .httpConnect, attempts: 1,
                timeout: expected == .timedOut ? 1 : 10))
            XCTAssertEqual(error, expected, answer.prefix(60).debugDescription)
        }
    }

    func testWhatAProxyCannotBeAskedIsNotAsked() async throws {
        let server = try FakeProxyServer(.connect(greeting: Data()))
        defer { server.close() }
        let long = String(repeating: "\u{e9}", count: 128)
        for connection in [
            makeConnection(to: "fe80::1%en0", through: server, kind: .httpConnect),
            makeConnection(to: "fe80::1%en0", through: server, kind: .socks5),
            makeConnection(to: "[fe80::1%en0]", through: server, kind: .socks5),
            makeConnection(to: long, through: server, kind: .socks5),
            makeConnection(
                through: server, kind: .socks5, signIn: .init(username: long, password: "")),
            makeConnection(
                through: server, kind: .socks5, signIn: .init(username: "a", password: long)),
        ] {
            let error = await failure(connection)
            XCTAssertEqual(error, .invalidRequest)
        }
        XCTAssertEqual(server.connections, 0)
    }

    func testAnAnswerThatIsNotSOCKSFailsAtOnce() async throws {
        let answers: [(Data, ConnectionProxyError)] = [
            (Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8), .failed),
            (Data([4]), .failed),
            (Data([5, 9]), .failed),
            // Proxy selects password auth even though it was not offered.
            (Data([5, 2]), .signInFailed),
            (Data([5, 0, 4]), .failed),
            (Data([5, 0, 5, 0, 0, 9]), .failed),
            // Truncated error reply with no bound address/port.
            (Data([5, 0, 5, 5]), .computerUnreachable),
            (Data(repeating: 0xff, count: 1_000_000), .failed),
            // Domain-name address truncated before the declared 255-byte length.
            (Data([5, 0, 5, 0, 0, 3, 255]), .timedOut),
            // Proxy stops responding after method selection.
            (Data([5, 0]), .timedOut),
        ]
        for (answer, expected) in answers {
            let server = try FakeProxyServer(.say(answer))
            defer { server.close() }
            let error = await failure(makeConnection(
                through: server, kind: .socks5, attempts: 1,
                timeout: expected == .timedOut ? 1 : 10))
            XCTAssertEqual(error, expected, "\([UInt8](answer.prefix(8)))")
        }
    }

    func testASignInThatIsNotTakenIsNotTriedAgain() async throws {
        let wrong = FakeProxyServer.SignIn(username: "someone", password: "wrong")
        for kind in kinds {
            let server = try FakeProxyServer(.connect(greeting: Data()), signIn: signIn)
            defer { server.close() }
            let error = await failure(makeConnection(through: server, kind: kind, signIn: wrong))
            XCTAssertEqual(error, .signInFailed, "\(kind)")
            XCTAssertEqual(server.signIns, [wrong], "\(kind)")
        }
    }

    func testAProxyThatWantsASignInWithoutBeingGivenOne() async throws {
        for kind in kinds {
            let server = try FakeProxyServer(.connect(greeting: Data()), signIn: signIn)
            defer { server.close() }
            let error = await failure(makeConnection(through: server, kind: kind))
            XCTAssertEqual(error, .signInFailed, "\(kind)")
            XCTAssertEqual(server.connections, 1, "\(kind)")
        }
    }

    /// SOCKS5 negotiates authentication before credentials are sent, whereas
    /// HTTP CONNECT sends Basic credentials preemptively and still succeeds
    /// when the proxy does not require authentication.
    func testAProxyThatWantsNoSignInConnectsWithOneToo() async throws {
        for (kind, sent) in [
            (ConnectionProxy.Kind.httpConnect, [signIn]), (.httpsConnect, [signIn]), (.socks5, []),
        ] {
            let server = try FakeProxyServer(.connect(greeting: Data()))
            defer { server.close() }
            let connection = makeConnection(through: server, kind: kind, signIn: signIn)
            try await connection.connect()
            XCTAssertEqual(server.signIns, sent, "\(kind)")
            XCTAssertEqual(server.targets, ["computer.invalid:5900"], "\(kind)")
            await connection.close()
        }
    }

    func testAProxyThatTurnsTheConnectionDownSaysSoAtOnce() async throws {
        let clock = ContinuousClock()
        for (status, expected) in [
            (403, ConnectionProxyError.computerUnreachable), (404, .computerUnreachable),
            (500, .computerUnreachable), (502, .computerUnreachable),
            (503, .computerUnreachable), (504, .computerUnreachable),
            (302, .failed), (400, .failed), (405, .failed), (501, .failed),
        ] {
            let server = try FakeProxyServer(.refuse(httpStatus: status))
            defer { server.close() }
            let start = clock.now
            let error = await failure(makeConnection(through: server, kind: .httpConnect))
            XCTAssertEqual(error, expected, "\(status)")
            XCTAssertEqual(server.connections, 1, "\(status)")
            // One attempt alone would run for ten seconds.
            XCTAssertLessThan(clock.now - start, .seconds(8))
        }
        for reply: UInt8 in 1...9 {
            let server = try FakeProxyServer(.refuse(socksReply: reply))
            defer { server.close() }
            let start = clock.now
            let error = await failure(makeConnection(through: server, kind: .socks5))
            XCTAssertEqual(
                error, (2...6).contains(reply) ? .computerUnreachable : .failed, "\(reply)")
            XCTAssertEqual(server.connections, 1, "\(reply)")
            XCTAssertLessThan(clock.now - start, .seconds(8))
        }
    }

    func testAProxyThatHangsUpFailsAtOnce() async throws {
        for kind in kinds {
            let server = try FakeProxyServer(.hangUp)
            defer { server.close() }
            let error = await failure(makeConnection(through: server, kind: kind))
            XCTAssertEqual(error, .failed, "\(kind)")
            XCTAssertEqual(server.connections, 1, "\(kind)")
        }
    }

    func testAProxyThatIsNotThereIsNotReachable() async throws {
        let server = try FakeProxyServer(.hangUp)
        server.close()
        let clock = ContinuousClock()
        for kind in kinds {
            let start = clock.now
            let error = await failure(makeConnection(through: server, kind: kind))
            XCTAssertEqual(error, .proxyUnreachable, "\(kind)")
            XCTAssertLessThan(clock.now - start, .seconds(8))
        }
    }

    func testAProxyThatSaysNothingTimesOut() async throws {
        for kind in kinds {
            let server = try FakeProxyServer(.staySilent)
            defer { server.close() }
            let error = await failure(makeConnection(
                through: server, kind: kind, attempts: 2, timeout: 1))
            XCTAssertEqual(error, .timedOut, "\(kind)")
            XCTAssertEqual(server.connections, 2, "\(kind)")
        }
    }

    // MARK: TLS to the proxy

    /// Verifies that untrusted, expired, or mismatched proxy certificates fail
    /// immediately without sending credentials or waiting for a timeout.
    func testAProxyWithACertificateThatIsNotTrustedIsToldNothing() async throws {
        let clock = ContinuousClock()
        for (certificate, isTrusted) in [
            (TLSFront.Certificate.valid, false), (.wrongName, true), (.expired, true),
        ] {
            let server = try FakeProxyServer(.connect(greeting: Data()), signIn: signIn)
            defer { server.close() }
            let connection = TCPConnection(
                host: "computer.invalid", port: 5900,
                proxy: makeProxy(
                    server, kind: .httpsConnect, signIn: signIn,
                    certificate: certificate, isTrusted: isTrusted))
            let start = clock.now
            let error = await failure(connection)
            XCTAssertEqual(error, .certificateNotTrusted, "\(certificate)")
            XCTAssertEqual(server.connections, 0, "\(certificate)")
            XCTAssertLessThan(clock.now - start, .seconds(8))
        }
    }

    /// Verifies that connecting with `.httpsConnect` to a non-TLS proxy fails immediately.
    func testAProxyThatDoesNotSpeakTLSFailsAtOnce() async throws {
        let clock = ContinuousClock()
        let refusal = Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8)
        for behaviour in [
            FakeProxyServer.Behaviour.say(refusal), .sayAndHangUp(refusal), .sayAndHangUp(Data()),
        ] {
            let server = try FakeProxyServer(behaviour)
            defer { server.close() }
            let start = clock.now
            let error = await failure(TCPConnection(
                host: "computer.invalid", port: 5900,
                proxy: ConnectionProxy(
                    kind: .httpsConnect, host: "127.0.0.1", port: server.port,
                    username: signIn.username, password: signIn.password)))
            XCTAssertEqual(error, .failed, "\(behaviour)")
            XCTAssertEqual(server.connections, 1, "\(behaviour)")
            XCTAssertEqual(server.signIns, [], "\(behaviour)")
            XCTAssertLessThan(clock.now - start, .seconds(8))
        }
    }

    func testAProxyThatNeverAnswersTheTLSHandshakeTimesOut() async throws {
        let server = try FakeProxyServer(.staySilent)
        defer { server.close() }
        let error = await failure(TCPConnection(
            host: "computer.invalid", port: 5900,
            proxy: ConnectionProxy(kind: .httpsConnect, host: "127.0.0.1", port: server.port),
            maxDialAttempts: 1, dialRetryBackoffNanos: 0, connectTimeoutSeconds: 1))
        XCTAssertEqual(error, .timedOut)
    }

    // MARK: What an error means

    func testWhatMayStillPassIsNotAFailureYet() {
        XCTAssertNil(ConnectionProxyError(waiting: .posix(.ENETDOWN)))
    }

    func testAProxyWhoseNameIsNotKnownIsNotReachable() {
        let noSuchRecord = NWError.dns(DNSServiceErrorType(kDNSServiceErr_NoSuchRecord))
        let noAnswer = NWError.dns(DNSServiceErrorType(kDNSServiceErr_Timeout))
        XCTAssertEqual(
            ConnectionProxyError(waiting: noSuchRecord), .proxyUnreachable)
        // The network may only be coming up.
        XCTAssertNil(ConnectionProxyError(waiting: noAnswer))
        XCTAssertEqual(
            ConnectionProxyError(
                ChannelError.connectTimeout(.seconds(10)), waiting: noAnswer),
            .proxyUnreachable)
    }

    func testThePasswordIsNotPrinted() {
        let proxy = ConnectionProxy(
            kind: .socks5, host: "proxy.example", port: 1080,
            username: "someone", password: "s3cret")
        var dumped = ""
        dump(proxy, to: &dumped)
        for text in ["\(proxy)", String(reflecting: proxy), "\([proxy])", dumped] {
            XCTAssertFalse(text.contains("s3cret"), text)
            XCTAssertFalse(text.contains("someone"), text)
            XCTAssertTrue(text.contains("proxy.example"), text)
        }
    }
}

/// Test handler that writes immediately on `channelActive` and records all
/// inbound text.
private final class FirstSpeaker: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let server: FakeProxyServer
    private let lock = NSLock()
    private var targets: [[String]] = []
    private var text = ""
    private var inactive = 0
    private var tls = 0

    init(_ server: FakeProxyServer) { self.server = server }

    /// Snapshot of targets recorded by the fake proxy each time `channelActive` fired.
    var targetsWhenActive: [[String]] { lock.withLock { targets } }
    var heard: String { lock.withLock { text } }
    var timesInactive: Int { lock.withLock { inactive } }
    var tlsEvents: Int { lock.withLock { tls } }

    func channelActive(context: ChannelHandlerContext) {
        lock.withLock { targets.append(Array(Set(server.targets))) }
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "client")), promise: nil)
    }

    func channelRead(context _: ChannelHandlerContext, data: NIOAny) {
        lock.withLock { text += String(buffer: unwrapInboundIn(data)) }
    }

    func channelInactive(context _: ChannelHandlerContext) {
        lock.withLock { inactive += 1 }
    }

    func userInboundEventTriggered(context _: ChannelHandlerContext, event: Any) {
        if event is TLSUserEvent { lock.withLock { tls += 1 } }
    }
}
