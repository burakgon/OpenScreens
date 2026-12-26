import Synchronization
import Testing
@testable import OpenScreensCore

/// An app that keeps the audio session runs on in the background, where
/// nobody hears it.
@Suite struct AppAudioSessionTests {
    /// The audio session, and how often it was let go of.
    private final class Fixture: Sendable {
        private final class Counter: Sendable { let count = Mutex(0) }
        private let counter: Counter
        let session: AppAudioSession

        init() {
            let counter = Counter()
            self.counter = counter
            session = AppAudioSession { counter.count.withLock { $0 += 1 } }
        }

        var timesLetGo: Int { counter.count.withLock { $0 } }
    }

    @Test func theLastOneOutOfSightLetsGo() {
        let fixture = Fixture()
        fixture.session.take()
        fixture.session.take()
        fixture.session.appMovedToBackground(true)
        fixture.session.letGo()
        // A Picture in Picture window still plays, for example.
        #expect(fixture.timesLetGo == 0)

        fixture.session.letGo()
        #expect(fixture.timesLetGo == 1)
    }

    /// Whatever else of the app plays in front is not cut off.
    @Test func nothingIsLetGoOfInFront() {
        let fixture = Fixture()
        fixture.session.take()
        fixture.session.letGo()
        #expect(fixture.timesLetGo == 0)

        // The session with the sound was closed before the app was left.
        fixture.session.appMovedToBackground(true)
        #expect(fixture.timesLetGo == 1)
    }

    /// The engine is not counted. It used to let go of the session for
    /// everybody when a Mac's sound was over, and a Picture in Picture window
    /// that stayed up while its session connected again lost it.
    @Test func whoIsNotCountedLetsGoOnlyWhereNobodyNeedsIt() {
        let fixture = Fixture()
        fixture.session.letGoUnlessNeeded()
        #expect(fixture.timesLetGo == 1)

        fixture.session.take()
        fixture.session.letGoUnlessNeeded()
        #expect(fixture.timesLetGo == 1)
    }

    @Test func whoeverIsBackInFrontKeepsIt() {
        let fixture = Fixture()
        fixture.session.take()
        fixture.session.appMovedToBackground(true)
        fixture.session.appMovedToBackground(false)
        fixture.session.letGo()
        #expect(fixture.timesLetGo == 0)
    }
}
