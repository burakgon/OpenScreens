import CoreGraphics
import Foundation
import OpenScreensCore
import RFBTestServer
import Testing
@testable import OpenScreensUI

/// Runs the connection check against the loopback test server.
@Suite(.serialized)
struct ConnectionCheckTests {

    private func makeModel() throws -> AppModel {
        // Named by a path in the temporary directory: a plain name would
        // become a file in ~/Library/Preferences for every run.
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        return AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: defaults),
            credentials: CredentialStore(storage: InMemorySecretStorage()))
    }

    /// A check of a computer added for `server`, quick enough for a test.
    private func check(
        port: UInt16, in model: AppModel, kind: ComputerKind = .other
    ) -> ConnectionCheck {
        let computer = model.library.add(Computer(
            name: "Test", host: "127.0.0.1", port: Int(port), kind: kind,
            settings: .defaults(for: kind)))
        return ConnectionCheck(
            computer: computer, sessions: model.sessions, library: model.library,
            patience: { _ in .seconds(10) }, measuring: .milliseconds(200))
    }

    private func works(_ outcome: ConnectionCheck.Outcome?) -> Bool {
        if case .works = outcome { true } else { false }
    }

    @Test func everyModeOfAServerThatDrawsShowsTheScreen() async throws {
        let server = RFBTestServer(image: try #require(DemoDesktop.testCard()))
        let port = try await server.start()
        defer { server.stop() }
        let model = try makeModel()
        let check = check(port: port, in: model)

        await check.run()

        #expect(check.trials.map(\.title) == [
            "Standard, Millions of Colours", "Standard, Thousands of Colours",
            "Full Quality, Millions of Colours", "Full Quality, Thousands of Colours",
        ])
        for trial in check.trials {
            #expect(works(check.outcomes[trial.id]), "\(trial.title): \(String(describing: check.outcomes[trial.id]))")
        }
        #expect(check.recommendation?.title == "Standard, Millions of Colours")
        #expect(check.isInUse(try #require(check.recommendation)))
        #expect(check.interruption == nil)
        #expect(!check.isRunning)
        // The tries were sessions of their own: no window, and nothing
        // written to the computer.
        #expect(model.sessions.sessions.isEmpty)
        #expect(model.library.computer(check.computer.id)?.lastConnectedAt == nil)
    }

    /// The point of the check: a mode that connects and stays black is
    /// told apart from one that shows the screen, and is not offered.
    @Test func aModeWhosePicturesCannotBeDrawnIsNotRecommended() async throws {
        let server = RFBTestServer(
            image: try #require(DemoDesktop.testCard()),
            configuration: .init(sendsUndrawableTight: true))
        let port = try await server.start()
        defer { server.stop() }
        let model = try makeModel()
        let check = check(port: port, in: model)

        await check.run()

        for trial in check.trials where trial.quality == .standard {
            guard case .noPicture(let reason) = check.outcomes[trial.id] else {
                Issue.record("\(trial.title): \(String(describing: check.outcomes[trial.id]))")
                continue
            }
            #expect(reason.hasPrefix("Fell back to Full Quality: pictures sent as Tight could not be drawn"))
        }
        let recommendation = try #require(check.recommendation)
        #expect(recommendation.title == "Full Quality, Millions of Colours")
        #expect(model.library.computer(check.computer.id)?.settings.quality == .standard)

        check.use(recommendation)
        #expect(model.library.computer(check.computer.id)?.settings.quality == .fullQuality)
        #expect(check.isInUse(recommendation))
    }

    @Test func aComputerWithoutItsPasswordStopsTheCheck() async throws {
        let server = RFBTestServer(
            image: try #require(DemoDesktop.testCard()),
            configuration: .init(password: "s3cret"))
        let port = try await server.start()
        defer { server.stop() }
        let model = try makeModel()
        let check = check(port: port, in: model)

        await check.run()

        #expect(check.interruption?.contains("save its password") == true)
        #expect(check.recommendation == nil)
        #expect(check.trials.allSatisfy { check.outcomes[$0.id] == .waiting || check.outcomes[$0.id] == nil })
    }

    /// High Performance needs a Mac and travels over UDP, which a tunnel
    /// does not carry; Colours is tried only where it is used.
    @Test func eachComputerIsTriedInTheModesItCanUse() {
        var mac = Computer(name: "Mac", host: "mac.local", kind: .mac)
        #expect(ConnectionCheck.trials(for: mac).map(\.title) == [
            "High Performance", "Standard",
            "Full Quality, Millions of Colours", "Full Quality, Thousands of Colours",
        ])
        mac.ssh.isEnabled = true
        #expect(ConnectionCheck.trials(for: mac).first?.title == "Standard")

        let linux = Computer(name: "Linux", host: "linux.local", kind: .linux)
        #expect(ConnectionCheck.trials(for: linux).map(\.title) == [
            "Standard, Millions of Colours", "Standard, Thousands of Colours",
            "Full Quality, Millions of Colours", "Full Quality, Thousands of Colours",
        ])
    }
}
