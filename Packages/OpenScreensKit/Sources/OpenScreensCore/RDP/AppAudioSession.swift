import Foundation
import Synchronization
#if os(iOS)
import AVFAudio
import UIKit
#endif

/// Who in the app needs the audio session, of which an app has only one.
///
/// While it is active the system takes the app for one that plays. With the
/// background mode for audio, which Picture in Picture needs, such an app
/// runs on out of sight, even if nothing is to be heard any more. So whoever
/// has it active says so here, and says when they are done. Once the app is
/// out of sight and nobody needs it, it is let go of, and the system can
/// suspend the app as it does any other.
///
/// In front it is left as it is. The engine plays a Mac's sound with it as
/// well and is not counted here, and it would fall silent. When the engine is
/// done with it, that is said with ``letGoUnlessNeeded()``.
public final class AppAudioSession: Sendable {
    private struct State {
        var holderCount = 0
        var isInBackground = false
    }

    private let state = Mutex(State())
    private let deactivate: @Sendable () -> Void

    /// - Parameter deactivate: Lets go of the audio session. Called while
    ///   nobody else can begin to need it.
    init(deactivate: @escaping @Sendable () -> Void) {
        self.deactivate = deactivate
    }

    /// To be called before the audio session is made active.
    public func take() {
        state.withLock { $0.holderCount += 1 }
    }

    /// Once for every ``take()``, with nothing playing any more.
    public func letGo() {
        change { $0.holderCount -= 1 }
    }

    /// Lets go of it for somebody who is not counted here, unless somebody
    /// who is needs it: a Picture in Picture window stays up, and needs it,
    /// while its session connects again and the engine has no sound to play.
    public func letGoUnlessNeeded() {
        state.withLock { state in
            if state.holderCount == 0 { deactivate() }
        }
    }

    /// The app has gone out of sight, or come back.
    func appMovedToBackground(_ isInBackground: Bool) {
        change { $0.isInBackground = isInBackground }
    }

    private func change(_ change: (inout State) -> Void) {
        state.withLock { state in
            change(&state)
            if state.isInBackground, state.holderCount == 0 { deactivate() }
        }
    }

    #if os(iOS)
    /// The one of this app.
    public static let shared: AppAudioSession = {
        let session = AppAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
        for (name, isInBackground) in [
            (UIApplication.didEnterBackgroundNotification, true),
            (UIApplication.willEnterForegroundNotification, false),
        ] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                session.appMovedToBackground(isInBackground)
            }
        }
        return session
    }()
    #endif
}
