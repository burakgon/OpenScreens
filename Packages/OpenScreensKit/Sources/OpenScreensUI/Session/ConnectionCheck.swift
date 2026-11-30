import Foundation
import Observation
import OpenScreensCore

/// Connects to a saved computer once in each mode it offers, one after
/// another, and finds the ones that show its screen.
///
/// A session can look connected, with data arriving, and stay black. The
/// check therefore goes by pictures the engine has drawn, not by being
/// connected. Each try is a session of its own that only watches: it sends
/// no input, shares no clipboard, plays no sound, leaves the remote
/// displays as they are and saves nothing. The computer's settings change
/// only when a result is chosen with ``use(_:)``.
@Observable
public final class ConnectionCheck: Identifiable {

    /// One way of connecting to try.
    public struct Trial: Identifiable, Hashable, Sendable {
        public var quality: QualityMode
        /// Nil where the mode does not use the Colours setting.
        public var colorDepth: ColorDepth?

        public var id: String { "\(quality.rawValue).\(colorDepth?.rawValue ?? "-")" }

        public var title: String {
            guard let colorDepth else { return quality.title }
            return "\(quality.title), \(colorDepth.title)"
        }
    }

    public enum Outcome: Equatable, Sendable {
        case waiting
        case trying
        /// The screen was drawn, this long after connecting started.
        case works(firstPicture: Duration, kilobitsPerSecond: Double?)
        /// The connection was made and the screen was not shown.
        case noPicture(String)
        /// No connection was made.
        case failed(String)
    }

    public let computer: Computer
    /// In the order they are tried, which is also the order they are
    /// preferred in.
    public let trials: [Trial]
    public private(set) var outcomes: [Trial.ID: Outcome] = [:]
    public private(set) var isRunning = false
    /// Why the check stopped before trying everything.
    public private(set) var interruption: String?

    @ObservationIgnored private let sessions: SessionManager
    @ObservationIgnored private let library: LibraryStore
    /// How long a try may take to show the screen. High Performance gets
    /// long enough to give up on its video and fall back, which took about
    /// 25 seconds on a connection that lost a fifth of its packets.
    @ObservationIgnored private let patience: (QualityMode) -> Duration
    /// How long a try that shows the screen goes on, to measure how much
    /// data it takes.
    @ObservationIgnored private let measuring: Duration

    public convenience init(computer: Computer, model: AppModel) {
        self.init(
            computer: computer, sessions: model.sessions, library: model.library,
            patience: { $0 == .highPerformance ? .seconds(45) : .seconds(20) },
            measuring: .seconds(3))
    }

    init(
        computer: Computer,
        sessions: SessionManager,
        library: LibraryStore,
        patience: @escaping (QualityMode) -> Duration,
        measuring: Duration
    ) {
        self.computer = library.computer(computer.id) ?? computer
        self.trials = Self.trials(for: self.computer)
        self.sessions = sessions
        self.library = library
        self.patience = patience
        self.measuring = measuring
    }

    /// High Performance first when the computer can have it, then each mode
    /// in Millions and, where Colours is used, Thousands of Colours.
    static func trials(for computer: Computer) -> [Trial] {
        QualityMode.allCases.flatMap { quality -> [Trial] in
            if quality == .highPerformance, !computer.kind.isApple || computer.ssh.isEnabled {
                // It needs a Mac, and its picture travels over UDP, which a
                // tunnel does not carry.
                return []
            }
            var settings = computer.settings
            settings.quality = quality
            guard settings.usesColorDepth(on: computer.kind) else {
                return [Trial(quality: quality, colorDepth: nil)]
            }
            return [Trial(quality: quality, colorDepth: .full), Trial(quality: quality, colorDepth: .thousands)]
        }
    }

    /// The first way that showed the screen.
    public var recommendation: Trial? {
        trials.first { trial in
            if case .works = outcomes[trial.id] { true } else { false }
        }
    }

    /// Whether the computer is already set up this way.
    public func isInUse(_ trial: Trial) -> Bool {
        let settings = (library.computer(computer.id) ?? computer).settings
        return settings.quality == trial.quality
            && (trial.colorDepth == nil || trial.colorDepth == settings.colorDepth)
    }

    /// Saves `trial` as the way to connect to the computer.
    public func use(_ trial: Trial) {
        library.update(computer.id) { saved in
            saved.settings.quality = trial.quality
            if let colorDepth = trial.colorDepth {
                saved.settings.colorDepth = colorDepth
            }
            saved.settings.fitOptionsToQuality(on: saved.kind)
        }
    }

    // MARK: - Trying

    /// Tries every way in turn. Cancelling the task ends the try under way.
    public func run() async {
        guard !isRunning else { return }
        isRunning = true
        interruption = nil
        outcomes = [:]
        defer { isRunning = false }

        for trial in trials {
            outcomes[trial.id] = .trying
            do {
                outcomes[trial.id] = try await attempt(trial)
            } catch let stop as Interruption {
                outcomes[trial.id] = .waiting
                interruption = stop.message(for: computer)
                return
            } catch {
                outcomes[trial.id] = .waiting
                return
            }
        }
    }

    /// What the user has to do before the check can go on.
    private enum Interruption: Error {
        case signIn
        case trust

        func message(for computer: Computer) -> String {
            switch self {
            case .signIn:
                "Connect to \(computer.displayName) once and save its password, then check again."
            case .trust:
                "Connect to \(computer.displayName) once and decide whether to trust it, then check again."
            }
        }
    }

    private func attempt(_ trial: Trial) async throws -> Outcome {
        let session = sessions.trialSession(of: computer, with: settings(for: trial))
        defer { session.end() }
        let clock = ContinuousClock()
        let started = clock.now
        let allowed = patience(trial.quality)
        session.start()

        while clock.now - started < allowed {
            switch session.phase {
            case .awaitingCredentials: throw Interruption.signIn
            case .awaitingHostKey: throw Interruption.trust
            case .failed(let message): return .failed(message)
            default: break
            }
            if let reason = session.fallbackReason {
                // A mode that gave up has said why; one that went on in
                // another mode says which.
                return session.activeQuality == trial.quality
                    ? .noPicture(Self.sentence(reason))
                    : .noPicture("Fell back to \(session.activeQuality.title): \(reason)")
            }
            if await Self.hasDrawnPicture(session, in: trial.quality) {
                let firstPicture = clock.now - started
                session.setStatisticsActive(true)
                try await Task.sleep(for: measuring)
                return .works(firstPicture: firstPicture, kilobitsPerSecond: session.statistics?.bitrateKbps)
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        let seconds = Int(allowed.components.seconds)
        if session.engine.framebufferPictureCounts.notDrawn > 0 {
            return .noPicture("Pictures arrived and could not be drawn.")
        }
        return session.isConnected
            ? .noPicture("Connected, and no picture arrived in \(seconds) seconds.")
            : .failed("Not connected after \(seconds) seconds.")
    }

    /// The computer's own settings, made to watch only and to leave the
    /// other computer as it was found.
    private func settings(for trial: Trial) -> ConnectionSettings {
        var settings = computer.settings
        settings.quality = trial.quality
        if let colorDepth = trial.colorDepth {
            settings.colorDepth = colorDepth
        }
        settings.observeOnly = true
        settings.sharedClipboard = false
        settings.remoteAudio = false
        settings.curtainOnConnect = false
        settings.lockOnDisconnect = false
        settings.offerPasswordAtLoginWindow = false
        // A desktop that follows the window, and virtual displays, would
        // change the displays of the Mac being checked.
        settings.resolution = .remote
        settings.displays = .single
        return settings
    }

    /// Whether the engine has drawn the screen: a decoded video frame in
    /// High Performance, a decoded rectangle of picture otherwise.
    private static func hasDrawnPicture(_ session: RemoteSession, in quality: QualityMode) async -> Bool {
        guard quality == .highPerformance else {
            return session.engine.framebufferPictureCounts.drawn > 0
        }
        guard session.engine.isHighPerformanceMode else { return false }
        return (await session.engine.currentStatistics()?.framesDecoded ?? 0) > 0
    }

    /// The engine's reasons are phrases, written to follow a heading.
    private static func sentence(_ phrase: String) -> String {
        phrase.prefix(1).uppercased() + phrase.dropFirst()
    }
}
