import AudioToolbox
import AVFoundation
import EchoelKernels
import Synchronization

/// Registered in the Studio process. The voice enters through the AU bus; the second track
/// enters through KeyInputHearing, as it does for the compressors. Both live and offline host
/// instances use their own banks at the sample rate negotiated for that graph.
public final class StudioVocoderUnit: AUAudioUnit, KeyInputHearing {
    public static func register() {
        AUAudioUnit.registerSubclass(Self.self, as: StandardEffectUnit.audioComponent(StudioVocoder.component),
                                     name: "Echoelmusic: Vocoder", version: 1)
    }

    private final class State: @unchecked Sendable {
        var kernel: StudioVocoder?
        var maximumFrames = 0
        let releaseIndex = Atomic<Int>(0)
        let resetRequested = Atomic<Bool>(false)
        let bypassed = Atomic<Bool>(false)
        // Borrowed on the render thread, cleared when the chain finishes, including on bypass.
        var left: UnsafePointer<Float>?
        var right: UnsafePointer<Float>?
    }
    private let state = State()
    private var inputs: AUAudioUnitBusArray?
    private var outputs: AUAudioUnitBusArray?
    private var tree: AUParameterTree?

    public override init(componentDescription: AudioComponentDescription,
                         options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        let input = try AUAudioUnitBus(format: format)
        let output = try AUAudioUnitBus(format: format)
        input.maximumChannelCount = 2
        output.maximumChannelCount = 2
        inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [input])
        outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [output])
        let parameter = AUParameterTree.createParameter(withIdentifier: "release", name: "Articulation Release",
            address: StudioVocoder.releaseAddress, min: 0, max: 2, unit: .indexed, unitName: nil,
            flags: [.flag_IsReadable, .flag_IsWritable], valueStrings: StudioVocoder.Release.allCases.map(\.title),
            dependentParameters: nil)
        tree = AUParameterTree.createTree(withChildren: [parameter])
        let state = state
        tree?.implementorValueObserver = { _, value in
            state.releaseIndex.store(StudioVocoder.Release(value: value).rawValue, ordering: .relaxed)
        }
        tree?.implementorValueProvider = { _ in Float(state.releaseIndex.load(ordering: .relaxed)) }
        maximumFramesToRender = 4096
    }

    public override var inputBusses: AUAudioUnitBusArray {
        inputs ?? AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])
    }
    public override var outputBusses: AUAudioUnitBusArray {
        outputs ?? AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [])
    }
    public override var parameterTree: AUParameterTree? {
        get { tree }
        set { tree = newValue }
    }

    public override var fullState: [String: Any]? {
        get {
            var saved = super.fullState ?? [:]
            saved[StudioVocoder.Release.key] = state.releaseIndex.load(ordering: .relaxed)
            return saved
        }
        set {
            super.fullState = newValue
            let release = StudioVocoder.Release(state: newValue)
            tree?.parameter(withAddress: StudioVocoder.releaseAddress)?.value = Float(release.rawValue)
        }
    }

    public override var fullStateForDocument: [String: Any]? {
        get { fullState }
        set { fullState = newValue }
    }

    public override var canProcessInPlace: Bool { true }
    public override var channelCapabilities: [NSNumber]? { [2, 2] }
    public override func shouldChange(to format: AVAudioFormat, for bus: AUAudioUnitBus) -> Bool {
        UnitFormat.accepts(format) && super.shouldChange(to: format, for: bus)
    }
    public override func allocateRenderResources() throws {
        let input = inputBusses[0].format
        let output = outputBusses[0].format
        guard UnitFormat.accepts(input), UnitFormat.accepts(output), input.sampleRate == output.sampleRate else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        try super.allocateRenderResources()
        state.kernel = StudioVocoder(sampleRate: output.sampleRate)
        state.maximumFrames = Int(maximumFramesToRender)
    }
    public override func deallocateRenderResources() {
        super.deallocateRenderResources()
        state.kernel = nil
        state.left = nil
        state.right = nil
        state.maximumFrames = 0
    }
    public override func reset() {
        super.reset()
        state.resetRequested.store(true, ordering: .releasing)
    }
    public override var shouldBypassEffect: Bool {
        get { state.bypassed.load(ordering: .acquiring) }
        set { state.bypassed.store(newValue, ordering: .releasing) }
    }

    public func hear(keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?) {
        state.left = keyLeft
        state.right = keyRight
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let state = state
        return { flags, timestamp, frameCount, bus, output, eventList, pull in
            guard bus == 0 else { return kAudioUnitErr_InvalidElement }
            let frames = Int(frameCount)
            guard frames <= state.maximumFrames else { return kAudioUnitErr_TooManyFramesToProcess }
            guard let kernel = state.kernel, let pull else { return kAudioUnitErr_NoConnection }
            let status = pull(flags, timestamp, frameCount, 0, output)
            guard status == noErr else { return status }
            let buffers = UnsafeMutableAudioBufferListPointer(output)
            guard buffers.count == 2,
                  Int(buffers[0].mDataByteSize) >= frames * MemoryLayout<Float>.size,
                  Int(buffers[1].mDataByteSize) >= frames * MemoryLayout<Float>.size,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
                return kAudioUnitErr_FormatNotSupported
            }
            if state.resetRequested.exchange(false, ordering: .acquiringAndReleasing) { kernel.reset() }
            let bypass = state.bypassed.load(ordering: .relaxed)
            if bypass { kernel.reset() }
            let start = RenderEvents.start(sampleTime: timestamp.pointee.mSampleTime)
            var done = 0
            var current = eventList
            kernel.setRelease(StudioVocoder.Release(rawValue: state.releaseIndex.load(ordering: .relaxed)) ?? .tight)
            while let event = current {
                let header = event.pointee.head
                if (header.eventType == .parameter || header.eventType == .parameterRamp),
                   event.pointee.parameter.parameterAddress == StudioVocoder.releaseAddress {
                    let offset = RenderEvents.offset(eventTime: header.eventSampleTime, start: start, done: done, frames: frames)
                    if !bypass, offset > done {
                        kernel.process(left: left + done, right: right + done,
                            carrierLeft: state.left?.advanced(by: done), carrierRight: state.right?.advanced(by: done), frames: offset - done)
                    }
                    done = offset
                    let release = StudioVocoder.Release(value: event.pointee.parameter.value)
                    kernel.setRelease(release)
                    state.releaseIndex.store(release.rawValue, ordering: .relaxed)
                }
                current = UnsafePointer(header.next)
            }
            if !bypass, frames > done {
                kernel.process(left: left + done, right: right + done,
                    carrierLeft: state.left?.advanced(by: done), carrierRight: state.right?.advanced(by: done), frames: frames - done)
            }
            if !bypass { flags.pointee.remove(.unitRenderAction_OutputIsSilence) }
            return noErr
        }
    }
}
