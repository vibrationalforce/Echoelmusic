import EchoelCore
import XCTest
#if canImport(Metal)
import Metal
#endif

/// Draw the actual composite into an off-screen sRGB texture, never onto a display.
final class DisplayFlickerMetalTests: XCTestCase {
    func testCompositeUsesFinalPixelAndExportBypass() throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else {
            throw XCTSkip("Needs Metal with shared textures")
        }
        let program = FieldShader.layer
        let library = try device.makeLibrary(source: program.source, options: nil)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = try XCTUnwrap(library.makeFunction(name: program.vertexFunction))
        pipeline.fragmentFunction = try XCTUnwrap(library.makeFunction(name: program.fragmentFunction))
        pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        let state = try device.makeRenderPipelineState(descriptor: pipeline)
        let queue = try XCTUnwrap(device.makeCommandQueue())

        // BGRA. With the video coefficient zero the final composite is exactly the Field.
        let pixels: [UInt8] = [0,0,0,255, 255,255,255,255, 0,0,255,255, 10,20,45,255,
                               245,15,12,255, 32,240,64,255, 0,0,3,255, 50,170,210,255]
        let width = pixels.count / 4
        let region = MTLRegionMake2D(0, 0, width, 1)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                                                                 width: width, height: 1, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .renderTarget]
        let input = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let output = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        try pixels.withUnsafeBytes { bytes in
            input.replace(region: region, mipmapLevel: 0, withBytes: try XCTUnwrap(bytes.baseAddress),
                          bytesPerRow: pixels.count)
        }
        for low in [false, true] {
            var display = DisplayFlickerCompensation()
            let frame = display.advance(at: 0, lowFlicker: low)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = output
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(buffer.makeRenderCommandEncoder(descriptor: pass))
            encoder.setRenderPipelineState(state)
            let words: [Float] = [1,0,0,1,0,0, Float(width),1,0, 0,1,0, Float(frame.strength)]
            try words.withUnsafeBytes { bytes in
                encoder.setFragmentBytes(try XCTUnwrap(bytes.baseAddress), length: bytes.count, index: 0)
            }
            encoder.setFragmentTexture(input, index: 0)
            encoder.setFragmentTexture(input, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            XCTAssertEqual(buffer.status, .completed)
            var result = [UInt8](repeating: 0, count: pixels.count)
            try result.withUnsafeMutableBytes { bytes in
                output.getBytes(try XCTUnwrap(bytes.baseAddress), bytesPerRow: pixels.count, from: region, mipmapLevel: 0)
            }
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let rgb = ToneLight.RGB(encodedRed: Double(pixels[i + 2]) / 255,
                                        green: Double(pixels[i + 1]) / 255, blue: Double(pixels[i]) / 255)
                let expected = frame.colour(rgb).encoded
                XCTAssertEqual(Double(result[i]), expected.blue * 255, accuracy: 1.1)
                XCTAssertEqual(Double(result[i + 1]), expected.green * 255, accuracy: 1.1)
                XCTAssertEqual(Double(result[i + 2]), expected.red * 255, accuracy: 1.1)
                XCTAssertEqual(result[i + 3], 255)
            }
        }
        #else
        throw XCTSkip("Metal readback requires an Apple GPU")
        #endif
    }
}
