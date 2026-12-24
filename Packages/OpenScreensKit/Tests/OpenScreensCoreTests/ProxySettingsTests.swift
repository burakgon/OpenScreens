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
        ProxySettings(kind: .https, host: "proxy.example"),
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

    @Test func aComputerThatNeverHadAProxyIsWrittenAsItWasBefore() throws {
        var computer = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        let before = try LibraryDocument(computers: [computer]).encoded()
        #expect(try fields(computer)["proxy"] == nil)
        // Re-assigning the default (off) proxy does not mark knownProxy as set.
        computer.proxy = ProxySettings()
        #expect(try LibraryDocument(computers: [computer]).encoded() == before)
        #expect(try LibraryDocument.decode(before).encoded() == before)
    }

    @Test func aProxyThatWasTakenAwayIsWrittenAsOff() throws {
        var computer = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        computer.proxy = ProxySettings(kind: .http, host: "proxy.example")
        computer.proxy = ProxySettings()
        let proxy = try #require(try fields(computer)["proxy"] as? [String: Any])
        #expect(proxy["kind"] as? String == "off")
        #expect(!computer.proxy.isEnabled)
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
        #expect(ProxyKind.allCases == [.off, .http, .https, .socks5])
        #expect(ProxyKind.allCases.map(\.title) == ["Off", "HTTP CONNECT", "HTTPS CONNECT", "SOCKS5"])
    }

    @Test func thePortFollowsTheKindUntilItIsSet() {
        var proxy = ProxySettings(kind: .http, host: "p")
        #expect(proxy.effectivePort == 8080)
        proxy.kind = .https
        #expect(proxy.effectivePort == 443)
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

    /// Returns a copy of `computer` round-tripped as written by a version without proxy support.
    private func olderCopy(_ computer: Computer, modifiedAt: Date? = nil) throws -> Computer {
        try LibraryDocument.decoder().decode(Computer.self, from: asWrittenBeforeProxies(
            LibraryDocument.encoder().encode(computer), modifiedAt: modifiedAt))
    }

    /// Older versions preserve `modifiedAt` on untouched records and update it on edits.
    /// In both cases, merging must keep the existing proxy settings.
    @Test(arguments: [0.0, 50.0])
    func anOlderVersionDoesNotRemoveTheProxy(savedAfter delay: TimeInterval) throws {
        var with = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        with.proxy = ProxySettings(kind: .http, host: "proxy.example")
        let without = try olderCopy(with, modifiedAt: stamp.addingTimeInterval(delay))
        #expect(!without.proxy.isEnabled)

        let resolved = Computer.resolve(with, without)
        #expect(resolved.proxy == with.proxy)
        #expect(resolved.modifiedAt > without.modifiedAt)
        #expect(Computer.resolve(without, with) == resolved)
        #expect(Computer.resolve(resolved, without) == resolved)
    }

    @Test func aProxyThatWasTurnedOffStaysOff() throws {
        var on = LibraryFixtures.computer("Studio", modifiedAt: stamp)
        on.proxy = ProxySettings(kind: .http, host: "proxy.example")
        var off = on
        off.proxy = ProxySettings()
        off.modifiedAt = stamp.addingTimeInterval(1)
        let renamed = try olderCopy(off, modifiedAt: stamp.addingTimeInterval(2))

        for merged in [Computer.resolve(on, off), Computer.resolve(off, on)] {
            #expect(merged == off)
            let again = Computer.resolve(merged, renamed)
            #expect(!again.proxy.isEnabled)
            // A stale copy arriving later must not restore the disabled proxy.
            #expect(!Computer.resolve(again, on).proxy.isEnabled)
        }
    }

    /// Replacing an existing computer with a newly constructed one that omits proxy settings
    /// explicitly clears the proxy.
    @Test @MainActor func aComputerReplacedByOneWithoutAProxyHasNone() {
        let store = LibraryStore(fileURL: nil, backupsDirectory: nil)
        let studio = store.add(Computer(
            name: "Studio", host: "studio.local", proxy: ProxySettings(kind: .http, host: "proxy.example")))
        let before = store.document
        store.update(Computer(id: studio.id, name: "Studio", host: "studio.local"))
        store.merge(before)
        #expect(store.computer(studio.id)?.proxy == ProxySettings())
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
