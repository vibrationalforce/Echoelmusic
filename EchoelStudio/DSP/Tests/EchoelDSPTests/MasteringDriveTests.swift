import Foundation
import XCTest
@testable import EchoelDSP

final class MasteringDriveTests: XCTestCase {
    func testLinkedDriveAtFourSampleRates() {
        for rate in [44100.0,48000,96000,192000] {
            var d = MasteringDrive(); d.prepare(rate: rate)
            d.configure(manual: 3, calibration: nil); XCTAssertEqual(d.currentDB, 3); XCTAssertFalse(d.moving)
            d.configure(manual: 4, calibration: nil); XCTAssertEqual(d.currentDB, 4)
            d.configure(manual: 4, calibration: .init(target: -8.125, reference: -12.3, referenceGain: 4))
            XCTAssertTrue(d.active && d.moving)
            let first = d.tickDB(); XCTAssertGreaterThan(first, 4); XCTAssertLessThan(first, 8.175)
            for _ in 1..<Int(rate * 0.1) { _ = d.tickDB() }
            XCTAssertLessThan(abs(d.currentDB - 8.175), 0.03)
            d.configure(manual: 4, calibration: .init(target: -20.125, reference: -12.3, referenceGain: 4))
            let before = d.currentDB; XCTAssertLessThan(d.tickDB(), before)
            for _ in 0..<Int(rate * 0.1) { _ = d.tickDB() }
            d.configure(manual: 4, calibration: nil); XCTAssertTrue(d.moving && !d.active)
            for _ in 0..<Int(rate) { _ = d.tickDB() }
            XCTAssertEqual(d.currentDB, 4); XCTAssertFalse(d.moving)
            d.configure(manual: 2, calibration: .init(target: -5, reference: -90, referenceGain: 0))
            XCTAssertFalse(d.active); XCTAssertEqual(d.currentDB, 2)
            d.configure(manual: 2, calibration: .init(target: -5, reference: -50, referenceGain: 0, response: 0.1))
            XCTAssertTrue(d.active && d.limited)
            for _ in 0..<Int(rate) { _ = d.tickDB() }
            XCTAssertEqual(d.currentDB, 18)
            d.prepare(rate: rate); d.configure(manual: 0, calibration: .init(target: -25, reference: -10, referenceGain: 0))
            XCTAssertEqual(d.currentDB, -15); XCTAssertFalse(d.moving)
        }
    }

    private func measure(_ settings: Deepmaster.Settings) -> Double {
        let rate = 48000.0
        let d = Deepmaster(sampleRate: rate, settings: settings)
        var samples = [Float]()
        samples.reserveCapacity(192000)
        for n in 0..<192000 {
            let x = 0.08 * sin(2 * Double.pi * 1000 * Double(n) / rate)
            let y = d.tick(x, x)
            if n >= d.latency { samples.append(Float(y.0)) }
        }
        var meter = LoudnessMeter(sampleRate: rate)
        samples.withUnsafeBufferPointer { p in
            if let a = p.baseAddress { meter.process(left: a, right: a, count: p.count) }
        }
        return meter.integratedLoudness
    }

    func testDigitalEngineMatchesARepeatableUnlimitedFixture() {
        var settings = Deepmaster.Settings()
        let reference = measure(settings)
        XCTAssertTrue(reference.isFinite)
        for target in [-24.125, -18.375, -14.125] {
            settings.linkedLoudness = .init(target: target, reference: reference, referenceGain: 0)
            XCTAssertEqual(measure(settings), target, accuracy: 0.2)
        }
    }

    func testDisabledCalibrationIsStoredButCannotDriveTheLimiter() throws {
        var settings = Deepmaster.Settings()
        settings.linkedLoudness = .init(target: -8.125, reference: -24, referenceGain: 2, response: 0.75, enabled: false)
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(Deepmaster.Settings.self, from: encoded)
        XCTAssertEqual(decoded, settings)
        let master = Deepmaster(sampleRate: 48000, settings: decoded, live: true)
        XCTAssertEqual(master.linkedGainDB, 0)
        XCTAssertEqual(master.settings.linkedLoudness, settings.linkedLoudness)
    }

    func testLinkedSettingsRecallAndLegacyDecode() throws {
        var settings = Deepmaster.Settings()
        let legacy = try JSONEncoder().encode(settings)
        XCTAssertNil(try JSONDecoder().decode(Deepmaster.Settings.self, from: legacy).linkedLoudness)
        settings.linkedLoudness = .init(target: -8.125, reference: -12.3, referenceGain: 4)
        XCTAssertEqual(try JSONDecoder().decode(Deepmaster.Settings.self, from: JSONEncoder().encode(settings)), settings)
        let d = Deepmaster(sampleRate: 48000, settings: settings, live: true)
        XCTAssertEqual(d.linkedGainDB, 8.175, accuracy: 1e-10)
        _ = d.tick(0.01, 0.01)
        settings.linkedLoudness?.target = -20.125
        d.settings = settings
        XCTAssertEqual(d.linkedGainDB, 8.175, accuracy: 1e-10)
        _ = d.tick(0.01, 0.01)
        XCTAssertLessThan(d.linkedGainDB, 8.175)
        d.reset()
        XCTAssertEqual(d.linkedGainDB, -3.825, accuracy: 1e-10)
    }
}
