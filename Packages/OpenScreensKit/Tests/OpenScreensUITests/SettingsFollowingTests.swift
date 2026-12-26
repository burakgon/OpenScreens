import Foundation
import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// What the app does as its settings are changed.
@Suite(.timeLimit(.minutes(1)))
struct SettingsFollowingTests {

    /// Never answers, as Tailscale while it waits for its server.
    private actor SilentSource: TailscaleSource {
        private(set) var isAsked = false

        func devices() async throws -> [TailscaleDevice] {
            isAsked = true
            try await Task.sleep(for: .seconds(60))
            return []
        }
    }

    /// A change made while Tailscale was being asked was put into effect
    /// when it had answered, which could take ten seconds.
    @Test func aChangeDoesNotWaitForTailscaleToAnswer() async throws {
        let source = SilentSource()
        let model = try SessionTesting.model(tailscale: TailscaleDirectory(source: { source }))
        defer { model.resignActive() }
        model.isLibraryVisible = false
        #expect(model.sync.isEnabled)

        model.settings.showsNearbyComputers = false
        model.settings.tailnet = "example.com"
        let deadline = ContinuousClock.now + .seconds(20)
        while await !source.isAsked, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await source.isAsked)

        model.settings.syncsWithICloud = false
        #expect(await SessionTesting.waitUntil(timeout: .seconds(5)) { !model.sync.isEnabled })
    }

    /// An iPhone or iPad asks about the local network as soon as an app
    /// looks for computers there, and that is for when somebody goes to look.
    @Test func theLocalNetworkIsLeftAloneUntilSomebodyLooks() throws {
        let model = try SessionTesting.model(tailscale: TailscaleDirectory(source: { nil }))
        defer { model.resignActive() }
        model.settings.showsNearbyComputers = true
        #expect(!AppModel.looksNearby(model.settings, asksFirst: true))
        #expect(AppModel.looksNearby(model.settings, asksFirst: false))

        model.lookNearby()
        #expect(AppModel.looksNearby(model.settings, asksFirst: true))
        model.settings.showsNearbyComputers = false
        #expect(!AppModel.looksNearby(model.settings, asksFirst: true))
        #expect(!AppModel.looksNearby(model.settings, asksFirst: false))
    }

    /// Whoever refused the app their network was not told that this is why a
    /// computer on it does not answer. Only looking finds that out. A
    /// computer somewhere else is no reason to look, and to be asked.
    @Test(arguments: [
        ("mac.local", "", true), ("192.168.1.42", "", true), ("example.com", "", false),
        ("studio.tail1234.ts.net", "", false),
        // With a tunnel it is the SSH server that did not answer.
        ("192.168.1.42", "example.com", false), ("example.com", "10.0.0.7", true),
    ])
    func aComputerThatDoesNotAnswerIsAReasonToLook(host: String, tunnel: String, looks: Bool) throws {
        let model = try SessionTesting.model(tailscale: TailscaleDirectory(source: { nil }))
        defer { model.resignActive() }
        var computer = Computer(name: "Mac", host: host, kind: .mac)
        computer.ssh.isEnabled = !tunnel.isEmpty
        computer.ssh.host = tunnel
        model.couldNotReach(computer)
        #expect(model.settings.hasLookedNearby == looks)
    }

    /// The first look at the settings was taken for the state the model was
    /// built with, whatever had been changed before it.
    @Test func aChangeMadeAtOnceIsNotMissed() async throws {
        let model = try SessionTesting.model(tailscale: TailscaleDirectory(source: { nil }))
        defer { model.resignActive() }
        #expect(model.sync.isEnabled)
        model.settings.showsNearbyComputers = false
        model.settings.syncsWithICloud = false
        #expect(await SessionTesting.waitUntil(timeout: .seconds(5)) { !model.sync.isEnabled })
    }
}
