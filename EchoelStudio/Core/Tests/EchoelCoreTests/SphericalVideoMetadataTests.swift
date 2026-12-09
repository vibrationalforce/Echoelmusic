import Foundation
import XCTest
@testable import EchoelCore

final class SphericalVideoMetadataTests: XCTestCase {
    private func box(_ name: String, _ payload: Data) -> Data {
        var size = UInt32(payload.count + 8).bigEndian
        return withUnsafeBytes(of: &size) { Data($0) } + Data(name.utf8) + payload
    }

    private func movie(width: UInt16, height: UInt16, codec: String) -> Data {
        var visual = Data(repeating: 0, count: 78)
        visual[24] = UInt8(width >> 8)
        visual[25] = UInt8(truncatingIfNeeded: width)
        visual[26] = UInt8(height >> 8)
        visual[27] = UInt8(truncatingIfNeeded: height)
        let config = box(codec == "hvc1" ? "hvcC" : "avcC", Data([5, 6, 7, 8]))
        let table = box("stsd", Data([0, 0, 0, 0, 0, 0, 0, 1]) + box(codec, visual + config))
        return box("moov", box("trak", box("mdia", box("minf", box("stbl", table)))))
    }

    func testAddsFullSphereToBothVideoCodecsWithoutMovingTheMediaOrDuplicatingTheTag() throws {
        let chunk = box("mdat", Data([1, 4, 2, 8]))
        for codec in ["avc1", "hvc1"] {
            for fastStart in [true, false] {
                let header = movie(width: 1_920, height: 960, codec: codec)
                let source = fastStart ? header + chunk : chunk + header
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: file) }
                try source.write(to: file)
                try SphericalVideoMetadata.markNewExport(at: file)
                let first = try Data(contentsOf: file)
                XCTAssertEqual(first.range(of: chunk), source.range(of: chunk))
                XCTAssertNotNil(first.range(of: Data("sv3d".utf8)))
                XCTAssertNotNil(first.range(of: Data("equi".utf8)))
                try SphericalVideoMetadata.markNewExport(at: file)
                XCTAssertEqual(try Data(contentsOf: file), first)
            }
        }
    }

    func testWrongAspectOrBrokenHeaderFailsBeforeChangingTheExport() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for source in [movie(width: 1_920, height: 1_080, codec: "avc1"),
                       box("moov", Data([0, 0, 255, 255, 116, 114, 97, 107])),
                       box("moov", Data([255, 255, 255, 255, 116, 114, 97, 107])),
                       box("moov", Data()), Data([0, 1, 2])] {
            try source.write(to: file)
            XCTAssertThrowsError(try SphericalVideoMetadata.markNewExport(at: file))
            XCTAssertEqual(try Data(contentsOf: file), source)
        }
    }
}
