import Observation
import XCTest
@testable import EchoelCore

/// Why the on-device language model cannot answer is told in words, one reason each.
final class OnDeviceModelStatusTests: XCTestCase {
    func testOnlyAvailableCountsAsAvailable() {
        XCTAssertTrue(OnDeviceModelStatus.available.isAvailable)
        for status in OnDeviceModelStatus.allCases where status != .available {
            XCTAssertFalse(status.isAvailable, "\(status)")
        }
    }

    func testMissingFrameworkIsNotAnOutdatedOperatingSystem() {
        XCTAssertFalse(OnDeviceModelStatus.frameworkAbsent.isAvailable)
        XCTAssertNotEqual(OnDeviceModelStatus.frameworkAbsent.sentence, OnDeviceModelStatus.systemTooOld.sentence)
        XCTAssertTrue(OnDeviceModelStatus.frameworkAbsent.sentence.contains("This build"))
    }

    func testEveryReasonHasItsOwnSentenceAndNoneNamesACase() {
        let sentences = OnDeviceModelStatus.allCases.map(\.sentence)
        XCTAssertEqual(Set(sentences).count, sentences.count, "two reasons read the same")
        // Every sentence against every case name, in any letter case: "available" hides inside
        // "unavailable", and a sentence may name a reason other than its own.
        let names = OnDeviceModelStatus.allCases.map { String(describing: $0).lowercased() }
        for sentence in sentences {
            XCTAssertTrue(sentence.hasSuffix("."), sentence)
            for name in names {
                XCTAssertFalse(sentence.lowercased().contains(name), "a Swift case name is spoken: \(sentence)")
            }
        }
    }

    func testResourceLimitsAreIndependentAndRecoveryKeepsPlatformRestrictions() {
        let ready = OnDeviceModelStatus.available
        XCTAssertEqual(ready.withResources(audioBusy: false, powerSaving: false, tooHot: false, memoryWarning: false), ready)
        XCTAssertEqual(ready.withResources(audioBusy: true, powerSaving: true, tooHot: true, memoryWarning: true), .audioPriority)
        XCTAssertEqual(ready.withResources(audioBusy: false, powerSaving: false, tooHot: true, memoryWarning: false), .thermalLimit)
        XCTAssertEqual(ready.withResources(audioBusy: false, powerSaving: true, tooHot: false, memoryWarning: false), .powerLimit)
        XCTAssertEqual(ready.withResources(audioBusy: false, powerSaving: false, tooHot: false, memoryWarning: true), .memoryLimit)
        for status in OnDeviceModelStatus.allCases where !status.isAvailable {
            XCTAssertEqual(status.withResources(audioBusy: false, powerSaving: false, tooHot: false, memoryWarning: false), status)
        }
    }

    /// After a vocal take the input stays open, and that take is what one wants to transcribe.
    func testAnInputLeftOpenInSilenceKeepsOnlyTheLanguageModelAway() {
        var now = StudioActivity()
        XCTAssertFalse(now.runs)
        XCTAssertFalse(now.keepsTheModelAway)
        now.inputOpen = true
        XCTAssertFalse(now.runs, "nothing is heard and nothing is recorded")
        XCTAssertTrue(now.keepsTheModelAway)
        now = StudioActivity()
        now.stalled = true
        XCTAssertFalse(now.runs, "an engine that could not start plays nothing and records nothing")
        XCTAssertTrue(now.keepsTheModelAway)
    }

    func testSoundARecordingAndFileWorkKeepEveryModelAway() {
        for work: WritableKeyPath<StudioActivity, Bool> in [\.sounds, \.records, \.files] {
            var now = StudioActivity()
            now[keyPath: work] = true
            XCTAssertTrue(now.runs)
            XCTAssertTrue(now.keepsTheModelAway)
        }
    }

    @MainActor
    func testBlockedRequestsNeverStartOrRetryAndNextExplicitRequestMayRun() async throws {
        var calls = 0
        for reason in OnDeviceModelStatus.allCases where !reason.isAvailable {
            do {
                _ = try await OnDeviceModelStatus.run(check: { reason }) { calls += 1; return 42 }
                XCTFail("Blocked request reached the model")
            } catch { XCTAssertEqual(error as? OnDeviceModelStatus, reason) }
        }
        XCTAssertEqual(calls, 0)
        let result = try await OnDeviceModelStatus.run(check: { .available }) { calls += 1; return 42 }
        XCTAssertEqual(result, 42)
        XCTAssertEqual(calls, 1)
    }

    @MainActor
    func testRecordingCancelsPendingWorkAndDiscardsItsLateResult() async {
        var recording = false
        var sawCancellation = false
        do {
            _ = try await OnDeviceModelStatus.run(check: { recording ? .audioPriority : .available }) {
                recording = true
                do { try await Task.sleep(for: .seconds(2)) } catch { sawCancellation = Task.isCancelled }
                return "late"
            }
            XCTFail("Pending model response escaped the recording guard")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .audioPriority) }
        XCTAssertTrue(sawCancellation)
    }

    @MainActor
    func testExpiredRequestCannotStartOrReturnALateAnswer() async {
        var calls = 0
        do {
            _ = try await OnDeviceModelStatus.run(check: { .available }, limit: .zero) {
                calls += 1
                return "should not start"
            }
            XCTFail("Expired request succeeded")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .responseTimeout) }
        XCTAssertEqual(calls, 0)
        do {
            _ = try await OnDeviceModelStatus.run(check: { .available }, limit: .milliseconds(25)) {
                try? await Task.sleep(for: .seconds(1))
                return "late"
            }
            XCTFail("Time limit ignored")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .responseTimeout) }
    }

    @MainActor
    func testResourceChangeTakesPriorityOverAnImmediateAdapterError() async {
        enum Failure: Error { case noAnswer }
        for reason in [OnDeviceModelStatus.audioPriority, .thermalLimit, .powerLimit, .memoryLimit] {
            var status = OnDeviceModelStatus.available
            do {
                _ = try await OnDeviceModelStatus.run(check: { status }) { () throws -> String in
                    status = reason
                    throw Failure.noAnswer
                }
                XCTFail("Interrupted operation succeeded")
            } catch { XCTAssertEqual(error as? OnDeviceModelStatus, reason) }
        }
        do {
            _ = try await OnDeviceModelStatus.run(check: { .available }) { () throws -> String in
                throw Failure.noAnswer
            }
            XCTFail("Missing adapter error")
        } catch { XCTAssertTrue(error is Failure) }
    }

    @MainActor
    func testImmediatePressureAtDeliveryAndUserCancellationBothDiscardResults() async {
        var status = OnDeviceModelStatus.available
        do {
            _ = try await OnDeviceModelStatus.run(check: { status }) {
                status = .thermalLimit
                return "stale"
            }
            XCTFail("Returned a stale response")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .thermalLimit) }
        let work = Task { @MainActor in
            try await OnDeviceModelStatus.run(check: { .available }) {
                try? await Task.sleep(for: .seconds(1))
                return "cancelled"
            }
        }
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancellation ignored") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    /// Heat, Low Power Mode and a memory warning tell nobody that they changed. One quick attempt of
    /// three is enough, however busy the test machine is.
    @MainActor
    func testWhatNobodyReportsStopsTheModelAtTheNextLook() async {
        var quickest = Duration.seconds(9)
        for _ in 0..<3 {
            var hot = false
            let start = ContinuousClock.now
            do {
                _ = try await OnDeviceModelStatus.run(check: { hot ? .thermalLimit : .available }) {
                    hot = true
                    try? await Task.sleep(for: .seconds(2))
                    return "late"
                }
                XCTFail("The model went on in the heat")
            } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .thermalLimit) }
            quickest = min(quickest, start.duration(to: .now))
        }
        XCTAssertLessThan(quickest, .milliseconds(600))
    }

    // MARK: - Audio between two looks

    /// What the check reads of the app's controllers: the transport, the heat, and something that is
    /// no reason to stop.
    @MainActor @Observable
    final class Desk {
        var isPlaying = false
        var isHot = false
        var page = 0
        var status: OnDeviceModelStatus {
            if page >= 0, isPlaying { return .audioPriority }
            return isHot ? .thermalLimit : .available
        }
    }

    /// A main-actor job of its own, as a tap on Play and a tap on Stop are.
    @MainActor private func nextJob() async { await Task { @MainActor in }.value }

    /// Play and Stop both fall between two looks 250 ms apart, and the model answers after both.
    @MainActor
    func testAudioThatStartsAndStopsBetweenTwoLooksDiscardsTheAnswer() async {
        let desk = Desk()
        let sound = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(20))
            desk.isPlaying = true
            try? await Task.sleep(for: .milliseconds(60))
            desk.isPlaying = false
        }
        do {
            _ = try await OnDeviceModelStatus.run(check: { desk.status }) {
                await sound.value
                return "late"
            }
            XCTFail("The model answered over audio nobody saw")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .audioPriority) }
    }

    /// The first look falls 250 ms after the start. One quick attempt of five shows that the model
    /// did not have to wait for it, however busy the test machine is.
    @MainActor
    func testAudioCancelsTheModelAtOnceAndNotAtTheNextLook() async {
        var quickest = Duration.seconds(9)
        for _ in 0..<5 {
            let desk = Desk()
            var sawCancellation = false
            let start = ContinuousClock.now
            do {
                _ = try await OnDeviceModelStatus.run(check: { desk.status }) {
                    desk.isPlaying = true
                    do { try await Task.sleep(for: .seconds(2)) } catch { sawCancellation = Task.isCancelled }
                    return "late"
                }
                XCTFail("Pending model response escaped the audio guard")
            } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .audioPriority) }
            XCTAssertTrue(sawCancellation)
            quickest = min(quickest, start.duration(to: .now))
        }
        XCTAssertLessThan(quickest, .milliseconds(200))
    }

    @MainActor
    func testOtherChangesLetTheAnswerThroughAndAudioAfterThemStillDiscardsIt() async throws {
        let desk = Desk()
        var calls = 0
        let answer = try await OnDeviceModelStatus.run(check: { desk.status }) {
            calls += 1
            for _ in 0..<5 { desk.page += 1; await self.nextJob() }
            return 42
        }
        XCTAssertEqual(answer, 42)
        XCTAssertEqual(calls, 1)
        // Often, because the answer and the reason to stop race each other here.
        for _ in 0..<200 {
            do {
                _ = try await OnDeviceModelStatus.run(check: { desk.status }) {
                    for _ in 0..<5 { desk.page += 1; await self.nextJob() }
                    desk.isPlaying = true
                    await self.nextJob()
                    desk.isPlaying = false
                    return "late"
                }
                return XCTFail("An answer over audio got through")
            } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .audioPriority) }
        }
        let next = try await OnDeviceModelStatus.run(check: { desk.status }) { 7 }
        XCTAssertEqual(next, 7, "the reason belongs to one request")
    }

    /// The sentence the musician reads names what stopped the model, not what came after it.
    @MainActor
    func testTheFirstReasonStaysForTheRequest() async {
        let desk = Desk()
        let watch = RequestWatch { desk.status }
        watch.follow()
        XCTAssertEqual(watch.look(), .available)
        desk.isPlaying = true
        await nextJob()
        desk.isPlaying = false
        XCTAssertEqual(watch.look(), .audioPriority, "the audio is over, the request saw it")
        desk.isHot = true
        await nextJob()
        XCTAssertEqual(watch.look(), .audioPriority)
    }

    @MainActor
    func testAFinishedRequestLooksNoFurther() async throws {
        let desk = Desk()
        var looks = 0
        _ = try await OnDeviceModelStatus.run(check: { looks += 1; return desk.status }) { 1 }
        let atTheEnd = looks
        for _ in 0..<3 {
            desk.isPlaying.toggle()
            await nextJob()
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(looks, atTheEnd)
    }
}
