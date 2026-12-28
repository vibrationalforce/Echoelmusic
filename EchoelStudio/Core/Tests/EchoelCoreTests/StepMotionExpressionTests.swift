import Foundation
import XCTest
@testable import EchoelCore

final class StepMotionExpressionTests: XCTestCase {
    private func performance(_ events: [(Int64, UInt8, UInt8, UInt8)]) throws -> Data {
        var capture = MPEPerformance()
        for (frame, status, first, second) in events {
            capture.receive(source: 1, frame: frame, status: status, first, second)
        }
        return try XCTUnwrap(capture.file(from: 0, until: 12_000, sampleRate: 48_000))
    }

    func testOneVoiceAndDimensionAtATimeWithUnevenTimestamps() throws {
        let data = try performance([
            (0, 0x91, 60, 110), (0, 0x92, 60, 110),
            (0, 0xd1, 0, 0), (0, 0xd2, 127, 0), (0, 0xb1, 74, 63),
            (1_200, 0xd1, 127, 0), (1_200, 0xb1, 74, 32),
            (4_800, 0xd1, 0, 0), (4_800, 0xd2, 1, 0)
        ])
        let source = try StepMotionExpression(recording: data)
        XCTAssertEqual(source.choices.map(\.channel), [2, 2, 3])
        XCTAssertEqual(source.choices.map(\.dimension), [.pressure, .slide, .pressure])
        XCTAssertEqual(Set(source.choices.map(\.id)).count, 3)
        let pressure = try XCTUnwrap(source.choices.first)
        let values = try source.contour(id: pressure.id, count: 5, verifying: data)
        XCTAssertEqual(values.count, 5)
        for (actual, expected) in zip(values, [0.0, 1, 2.0 / 3, 1.0 / 3, 0]) {
            XCTAssertEqual(actual, expected, accuracy: 1e-12)
        }
        let slide = try XCTUnwrap(source.choices.first { $0.dimension == .slide })
        XCTAssertEqual(try source.contour(id: slide.id, count: 2, verifying: data), [63.0 / 127, 32.0 / 127])
        let other = try XCTUnwrap(source.choices.last)
        XCTAssertEqual(try source.contour(id: other.id, count: 2, verifying: data), [1, 1.0 / 127])
    }

    func testWireOrderOneStepLimitsAndStaleTake() throws {
        let data = try performance([(0, 0x91, 60, 110), (100, 0xd1, 127, 0), (100, 0xd1, 32, 0)])
        let source = try StepMotionExpression(recording: data)
        let id = try XCTUnwrap(source.choices.first?.id)
        for count in [1, 64] {
            XCTAssertEqual(try source.contour(id: id, count: count, verifying: data),
                           Array(repeating: 32.0 / 127, count: count))
        }
        for count in [0, 65, Int.max] {
            XCTAssertThrowsError(try source.contour(id: id, count: count, verifying: data))
        }
        let changed = try performance([(0, 0x91, 60, 110), (100, 0xd1, 127, 0), (100, 0xd1, 33, 0)])
        XCTAssertThrowsError(try source.contour(id: id, count: 8, verifying: changed))
        XCTAssertThrowsError(try source.contour(id: -1, count: 8, verifying: data))
        XCTAssertThrowsError(try StepMotionExpression(recording: Data()))
    }

    func testNoManagerSharedChannelOrBendBleedsIntoMotion() throws {
        let data = try performance([
            (0, 0x91, 60, 110), (25, 0xd0, 44, 0), (50, 0xe1, 0, 64),
            (75, 0x91, 65, 110), (100, 0xd1, 127, 0), (150, 0xb1, 74, 99)
        ])
        XCTAssertTrue(try StepMotionExpression(recording: data).choices.isEmpty)
    }
}
