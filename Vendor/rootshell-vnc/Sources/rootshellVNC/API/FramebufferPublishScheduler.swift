import Dispatch
import RFBRendering

/// Runs a ``FramebufferPublishPacer`` on the queue that writes a framebuffer:
/// told of each update there, it has a picture of the framebuffer taken on
/// the same queue when one is due, and shown when it may be.
///
/// Every method is for that queue only.
final class FramebufferPublishScheduler: @unchecked Sendable {
    /// Takes a picture of the framebuffer as it is, and returns what shows
    /// it: the two are apart because a picture can be taken before it may
    /// be shown. Returns nil when no picture could be taken.
    typealias TakePicture = () -> (() -> Void)?

    private var pacer: FramebufferPublishPacer
    private let timer: DispatchSourceTimer
    private var armedDeadline: UInt64?
    private var takePicture: TakePicture?
    /// Shows a picture taken while it was too soon after the last to show
    /// it.
    private var showHeldPicture: (() -> Void)?

    init(queue: DispatchQueue, timing: FramebufferPublishPacer.Timing) {
        pacer = FramebufferPublishPacer(timing: timing)
        // A late timer shows a picture a frame late, so ask for no leeway.
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.setEventHandler { [weak self] in
            self?.timerFired()
        }
        timer.resume()
    }

    deinit {
        timer.cancel()
    }

    var timing: FramebufferPublishPacer.Timing {
        get { pacer.timing }
        set { pacer.timing = newValue }
    }

    /// Note an update about to be applied that draws somewhere afresh, with
    /// the top edges of its first and last pieces that do. When it begins a
    /// new run of pieces, the picture that waits is taken first: applied,
    /// the update would leave part of the next picture over it.
    func willApply(
        _ completeness: FramebufferPublishPacer.Completeness,
        firstTop: Int,
        lastTop: Int
    ) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard pacer.beginsNewRun(
            completeness, firstTop: firstTop, lastTop: lastTop, at: now) else { return }
        takeWaitingPicture(now: now)
        arm(now: now)
    }

    /// Note an update just applied. `takePicture` is kept for when a picture
    /// is due; the one given most recently is the one called.
    func noteUpdate(
        _ completeness: FramebufferPublishPacer.Completeness,
        takePicture: @escaping TakePicture
    ) {
        self.takePicture = takePicture
        let now = DispatchTime.now().uptimeNanoseconds
        pacer.noteUpdate(completeness, at: now)
        advance(now: now)
    }

    /// Show the framebuffer now, whether or not a change is waiting: what a
    /// screen that was not allowed to change needs once it may again.
    func publishNow(_ takePicture: @escaping TakePicture) {
        self.takePicture = takePicture
        showHeldPicture = nil
        disarm()
        pacer.notePublished(at: DispatchTime.now().uptimeNanoseconds)
        takePicture()?()
    }

    /// Forget what waits, as when a connection is replaced.
    func reset() {
        disarm()
        pacer.reset()
        takePicture = nil
        showHeldPicture = nil
    }

    private func timerFired() {
        armedDeadline = nil
        advance(now: DispatchTime.now().uptimeNanoseconds)
    }

    private func advance(now: UInt64) {
        if let show = showHeldPicture, pacer.mayShowRun(at: now) {
            showHeldPicture = nil
            pacer.noteShown(at: now)
            show()
        }
        if let deadline = pacer.deadline, deadline <= now {
            takeWaitingPicture(now: now)
        }
        arm(now: now)
    }

    /// Everything applied so far is one picture. Take it, and show it or
    /// hold it until it may be shown.
    private func takeWaitingPicture(now: UInt64) {
        // A whole update's own deadline has already kept it apart from the
        // picture before.
        let showsAtOnce = pacer.pendingIsWhole || pacer.mayShowRun(at: now)
        pacer.noteTaken()
        guard let takePicture else { return }
        if showsAtOnce {
            showHeldPicture = nil
            pacer.noteShown(at: now)
            takePicture()?()
        } else {
            // In place of one held already: this has everything that had.
            showHeldPicture = takePicture()
        }
    }

    private func arm(now: UInt64) {
        var next = pacer.deadline
        if showHeldPicture != nil {
            let due = pacer.earliestRunShow
            next = next.map { min($0, due) } ?? due
        }
        guard let next else {
            disarm()
            return
        }
        // A deadline that moved later is left to the timer already set: it
        // looks again when it fires, which spares setting a timer for every
        // one of a run of updates.
        guard armedDeadline.map({ next < $0 }) ?? true else { return }
        armedDeadline = next
        timer.schedule(
            deadline: DispatchTime(uptimeNanoseconds: max(next, now)),
            leeway: .nanoseconds(0))
    }

    private func disarm() {
        guard armedDeadline != nil else { return }
        armedDeadline = nil
        timer.schedule(deadline: .distantFuture)
    }
}
