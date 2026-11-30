import Foundation
import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// The connection check against a real Mac, printed as a table: which modes
/// show its screen, how soon, and with how much data.
///
///     VNC_TEST_HOST=... VNC_TEST_USERNAME=... VNC_TEST_PASSWORD='...' \
///       swift test --package-path Packages/OpenScreensKit --filter ConnectionCheckLiveTests
///
/// `VNC_TEST_PORT` picks a port other than 5900. These are the variables
/// the engine's live tests read. Without `VNC_TEST_HOST` the test is skipped.
/// It connects only to watch, and leaves the Mac's displays as they are.
@Suite(.serialized)
struct ConnectionCheckLiveTests {

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VNC_TEST_HOST"]?.isEmpty == false))
    func aRealMacShowsItsScreenInSomeMode() async throws {
        let environment = ProcessInfo.processInfo.environment
        let host = try #require(environment["VNC_TEST_HOST"])
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let model = AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: try #require(UserDefaults(suiteName: suite))),
            credentials: CredentialStore(storage: InMemorySecretStorage()))

        var computer = Computer(
            name: host, host: host,
            port: Int(environment["VNC_TEST_PORT"] ?? "") ?? Computer.defaultPort,
            username: environment["VNC_TEST_USERNAME"], kind: .mac)
        // The first connection only has to be made, and is made the way the
        // check makes its own: watching, with the displays left alone.
        computer.settings.quality = .standard
        computer.settings.resolution = .remote
        computer.settings.observeOnly = true
        computer.settings.sharedClipboard = false
        computer.settings.remoteAudio = false
        computer = model.library.add(computer)
        if let password = environment["VNC_TEST_PASSWORD"] {
            try model.credentials.setPassword(password, for: computer.id)
        }

        // A Mac that protects its screen sharing with a key or certificate
        // asks for it to be trusted once, as the user is asked.
        let first = model.sessions.open(computer)
        first.start()
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline, first.phase != .connected {
            switch first.phase {
            case .awaitingHostKey: first.answerHostKey(trust: true)
            case .awaitingCredentials, .failed: break
            default: break
            }
            if case .failed(let message) = first.phase {
                Issue.record("Could not connect: \(message)")
                return
            }
            if case .awaitingCredentials = first.phase {
                Issue.record("The user name or password was not accepted.")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(first.phase == .connected)
        model.sessions.close(first)
        try await Task.sleep(for: .seconds(1))

        let check = ConnectionCheck(computer: computer, model: model)
        await check.run()

        for trial in check.trials {
            print("CHECK \(trial.title): \(Self.describe(check.outcomes[trial.id]))")
        }
        #expect(check.interruption == nil)
        #expect(check.recommendation != nil)
    }

    private static func describe(_ outcome: ConnectionCheck.Outcome?) -> String {
        switch outcome {
        case .works(let firstPicture, let kilobitsPerSecond)?:
            "works, first picture after \(firstPicture), then "
                + (kilobitsPerSecond.map { "\(Int($0.rounded())) kbps" } ?? "no data rate")
        case .noPicture(let reason)?:
            "no picture: \(reason)"
        case .failed(let reason)?:
            "failed: \(reason)"
        case .waiting?, .trying?, nil:
            "not tried"
        }
    }
}
