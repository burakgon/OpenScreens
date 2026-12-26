import XCTest
import Foundation
import Synchronization
@testable import RFBRendering

/// A host with nothing that should be sounding suspends the remote-audio
/// player: it stops, plays nothing of what arrives meanwhile, and plays what
/// arrives once the suspension is lifted.
final class RemoteAudioSuspensionTests: XCTestCase {

    private var sequence: UInt16 = 0
    private var timestamp: UInt32 = 0

    /// One complete codec access unit to an RTP payload, as Apple's mode-8
    /// stream sends them; a small opaque payload stands in for the sound.
    private func makeAudioPacket() -> Data {
        var packet = Data()
        packet.append(0x80)
        packet.append(AppleRemoteAudioRTPDepacketizer.payloadType)
        packet.append(contentsOf: [UInt8(sequence >> 8), UInt8(sequence & 0xff)])
        for shift in stride(from: 24, through: 0, by: -8) {
            packet.append(UInt8((timestamp >> UInt32(shift)) & 0xff))
        }
        packet.append(contentsOf: [0x4d, 0xe0, 0xa1, 0xfe])
        packet.append(contentsOf: [0x01, 0x40, 0x20, 0x06])
        sequence &+= 1
        timestamp &+= UInt32(AppleRemoteAudioRTPDepacketizer.framesPerAccessUnit)
        return packet
    }

    /// The cushion a new player waits for before it starts, and no more:
    /// more arriving at once is a backlog, which it may skip.
    private func send(to player: AppleRemoteAudioPlayer) {
        for _ in 0..<AppleRemoteAudioPlayer.basePrerollAccessUnitTarget {
            player.enqueueRTPPacket(makeAudioPacket())
        }
    }

    func testASuspendedPlayerPlaysNothingUntilTheSuspensionIsLifted() throws {
        let player = try AppleRemoteAudioPlayer()
        defer { player.stop() }
        send(to: player)
        XCTAssertTrue(player.diagnosticsSnapshot().isRunning, "It plays to begin with")

        player.setSuspended(true)
        XCTAssertFalse(player.diagnosticsSnapshot().isRunning, "Suspended, it stops")
        send(to: player)
        XCTAssertFalse(
            player.diagnosticsSnapshot().isRunning,
            "Nothing that arrives while it is suspended is played")

        player.setSuspended(false)
        send(to: player)
        XCTAssertTrue(player.diagnosticsSnapshot().isRunning, "What arrives afterwards is")
    }

    /// An app has one audio session. The player used to let go of it whoever
    /// else needed it, and a Picture in Picture window that stayed up through
    /// a reconnection lost it.
    func testAHostMayLetGoOfTheAudioSessionItself() throws {
        let releases = Mutex(0)
        AppleRemoteAudioPlayer.setAudioSessionRelease { releases.withLock { $0 += 1 } }
        defer { AppleRemoteAudioPlayer.setAudioSessionRelease(nil) }

        let silent = try AppleRemoteAudioPlayer()
        silent.stop()
        _ = silent.diagnosticsSnapshot()
        XCTAssertEqual(releases.withLock { $0 }, 0, "It never had the session")

        let player = try AppleRemoteAudioPlayer()
        send(to: player)
        XCTAssertTrue(player.diagnosticsSnapshot().isRunning)
        player.setSuspended(true)
        _ = player.diagnosticsSnapshot()
        XCTAssertEqual(releases.withLock { $0 }, 1, "Suspended, it is done with it")
        player.stop()
        _ = player.diagnosticsSnapshot()
        XCTAssertEqual(releases.withLock { $0 }, 1, "It is said once")

        player.setSuspended(false)
        send(to: player)
        player.stop()
        _ = player.diagnosticsSnapshot()
        XCTAssertEqual(releases.withLock { $0 }, 2, "And again once it had it again")
    }

    func testLiftingASuspensionThatWasNeverMadeChangesNothing() throws {
        let player = try AppleRemoteAudioPlayer()
        defer { player.stop() }
        player.setSuspended(false)
        send(to: player)
        XCTAssertTrue(player.diagnosticsSnapshot().isRunning)
    }
}
