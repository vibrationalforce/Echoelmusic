import XCTest
@testable import EchoelCore
#if canImport(Metal)
import Metal
#endif

final class FractalMetalTests: XCTestCase {
    func testUniformContract() throws {
        let renderer = FractalRenderer.Prepared(FractalScene())
        let w = try XCTUnwrap(renderer.metalWords(width:64,height:48))
        XCTAssertEqual(w.count,6)
        XCTAssertEqual(MemoryLayout<SIMD4<Float>>.stride,16)
        XCTAssertEqual(w[5],SIMD4(64,48,0,0))
        XCTAssertNil(renderer.metalWords(width:0,height:48))
        XCTAssertTrue(w.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite })
    }

    func testMetalReadbackAgainstCPUReference() throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let library = try device.makeLibrary(source:FractalMetalProgram.source,options:nil)
        let function = try XCTUnwrap(library.makeFunction(name:FractalMetalProgram.kernelName))
        let pipeline = try device.makeComputePipelineState(function:function)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let width=48,height=32,count=width*height
        for form in FractalForm.allCases {
            var scene=FractalScene(); scene.form=form
            let renderer=FractalRenderer.Prepared(scene)
            let words=try XCTUnwrap(renderer.metalWords(width:width,height:height))
            let input=try XCTUnwrap(words.withUnsafeBytes { bytes in
                bytes.baseAddress.flatMap { address in
                    device.makeBuffer(bytes: address, length: bytes.count, options: .storageModeShared)
                }
            })
            let output=try XCTUnwrap(device.makeBuffer(length:count*16,options:.storageModeShared))
            let cmd=try XCTUnwrap(queue.makeCommandBuffer())
            let encoder=try XCTUnwrap(cmd.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline); encoder.setBuffer(input,offset:0,index:0); encoder.setBuffer(output,offset:0,index:1)
            encoder.dispatchThreads(MTLSize(width:width,height:height,depth:1),threadsPerThreadgroup:MTLSize(width:8,height:4,depth:1))
            encoder.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
            XCTAssertEqual(cmd.status,.completed)
            let pixels=output.contents().bindMemory(to:SIMD4<Float>.self,capacity:count)
            var total=0.0, disagreement=0
            for y in 0..<height { for x in 0..<width {
                let a=renderer.pixel(u:(Double(x)+0.5)/Double(width),v:1-(Double(y)+0.5)/Double(height),aspect:Double(width)/Double(height))
                let b=pixels[y*width+x]
                for c in 0..<3 { XCTAssertTrue((0...1).contains(b[c])); total+=abs(a.rgb[c]-Double(b[c])) }
                if a.hit != (b.w>0.5) { disagreement+=1 }
            }}
            XCTAssertLessThan(total/Double(3*count),0.08,form.rawValue)
            XCTAssertLessThan(Double(disagreement)/Double(count),0.05,form.rawValue)
        }
        #else
        throw XCTSkip("Metal readback requires an Apple GPU")
        #endif
    }
}
