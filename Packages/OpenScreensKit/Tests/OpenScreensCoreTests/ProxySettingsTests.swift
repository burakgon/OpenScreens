import Foundation
import Testing
@testable import OpenScreensCore

@Suite struct ProxySettingsTests {
    private let stamp = Date(timeIntervalSince1970: 1_800_000_000)

    private func fields(_ value: some Encodable) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private func decode(_ json: String) throws -> ProxySettings {
        try JSONDecoder().decode(ProxySettings.self, from: Data(json.utf8))
    }

    @Test(arguments: [
        ProxySettings(kind: .http, host: "proxy.example"),
        ProxySettings(kind: .socks5, host: "10.0.0.1", port: 9050, username: "me"),
        // Turned off, with what was filled in kept for the next time.
        ProxySettings(kind: .off, host: "proxy.example", port: 3128),
    ])
    func aProxySurvivesSaving(_ proxy: ProxySettings) throws {
        var computer = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        computer.proxy = proxy
        let document = LibraryDocument(computers: [computer])
        let decoded = try LibraryDocument.decode(document.encoded())
        #expect(decoded == document)
        #expect(decoded.computers.first?.proxy == proxy)
    }

    @Test func aComputerWithoutAProxyIsWrittenAsItWasBefore() throws {
        var computer = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        #expect(try fields(computer)["proxy"] == nil)
        computer.proxy = ProxySettings(kind: .http, host: "proxy.example")
        #expect(try fields(computer)["proxy"] != nil)
        computer.proxy = ProxySettings()
        #expect(try fields(computer)["proxy"] == nil)
    }

    @Test func aRecordFromBeforeThereWereProxiesHasNone() throws {
        let json = #"{"id":"6B0E7D52-9E8A-4C43-9B76-3C3D2E9E5F10","host":"h"}"#
        let computer = try JSONDecoder().decode(Computer.self, from: Data(json.utf8))
        #expect(computer.proxy == ProxySettings())
        #expect(!computer.proxy.isEnabled)
    }

    @Test func whatIsMissingTakesItsDefault() throws {
        #expect(try decode("{}") == ProxySettings())
        #expect(try decode(#"{"kind":"socks5","host":"p","somethingNew":1}"#)
            == ProxySettings(kind: .socks5, host: "p"))
    }

    @Test func aKindFromANewerVersionIsNotTakenForOff() throws {
        var proxy = try decode(#"{"kind":"masque","host":"proxy.example","port":443}"#)
        #expect(proxy.kind == .unsupported)
        #expect(proxy.isEnabled)
        #expect(!proxy.isValid)

        // It is handed on as it came, also when something else is changed
        // or a picker sets it to what it already is.
        proxy.username = "me"
        proxy.kind = .unsupported
        #expect(try fields(proxy)["kind"] as? String == "masque")
        var computer = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        computer.proxy = proxy
        #expect(try LibraryDocument.decode(LibraryDocument(computers: [computer]).encoded())
            .computers.first?.proxy == proxy)

        proxy.kind = .http
        #expect(proxy.isValid)
        #expect(try fields(proxy)["kind"] as? String == "http")
    }

    @Test func onlyKindsThatWorkAreOffered() {
        #expect(ProxyKind.allCases == [.off, .http, .socks5])
        #expect(ProxyKind.allCases.map(\.title) == ["Off", "HTTP CONNECT", "SOCKS5"])
    }

    @Test func thePortFollowsTheKindUntilItIsSet() {
        var proxy = ProxySettings(kind: .http, host: "p")
        #expect(proxy.effectivePort == 8080)
        proxy.kind = .socks5
        #expect(proxy.effectivePort == 1080)
        proxy.port = 9050
        proxy.kind = .http
        #expect(proxy.effectivePort == 9050)
        #expect(ProxySettings().effectivePort == nil)
    }

    @Test func aProxyNeedsAnAddressAndAPortThatExists() {
        #expect(ProxySettings(kind: .http, host: " proxy.example\n").trimmedHost == "proxy.example")
        #expect(ProxySettings(kind: .http, host: "p").isValid)
        #expect(!ProxySettings(kind: .http, host: "  ").isValid)
        #expect(!ProxySettings(kind: .off, host: "p", port: 8080).isValid)
        for (port, isValid) in [(-1, false), (0, false), (1, true), (65535, true), (65536, false)] {
            #expect(ProxySettings(kind: .socks5, host: "p", port: port).isValid == isValid)
        }
    }

    /// A version that knows no proxies hands a computer on without its
    /// proxy, dated as it found it.
    @Test func aCopyThatDoesNotKnowOfTheProxyDoesNotRemoveIt() {
        let without = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        var with = without
        with.proxy = ProxySettings(kind: .http, host: "proxy.example")

        let resolved = Computer.resolve(with, without)
        #expect(resolved.proxy == with.proxy)
        #expect(resolved.modifiedAt > stamp)
        #expect(Computer.resolve(without, with) == resolved)
        #expect(Computer.resolve(resolved, without) == resolved)
    }

    @Test func aProxyThatWasTakenAwayStaysAway() {
        var with = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        with.proxy = ProxySettings(kind: .http, host: "proxy.example")
        var cleared = with
        cleared.proxy = ProxySettings()
        cleared.modifiedAt = stamp.addingTimeInterval(1)
        #expect(Computer.resolve(with, cleared) == cleared)
        #expect(Computer.resolve(cleared, with) == cleared)
    }

    @Test func theProxyPasswordIsKeptApartAndForgottenWithTheComputer() throws {
        let storage = InMemorySecretStorage()
        let credentials = CredentialStore(storage: storage)
        let computer = UUID()

        try credentials.setPassword("for the proxy", for: computer, kind: .proxy)
        #expect(storage.accounts() == ["computer.\(computer.uuidString).proxy"])
        #expect(credentials.password(for: computer, kind: .proxy) == "for the proxy")
        #expect(credentials.password(for: computer) == nil)
        #expect(credentials.password(for: computer, kind: .ssh) == nil)
        #expect(credentials.mayHavePassword(for: computer))

        credentials.deleteAll(for: computer)
        #expect(storage.accounts().isEmpty)
        #expect(!credentials.mayHavePassword(for: computer))
    }
}
