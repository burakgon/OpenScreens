#if os(iOS)
import UIKit

/// Which way up the app may be, which a session can narrow to landscape.
///
/// A phone turns with the hand, unless its rotation is locked, and then it
/// does not turn at all. A remote desktop is nearly always wider than it is
/// tall, so a session can ask to be on its side however the phone is held.
@MainActor
final class SessionOrientation {
    static let shared = SessionOrientation()

    /// The session windows that want landscape. One session can take the
    /// place of another, and the new one is there before the old one goes.
    private var windows: Set<UUID> = []

    private init() {}

    fileprivate var isLandscapeOnly: Bool { !windows.isEmpty }

    /// Says whether a session's window wants landscape. It has to be taken
    /// back when the window goes.
    func window(_ id: UUID, wantsLandscape: Bool) {
        let wasLandscapeOnly = isLandscapeOnly
        if wantsLandscape {
            windows.insert(id)
        } else {
            windows.remove(id)
        }
        if isLandscapeOnly != wasLandscapeOnly {
            turn()
        }
    }

    /// Has the system ask again which way up the app may be. It asks the
    /// view controller in front, which is not the one at the root while a
    /// session is over the library.
    private func turn() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes
        where scene.session.role == .windowApplication {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
        }
    }
}

/// Answers the system when it asks which way up the app may be, which it
/// asks of the app's delegate.
public final class OpenScreensMobileAppDelegate: NSObject, UIApplicationDelegate {
    public func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        if SessionOrientation.shared.isLandscapeOnly { return .landscape }
        // What Info.plist says, which this takes the place of.
        return UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }
}
#endif
