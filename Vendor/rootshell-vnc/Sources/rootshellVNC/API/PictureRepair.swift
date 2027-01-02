import Foundation
import RFBRendering

/// When to ask for a key frame for a damaged picture, and when to stop.
///
/// The first is asked for at once. One is some fifty packets and more, and on
/// the network that lost the first packet it can be lost as well, so it is
/// asked for again until one has come out of the decoder. A Mac leaves out a
/// request that follows half a second after one it answered, and answers
/// after a second.
///
/// Not every Mac answers: macOS 27.3 was seen to, and a Mac measured in
/// December 2026 did not. One that has answered nothing, long after the last
/// loss, is asked once for each damage from then on, and heals the picture by
/// itself as it goes.
///
/// Pure timing: the caller does what it says.
struct PictureRepairSchedule {
    enum Action: Equatable {
        case none
        case ask
        /// Ask for less to be sent first: key frames keep getting lost.
        case askForLessThenAsk
        case askForNewStream
    }

    static let waitsNanos: [UInt64] = [1_000_000_000, 1_000_000_000, 1_000_000_000, 2_000_000_000]
    /// Requests in vain before less is asked for.
    static let attemptsBeforeLess = 3
    /// Requests in vain, and time since the last loss, before it is not the
    /// network that key frames are missing for.
    static let attemptsBeforeGivingUp = 5
    static let calmNanos: UInt64 = 500_000_000
    static let quietNanos: UInt64 = 5_000_000_000
    static let newStreamCooldownNanos: UInt64 = 60_000_000_000

    private var episodeSinceNanos: UInt64?
    private var lastAskedNanos: UInt64 = 0
    private(set) var attempts = 0
    private var lastNewStreamNanos: UInt64?
    private(set) var isIgnored = false

    mutating func next(
        _ health: VideoStreamManager.PictureHealth, nowNanos: UInt64
    ) -> Action {
        if health.repairs > 0 { isIgnored = false }
        guard let since = health.damagedSinceNanos else {
            episodeSinceNanos = nil
            attempts = 0
            return .none
        }
        if episodeSinceNanos != since {
            episodeSinceNanos = since
            attempts = 0
        }
        if attempts > 0 {
            if isIgnored { return .none }
            // With nothing lost lately, the next one is likely to arrive.
            let isCalm = nowNanos >= health.lastLossNanos &+ Self.calmNanos
            let wait = isCalm
                ? Self.waitsNanos[0]
                : Self.waitsNanos[min(attempts, Self.waitsNanos.count) - 1]
            guard nowNanos >= lastAskedNanos &+ wait else { return .none }
            if attempts >= Self.attemptsBeforeGivingUp,
               nowNanos >= health.lastLossNanos &+ Self.quietNanos {
                if health.repairs == 0 {
                    isIgnored = true
                    return .none
                }
                if lastNewStreamNanos.map({
                    nowNanos >= $0 &+ Self.newStreamCooldownNanos }) ?? true {
                    lastNewStreamNanos = nowNanos
                    lastAskedNanos = nowNanos
                    return .askForNewStream
                }
            }
        }
        attempts += 1
        lastAskedNanos = nowNanos
        // Of a Mac not known to answer, less is not asked for: its picture
        // would get worse for nothing.
        return attempts > Self.attemptsBeforeLess && health.repairs > 0
            ? .askForLessThenAsk : .ask
    }
}

/// A schedule shared by the thread that finds the damage and the task that
/// asks again.
final class PictureRepair: @unchecked Sendable {
    private let lock = NSLock()
    private var schedule = PictureRepairSchedule()

    func next(_ health: VideoStreamManager.PictureHealth) -> PictureRepairSchedule.Action {
        lock.lock()
        defer { lock.unlock() }
        return schedule.next(health, nowNanos: DispatchTime.now().uptimeNanoseconds)
    }
}
