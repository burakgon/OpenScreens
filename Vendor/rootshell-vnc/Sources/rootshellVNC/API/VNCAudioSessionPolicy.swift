import RFBRendering

/// Host-installed way of letting go of the audio session, of which an app has
/// only one.
///
/// The engine makes it active for a Mac's sound, and lets go of it once there
/// is none to play: when a session ends, and between two connections of the
/// same session as well. A host in which something else goes on needing it,
/// such as a Picture in Picture window that stays up through a reconnection,
/// would lose it with that, and may be suspended for it.
public enum VNCAudioSessionPolicy {
    /// - Parameter release: Called on a queue of the engine's each time the
    ///   engine is done with the audio session. It is the host's then to
    ///   deactivate it or not. Nil has the engine do so itself.
    public static func setRelease(_ release: (@Sendable () -> Void)?) {
        AppleRemoteAudioPlayer.setAudioSessionRelease(release)
    }
}
