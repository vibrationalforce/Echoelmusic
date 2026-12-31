import XCTest
@testable import EchoelCore
#if canImport(Metal)
import Metal
#endif

/// Exercise the production Field fragment and its packed look, including the final dither.
final class FieldVoxelMetalTests: XCTestCase {
    func testStudioVoxelPixelsMatchSwiftAndRepeatAfterChangingTheMaterial() throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else {
            throw XCTSkip("Voxel readback needs a Metal device with shared textures")
        }
        let program = FieldShader.field
        let library = try device.makeLibrary(source: program.source, options: nil)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = try XCTUnwrap(library.makeFunction(name: program.vertexFunction))
        pipeline.fragmentFunction = try XCTUnwrap(library.makeFunction(name: program.fragmentFunction))
        pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        let state = try device.makeRenderPipelineState(descriptor: pipeline)
        let queue = try XCTUnwrap(device.makeCommandQueue())

        func frame(_ mix: Int) -> FieldLookMotion.Shown {
            FieldVoxel.studioFrame(seed: 776, frame: 37, fps: 30,
                                   material: FieldVoxelMaterial(surface: .copper, mixPercent: mix))
        }
        for (width, height) in [(128, 72), (72, 128)] {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                                                                     width: width, height: height, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = .renderTarget
            let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
            let look = frame(70)
            let first = try render(look, into: target, state: state, queue: queue)
            compare(first, width: width, height: height, look: look)
            let unmixed = try render(frame(0), into: target, state: state, queue: queue)
            XCTAssertFalse(first == unmixed, "Material mix must reach the rendered picture")
            let replay = try render(frame(70), into: target, state: state, queue: queue)
            XCTAssertTrue(first == replay, "Rebuilding the shot must restore every pixel on this GPU")
        }
        #else
        throw XCTSkip("Voxel readback requires Metal")
        #endif
    }

    #if canImport(Metal)
    private func render(_ look: FieldLookMotion.Shown, into target: MTLTexture, state: MTLRenderPipelineState,
                        queue: MTLCommandQueue) throws -> [UInt8] {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(buffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(state)
        // The studio shot has no live touches, display compensation, plate or weave.
        var field = [Float](repeating: 0, count: 16 + FieldShader.touchWordCount)
        field[0] = Float(target.width) / Float(target.height)
        let plate = [Float](repeating: 0, count: 6 * 4 + 4)
        let weave = BarWeave.words(position: 0, seed: 0, light: 0)
        try field.withUnsafeBytes { bytes in
            encoder.setFragmentBytes(try XCTUnwrap(bytes.baseAddress), length: bytes.count, index: 0)
        }
        try plate.withUnsafeBytes { bytes in
            encoder.setFragmentBytes(try XCTUnwrap(bytes.baseAddress), length: bytes.count, index: 1)
        }
        var words = FieldShader.LookUniforms(look)
        encoder.setFragmentBytes(&words, length: MemoryLayout<FieldShader.LookUniforms>.stride, index: 2)
        try weave.withUnsafeBytes { bytes in
            encoder.setFragmentBytes(try XCTUnwrap(bytes.baseAddress), length: bytes.count, index: 3)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
        XCTAssertEqual(buffer.status, .completed)
        let rowBytes = 4 * target.width
        let region = MTLRegionMake2D(0, 0, target.width, target.height)
        var result = [UInt8](repeating: 0, count: rowBytes * target.height)
        try result.withUnsafeMutableBytes { bytes in
            target.getBytes(try XCTUnwrap(bytes.baseAddress), bytesPerRow: rowBytes, from: region, mipmapLevel: 0)
        }
        return result
    }

    private func compare(_ pixels: [UInt8], width: Int, height: Int, look: FieldLookMotion.Shown) {
        let aspect = Double(width) / Double(height)
        var outliers = 0, lit = 0, opaque = 0
        var total = 0.0
        for y in 0..<height {
            // Texture rows are top-down. The Field's full-screen triangle places v = 0 at the bottom.
            let v = 1 - (Double(y) + 0.5) / Double(height)
            for x in 0..<width {
                let i = (y * width + x) * 4
                let actual = ToneLight.RGB(encodedRed: Double(pixels[i + 2]) / 255,
                                           green: Double(pixels[i + 1]) / 255, blue: Double(pixels[i]) / 255)
                let expected = FieldVoxel.colour(u: (Double(x) + 0.5) / Double(width), v: v,
                                                 aspect: aspect, shown: look.voxel)
                let red = abs(actual.red - expected.red)
                let green = abs(actual.green - expected.green)
                let blue = abs(actual.blue - expected.blue)
                total += red + green + blue
                if max(red, green, blue) > 0.009 { outliers += 1 }
                if actual.peak > 0.01 { lit += 1 }
                if pixels[i + 3] == 255 { opaque += 1 }
            }
        }
        let count = width * height
        XCTAssertEqual(opaque, count)
        XCTAssertGreaterThan(lit, count / 100, "Dither alone cannot pass as a scene")
        // Compare in linear sRGB. Allow half a linear byte of dither plus sRGB quantization,
        // and a small set of edge hits differing between Float and Double.
        XCTAssertLessThanOrEqual(outliers, count / 200)
        XCTAssertLessThan(total / Double(count * 3), 0.0035)
    }
    #endif
}
