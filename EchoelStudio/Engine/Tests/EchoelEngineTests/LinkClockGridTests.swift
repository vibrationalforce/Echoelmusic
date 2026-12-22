import XCTest
@testable import EchoelEngine

final class LinkClockGridTests: XCTestCase {
    func testInputAllowsOnlyGroupZeroSystemClockAndPosition() {
        for word: UInt32 in [0x10F80000, 0x10FA0000, 0x10FB0000, 0x10FC0000, 0x10F27F7F] {
            XCTAssertTrue(LinkClockGrid.accepts(word))
        }
        for word: UInt32 in [0x11FA0000, 0x10FA0001, 0x10F28000, 0x10F20080, 0x10FF0000, 0x20903C7F, 0x30F80000] {
            XCTAssertFalse(LinkClockGrid.accepts(word))
        }
    }

    func testJoinMidSongDoesNotLaunchAndOnlyNewStartOpensOnBar() {
        var grid = LinkClockGrid()
        XCTAssertTrue(grid.edges(beat: 3.5, playing: true).isEmpty)
        XCTAssertEqual(grid.edges(beat: 3.75, playing: false).map(\.status), Array(repeating: UInt8(0xF8), count: 6))
        _ = grid.edges(beat: 3.8, playing: true)
        let downbeat = grid.edges(beat: 4, playing: true)
        XCTAssertEqual(downbeat.suffix(2).map(\.status), [0xFA, 0xF8])
        XCTAssertEqual(downbeat.last?.beat, 4)
        XCTAssertTrue(grid.edges(beat: 4, playing: true).isEmpty)
        XCTAssertEqual(grid.edges(beat: 4.01, playing: false).map(\.status), [0xFC])
        XCTAssertTrue(grid.edges(beat: 4.01, playing: false).isEmpty)
    }

    func testPollJustAfterBarUsesTheTimestampOfTheStart() {
        var grid = LinkClockGrid()
        _ = grid.edges(beat: 3.99, playing: false)
        XCTAssertEqual(grid.edges(beat: 4.005, playing: true, startedAt: 4).map(\.status), [0xFA, 0xF8])
    }

    func testNoCatchUpStormOrStaleStartAcrossStallOrBadBeat() {
        var grid = LinkClockGrid()
        _ = grid.edges(beat: 3.9, playing: false)
        _ = grid.edges(beat: 3.95, playing: true)
        XCTAssertTrue(grid.edges(beat: 97, playing: true).isEmpty)
        XCTAssertTrue(grid.hasGap)
        XCTAssertTrue(grid.edges(beat: 97.1, playing: true).isEmpty)
        XCTAssertTrue(grid.edges(beat: .nan, playing: true).isEmpty)
        XCTAssertTrue(grid.edges(beat: .infinity, playing: true).isEmpty)
        XCTAssertTrue(grid.edges(beat: 5, playing: true).isEmpty)
        XCTAssertTrue(grid.edges(beat: 4, playing: true).isEmpty)
        XCTAssertTrue(grid.hasGap)
    }

    func testJitteredPollingFeedsExistingClockAt150And100BPM() {
        for bpm: Double in [150, 100] {
            var grid = LinkClockGrid()
            var follower = ClockFollower()
            var count = 0
            for index in 0...400 {
                let beat = Double(index) / 100 + (index.isMultiple(of: 3) ? 0.003 : 0)
                for edge in grid.edges(beat: beat, playing: nil) {
                    XCTAssertNil(follower.receive(status: edge.status, at: edge.beat * 60 / bpm))
                    count += 1
                }
            }
            XCTAssertEqual(count, 96)
            XCTAssertEqual(follower.tempo, bpm)
            XCTAssertFalse(follower.isRunning)
        }
    }

    func testStopBeforeDownbeatCancelsQueuedStart() {
        var grid = LinkClockGrid()
        _ = grid.edges(beat: 3.75, playing: false)
        _ = grid.edges(beat: 3.8, playing: true)
        let edges = grid.edges(beat: 3.99, playing: false) + grid.edges(beat: 4.1, playing: false)
        XCTAssertFalse(edges.isEmpty)
        XCTAssertTrue(edges.allSatisfy { $0.status == 0xF8 })
    }

    func testRejoinDoesNotReplayStartAcrossZeroOrOnSyncEnable() {
        var grid = LinkClockGrid()
        XCTAssertTrue(grid.edges(beat: -0.1, playing: nil).isEmpty)
        XCTAssertEqual(grid.edges(beat: 0, playing: true, startedAt: 0).map(\.status), [0xF8, 0xF8, 0xF8])
        _ = grid.edges(beat: 20, playing: false)
        XCTAssertTrue(grid.hasGap)
        XCTAssertTrue(grid.edges(beat: 20.1, playing: true, startedAt: 20).isEmpty)
        XCTAssertTrue(grid.edges(beat: 20.25, playing: true).allSatisfy { $0.status == 0xF8 })
    }

    func testNewStartAcrossNegativeBeatOrigin() {
        var grid = LinkClockGrid()
        _ = grid.edges(beat: -0.18, playing: false)
        _ = grid.edges(beat: -0.1, playing: true)
        let edges = grid.edges(beat: 0, playing: true)
        XCTAssertEqual(edges.suffix(2).map(\.status), [0xFA, 0xF8])
        XCTAssertEqual(edges.last?.beat, 0)
    }
}
