import Foundation
import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// Tests for validating and normalizing proxy settings in `ProxyDraft`.
@Suite struct ProxyDraftTests {
    private func draft(_ kind: ProxyKind, host: String = "proxy.example", port: String = "") -> ProxyDraft {
        var draft = ProxyDraft(ProxySettings(kind: kind, host: host))
        draft.portText = port
        return draft
    }

    @Test func anEmptyPortIsLeftToTheKind() throws {
        for port in ["", "  "] {
            let result = try #require(draft(.socks5, port: port).result)
            #expect(result.port == nil)
            #expect(result.effectivePort == 1080)
        }
    }

    @Test func aPortIsReadAsItWasTyped() {
        #expect(draft(.http, port: " 3128 ").result?.port == 3128)
        #expect(ProxyDraft(ProxySettings(kind: .http, host: "a", port: 3128)).portText == "3128")
    }

    @Test(arguments: ["0", "65536", "-1", "80a", "3 128", "99999999999999999999"])
    func aWrongPortIsNotSaved(_ port: String) {
        let draft = draft(.http, port: port)
        #expect(!draft.isPortValid)
        #expect(draft.result == nil)
    }

    @Test func aProxyNeedsAnAddress() {
        #expect(draft(.http, host: "").result == nil)
        #expect(draft(.socks5, host: "  ").result == nil)
    }

    @Test func spaceAroundTheAddressAndUserNameIsLeftOut() {
        let draft = ProxyDraft(ProxySettings(kind: .http, host: " proxy.example ", username: " me "))
        #expect(draft.result == ProxySettings(kind: .http, host: "proxy.example", username: "me"))
    }

    /// A disabled proxy does not block saving, and invalid port text does not
    /// overwrite the previously stored port.
    @Test func aProxyThatIsOffIsNoObstacle() {
        #expect(ProxyDraft(ProxySettings()).result == ProxySettings())
        var draft = ProxyDraft(ProxySettings(kind: .off, host: "proxy.example", port: 3128))
        draft.portText = "wrong"
        #expect(draft.result == ProxySettings(kind: .off, host: "proxy.example", port: 3128))
    }

    @Test func aKindFromANewerVersionIsKeptAsItIs() throws {
        let settings = try JSONDecoder().decode(
            ProxySettings.self, from: Data(#"{"kind":"future","host":" somewhere ","port":70000}"#.utf8))
        let draft = ProxyDraft(settings)
        #expect(!draft.hasFields)
        #expect(draft.result == settings)
    }
}
