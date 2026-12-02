import Foundation

/// Decides when a framebuffer that has changed is shown.
///
/// An RFB update is meant to be one whole change. It is shown as soon as it
/// has been applied, no more often than the frame rate asked for.
///
/// A Mac's screen sharing does not send whole changes. One frame of its
/// screen arrives as a run of a dozen pieces, each an update of its own, a
/// fraction of a millisecond to a few milliseconds apart. The framebuffer in
/// the middle of a run is a picture the Mac never showed: part of one frame
/// over the frame before. Two things say that a run has ended:
///
/// - The Mac sends the pieces of a frame in order from the top of the screen
///   down. A piece that starts above the one before it is therefore the
///   first of the next frame, and the framebuffer as it was before that
///   piece is a whole picture. ``beginsNewRun(_:firstTop:lastTop:at:)`` says
///   so in time for the picture to be taken before the piece is applied.
/// - Nothing arrives for longer than the pauses inside a run. Then
///   ``deadline`` passes.
///
/// How long a run pauses inside itself depends on the Mac and on what it is
/// sending: a large piece takes it several milliseconds to make, and a
/// slower Mac takes longer over every piece. So the pause that counts as an
/// end starts short and is lengthened by what is seen: when a run goes on
/// down the screen after a pause, a pause of that length was not an end.
///
/// A picture that comes to neither end is taken anyway when it has waited
/// two frames' time, which is what a screen redrawn over a slow connection
/// needs: it fills in as it arrives.
///
/// Times are in nanoseconds on any one clock that only moves forward.
public struct FramebufferPublishPacer: Sendable {
    public struct Timing: Sendable, Equatable {
        /// The least time between showing two whole updates.
        public var minimumInterval: UInt64
        /// The least time between showing two pictures of partial updates.
        /// A picture taken sooner is held until this has passed.
        public var minimumRunInterval: UInt64
        /// How long a run of partial updates has to pause to count as over,
        /// when nothing has been seen of how long its runs pause.
        public var quietGap: UInt64
        /// The longest pause that is waited out because runs were seen to
        /// pause that long. No less than ``quietGap``.
        public var longestQuietGap: UInt64
        /// The longest a change waits while partial updates keep arriving.
        public var maximumWait: UInt64

        /// `longestQuietGap` left out is `quietGap`: the pause is then
        /// always the same.
        public init(
            minimumInterval: UInt64,
            minimumRunInterval: UInt64 = 0,
            quietGap: UInt64,
            longestQuietGap: UInt64? = nil,
            maximumWait: UInt64
        ) {
            self.minimumInterval = minimumInterval
            self.minimumRunInterval = minimumRunInterval
            self.quietGap = quietGap
            self.longestQuietGap = max(quietGap, longestQuietGap ?? quietGap)
            self.maximumWait = maximumWait
        }

        /// What suits a picture asked for at this many frames a second.
        public static func forFrameRate(_ framesPerSecond: Int) -> Timing {
            let frame = UInt64(1_000_000_000 / max(1, framesPerSecond))
            return Timing(
                minimumInterval: frame,
                // A Mac sends frames at the rate of its own screen, which
                // is not known here, and their pictures do not arrive
                // evenly. Replayed against a display, the streams recorded
                // from a Mac showed the same with any limit up to three
                // quarters of the Mac's frame time: 95% of its frames.
                // A limit of exactly that time showed 99% of them, each 7
                // to 10 ms later, and a longer one lost a frame in six.
                // Sixty a second is the most that is asked for, so there
                // the limit is half a frame, which costs nothing and keeps
                // a burst of pictures from being made for one refresh. A
                // lower rate was chosen to do less, and is kept to.
                minimumRunInterval: framesPerSecond >= 60 ? frame / 2 : frame,
                // The pieces of a run from an M4 Mac came 0.8 to 1.4 ms
                // apart as a rule and 2.5 to 3.7 ms at the ninetieth
                // percentile, with 4 to 7 ms before a piece of half a
                // million pixels. Three milliseconds is a small part of a
                // frame for a change that comes alone, such as a typed
                // letter, to wait. Eight covers what was measured with room
                // for a Mac half as fast, and is still under the time
                // between two frames of a screen at 120 Hz, which a longer
                // wait would run together.
                quietGap: 3_000_000,
                longestQuietGap: 8_000_000,
                // Long enough for the whole of a frame from a Mac that
                // needs all the time between two frames to send one, at
                // 50 or 60 Hz or at half its speed.
                maximumWait: frame * 2)
        }
    }

    public enum Completeness: Sendable {
        /// The update is one whole change to the picture.
        case whole
        /// The update is one piece of a change that arrives in several.
        case partial
    }

    public var timing: Timing
    private var firstPendingNanos: UInt64?
    private var lastUpdateNanos: UInt64 = 0
    private var lastShownNanos: UInt64?
    private var lastPieceTop: Int?
    // The longest pause a run went on after, kept for two spans of time so
    // that it is forgotten a little after runs stop pausing that long.
    private var pauseSpanStartNanos: UInt64 = 0
    private var longestPauseThisSpan: UInt64 = 0
    private var longestPauseLastSpan: UInt64 = 0
    private static let pauseSpanNanos: UInt64 = 250_000_000
    /// True when what waits holds a whole update, which is shown by the
    /// rules for whole updates.
    public private(set) var pendingIsWhole = false

    public init(timing: Timing) {
        self.timing = timing
    }

    /// True when a change is waiting to be shown.
    public var hasPendingChange: Bool { firstPendingNanos != nil }

    /// Whether the pieces about to be applied begin a new run, so that what
    /// waits is a whole picture to take before they are applied over it.
    ///
    /// Call it for every update that draws somewhere afresh, before applying
    /// it, with the top edges of the first and last pieces that do. A piece
    /// that only refines an area drawn just before has no place of its own
    /// in the order and is left out.
    public mutating func beginsNewRun(
        _ completeness: Completeness,
        firstTop: Int,
        lastTop: Int,
        at now: UInt64
    ) -> Bool {
        let previous = lastPieceTop
        lastPieceTop = completeness == .partial ? lastTop : nil
        guard completeness == .partial, let previous else { return false }
        if firstTop > previous {
            // The run goes on further down the screen.
            noteRunWentOn(at: now)
            return false
        }
        return firstTop < previous && hasPendingChange && !pendingIsWhole
    }

    /// A run went on after its last piece was applied: the time between was
    /// a pause inside it, if it was short enough to be one.
    private mutating func noteRunWentOn(at now: UInt64) {
        guard lastUpdateNanos != 0, now >= lastUpdateNanos else { return }
        let pause = now - lastUpdateNanos
        // Shorter needs no learning. Much longer was more likely the screen
        // doing nothing than the Mac making one piece.
        guard pause >= timing.quietGap,
              pause <= timing.longestQuietGap &* 2 else { return }
        if now >= pauseSpanStartNanos &+ Self.pauseSpanNanos {
            longestPauseLastSpan =
                now >= pauseSpanStartNanos &+ Self.pauseSpanNanos &* 2
                ? 0 : longestPauseThisSpan
            longestPauseThisSpan = 0
            pauseSpanStartNanos = now
        }
        longestPauseThisSpan = max(longestPauseThisSpan, pause)
    }

    /// How long a run has to pause at `now` to count as over.
    public func quietGap(at now: UInt64) -> UInt64 {
        let age = now >= pauseSpanStartNanos ? now - pauseSpanStartNanos : 0
        let learned: UInt64
        if age >= Self.pauseSpanNanos &* 2 {
            learned = 0
        } else if age >= Self.pauseSpanNanos {
            learned = longestPauseThisSpan
        } else {
            learned = max(longestPauseThisSpan, longestPauseLastSpan)
        }
        guard learned > 0 else { return timing.quietGap }
        // A quarter and a millisecond over what was seen: the same pause is
        // not the same length twice.
        return max(
            timing.quietGap,
            min(timing.longestQuietGap, learned &+ learned / 4 &+ 1_000_000))
    }

    /// Note a change applied at `now`.
    public mutating func noteUpdate(_ completeness: Completeness, at now: UInt64) {
        if firstPendingNanos == nil {
            firstPendingNanos = now
            pendingIsWhole = false
        }
        lastUpdateNanos = now
        if completeness == .whole {
            pendingIsWhole = true
        }
    }

    /// When a picture of the waiting change is due to be taken, or nil when
    /// nothing waits. A time at or before the present means now.
    public var deadline: UInt64? {
        guard let firstPendingNanos else { return nil }
        if pendingIsWhole {
            guard let lastShownNanos else { return firstPendingNanos }
            return max(firstPendingNanos, lastShownNanos &+ timing.minimumInterval)
        }
        return min(
            lastUpdateNanos &+ quietGap(at: lastUpdateNanos),
            firstPendingNanos &+ timing.maximumWait)
    }

    /// Whether a picture of partial updates taken at `now` may be shown at
    /// once. One that may not is held until ``earliestRunShow``.
    public func mayShowRun(at now: UInt64) -> Bool {
        now >= earliestRunShow
    }

    /// The earliest a picture of partial updates may be shown.
    public var earliestRunShow: UInt64 {
        guard let lastShownNanos else { return 0 }
        return lastShownNanos &+ timing.minimumRunInterval
    }

    /// Note that a picture was taken of everything applied so far.
    public mutating func noteTaken() {
        firstPendingNanos = nil
        pendingIsWhole = false
    }

    /// Note that a picture was shown at `now`.
    public mutating func noteShown(at now: UInt64) {
        lastShownNanos = now
    }

    /// Note that everything applied so far was shown at `now`.
    public mutating func notePublished(at now: UInt64) {
        noteTaken()
        noteShown(at: now)
    }

    /// Forget what waits and what was shown, as for a new connection.
    public mutating func reset() {
        firstPendingNanos = nil
        pendingIsWhole = false
        lastUpdateNanos = 0
        lastShownNanos = nil
        lastPieceTop = nil
        pauseSpanStartNanos = 0
        longestPauseThisSpan = 0
        longestPauseLastSpan = 0
    }
}
