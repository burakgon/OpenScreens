import Network
import XCTest
@testable import RFBTransport
import RFBProtocol

final class ConnectionProxyTests: XCTestCase {
    private let kinds = ConnectionProxy.Kind.allCases
    private let signIn = FakeProxyServer.SignIn(username: "someone", password: "s3cret:word")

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
            proxy: ConnectionProxy(
                kind: kind, host: "127.0.0.1", port: server.port,
                username: signIn?.username, password: signIn?.password),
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
                (ConnectionProxy.Kind.httpConnect, "[2001:db8::1]:5900"), (.socks5, bytes),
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

    // MARK: Failing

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

    /// Only an HTTP proxy lets it be known that this is what was missing.
    func testAProxyThatWantsASignInWithoutBeingGivenOne() async throws {
        for (kind, expected) in [
            (ConnectionProxy.Kind.httpConnect, ConnectionProxyError.signInFailed),
            (.socks5, .failed),
        ] {
            let server = try FakeProxyServer(.connect(greeting: Data()), signIn: signIn)
            defer { server.close() }
            let error = await failure(makeConnection(through: server, kind: kind))
            XCTAssertEqual(error, expected, "\(kind)")
            XCTAssertEqual(server.connections, 1, "\(kind)")
        }
    }

    func testAProxyThatTurnsTheConnectionDownSaysSoAtOnce() async throws {
        let clock = ContinuousClock()
        for status in [403, 502, 503, 504] {
            let server = try FakeProxyServer(.refuse(httpStatus: status))
            defer { server.close() }
            let start = clock.now
            let error = await failure(makeConnection(through: server, kind: .httpConnect))
            XCTAssertEqual(error, .computerUnreachable, "\(status)")
            XCTAssertEqual(server.connections, 1, "\(status)")
            // One attempt alone would run for ten seconds.
            XCTAssertLessThan(clock.now - start, .seconds(8))
        }
        for reply: UInt8 in [1, 2, 4, 5] {
            let server = try FakeProxyServer(.refuse(socksReply: reply))
            defer { server.close() }
            let start = clock.now
            let error = await failure(makeConnection(through: server, kind: .socks5))
            XCTAssertEqual(error, .failed, "\(reply)")
            XCTAssertEqual(server.connections, 1, "\(reply)")
            XCTAssertLessThan(clock.now - start, .seconds(8))
        }
    }

    func testAnHTTPProxyThatHangsUpFailsAtOnce() async throws {
        let server = try FakeProxyServer(.hangUp)
        defer { server.close() }
        let error = await failure(makeConnection(through: server, kind: .httpConnect))
        XCTAssertEqual(error, .failed)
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

    /// The computer could be reached without the proxy here: names that end
    /// in `.localhost` are this device, and unlike `localhost` itself they
    /// are asked of the proxy.
    func testNoConnectionIsMadeAroundTheProxy() async throws {
        let computer = try FakeProxyServer(.staySilent)
        defer { computer.close() }
        for kind in kinds {
            let refusing = try FakeProxyServer(.refuse())
            defer { refusing.close() }
            _ = await failure(makeConnection(
                to: "computer.localhost", port: computer.port, through: refusing, kind: kind))
            XCTAssertEqual(refusing.targets, ["computer.localhost:\(computer.port)"])

            let gone = try FakeProxyServer(.hangUp)
            gone.close()
            _ = await failure(makeConnection(
                to: "computer.localhost", port: computer.port, through: gone, kind: kind))
        }
        XCTAssertEqual(computer.connections, 0)
    }

    // MARK: What an error means

    func testWhatMayStillPassIsNotAFailureYet() {
        for kind in kinds {
            XCTAssertNil(ConnectionProxyError(waiting: .posix(.ENETDOWN), through: kind))
        }
        // Not seen from a SOCKS proxy, so nothing is made of it.
        XCTAssertNil(ConnectionProxyError(waiting: .posix(.ENOTCONN), through: .socks5))
        XCTAssertEqual(ConnectionProxyError(NWError.posix(.ENOTCONN), through: .socks5), .failed)
    }

    func testAProxyWhoseNameIsNotKnownIsNotReachable() {
        let noSuchRecord = NWError.dns(DNSServiceErrorType(kDNSServiceErr_NoSuchRecord))
        let noAnswer = NWError.dns(DNSServiceErrorType(kDNSServiceErr_Timeout))
        XCTAssertEqual(
            ConnectionProxyError(waiting: noSuchRecord, through: .socks5), .proxyUnreachable)
        // The network may only be coming up.
        XCTAssertNil(ConnectionProxyError(waiting: noAnswer, through: .socks5))
        XCTAssertEqual(
            TCPConnection.proxyDialError(
                POSIXError(.ECANCELED), waiting: noAnswer, through: .socks5),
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
