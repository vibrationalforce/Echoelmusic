import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Roles are prompts for the patch check. No assumption about a driver's channel order,
/// bass management or the relationship between program LFE and physical subwoofers.
private enum SpeakerGroup: String, CaseIterable {
    case mono = "Mono", stereo = "Stereo", twoOne = "2.1", twoTwo = "2.2", quad = "Quad"
    case five = "5.1", fiveTwo = "5.1.2", fiveFour = "5.1.4"
    case seven = "7.1", sevenTwo = "7.1.2", sevenFour = "7.1.4", sevenSix = "7.1.6"
    case nineFour = "9.1.4", nineSix = "9.1.6", large = "22.2"
    case custom = "Custom / PA / zones"

    func labels(count: Int) -> [String] {
        let front = ["Left", "Right"]
        let side = ["Side L", "Side R"]
        let back = ["Rear L", "Rear R"]
        let five = front + ["Centre", "Sub feed", "Surround L", "Surround R"]
        let seven = front + ["Centre", "Sub feed"] + side + back
        let nine = seven + ["Wide L", "Wide R"]
        let mid = ["Top middle L", "Top middle R"]
        let four = ["Top front L", "Top front R", "Top rear L", "Top rear R"]
        switch self {
        case .mono: return ["Mono"]
        case .stereo: return front
        case .twoOne: return front + ["Sub 1"]
        case .twoTwo: return front + ["Sub 1", "Sub 2"]
        case .quad: return front + back
        case .five: return five
        case .fiveTwo: return five + mid
        case .fiveFour: return five + four
        case .seven: return seven
        case .sevenTwo: return seven + mid
        case .sevenFour: return seven + four
        case .sevenSix: return seven + four + mid
        case .nineFour: return nine + four
        case .nineSix: return nine + four + mid
        case .large:
            let main = (1...10).map { "Middle \($0)" }
            let upper = (1...9).map { "Upper \($0)" }
            return main + upper + ["Lower L", "Lower centre", "Lower R", "Sub 1", "Sub 2"]
        case .custom: return (0..<count).map { "Zone or speaker \($0 + 1)" }
        }
    }
}

private struct SpeakerPass {
    let label: String
    var positions: [RoomResponse] = []
    var check: RoomResponse?
    var cuts: [RoomCut] { RoomMeasurement.corrections(positions) }

    var verified: Bool {
        guard let last = positions.last, let check else { return false }
        return RoomMeasurement.acceptsVerification(before: last, after: check, cuts: cuts)
    }
}

struct RoomToolsView: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(StreamingController.self) private var streaming
    @Environment(RecordController.self) private var recording
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var mic: RoomMic = .device
    @State private var group: SpeakerGroup = .stereo
    @State private var dimensions = [Double?](repeating: nil, count: 3)
    @State private var connection: RoomConnection?
    @State private var probe: RoomProbe?
    @State private var input = 0
    @State private var output = 0
    @State private var role = 0
    @State private var passes: [Int: SpeakerPass] = [:]
    @State private var calibration: String?
    @State private var picking = false
    @State private var confirmed = false
    @State private var message = ""
    @State private var task: Task<Void, Never>?
    @State private var advice = ""

    var body: some View {
        NavigationStack {
            Form {
                if task != nil {
                    Section {
                        ProgressView(message)
                        Button("Stop and close measurement", role: .destructive) { cancel() }
                            .frame(minHeight: 44)
                    }
                } else {
                    if !message.isEmpty { Section { Text(message) } }
                    if let connection {
                        patch(connection)
                        if let pass = passes[output] { result(pass) }
                        summary(connection)
                    } else {
                        live
                        profile
                        geometry
                        prepare
                    }
                }
            }
            .navigationTitle("Room and Live Mic")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { selection in
                do { try importMic(selection.get()) }
                catch { calibration = nil; message = "Choose a local UTF-8 mic response file up to 1 MB. Check the columns and frequency range." }
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear { cancel() }
        .onChange(of: streaming.isOn) { _, on in if on { cancel() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active && probe != nil { cancel() } }
        .task(id: connection) {
            guard let connection, let probe else { return }
            while !Task.isCancelled {
                guard valid(connection, probe) else {
                    cancel()
                    message = "Stopped. Check for input overload, interruption or a changed audio connection."
                    return
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }

    private var live: some View {
        Section("Live mic · experimental") {
            if engine.micsMuted {
                Text("All track input monitoring is muted. Direct hardware monitoring is separate.")
                Button("Resume track monitoring") { engine.muteMonitoredMics(false) }
            } else if engine.monitoredMics.isEmpty {
                Text("Monitor a mic on an audio track through a wired route to enable feedback reduction.")
            } else {
                Picker("Reduce feedback", selection: Binding(get: { engine.feedbackInput ?? -1 },
                                                               set: { engine.selectFeedback($0 == -1 ? nil : $0) })) {
                    Text("Off").tag(-1)
                    ForEach(engine.monitoredMics, id: \.self) { Text("Input \($0 + 1)").tag($0) }
                }
                if engine.feedbackInput != nil {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        let hz = engine.feedbackHz
                        Text(hz > 0 ? "Cut near \(Int(hz.rounded())) Hz" : "Listening for a rising tone")
                    }
                    Button("Mute monitored mics", role: .destructive) { engine.muteMonitoredMics(true) }
                        .frame(minHeight: 44)
                    Button("Reset filter") { engine.selectFeedback(engine.feedbackInput) }
                    Button("Turn off reduction") { engine.selectFeedback(nil) }
                }
            }
            Text("One narrow cut on the monitored input, including its sends. The dry take stays unchanged. Direct mixer paths bypass this filter. It can miss feedback or catch a note. Keep the hardware mute within reach.")
                .font(.footnote)
        }
    }

    @ViewBuilder private var profile: some View {
        if let profile = engine.roomProfile {
            Section("Playback · \(profile.output.name)") {
                Toggle("Room EQ", isOn: Binding(get: { engine.roomEnabled }, set: { engine.enableRoom($0) }))
                ForEach(profile.cuts.keys.sorted(), id: \.self) { key in
                    Text("Out \(key + 1) · \(description(profile.cuts[key] ?? []))")
                }
                Text("Session only. Starting a stream, rebuilding audio or changing route clears this profile. Exports stay unchanged.")
                Button("Clear profile", role: .destructive) { engine.discardRoomProfile() }
            }
        }
    }

    private var geometry: some View {
        Section("1 · Room dimensions · optional") {
            NavigationLink("Scan with LiDAR") {
                RoomScanView { length, width, height in dimensions = [length, width, height] }
            }.disabled(streaming.isOn || engine.isPlaying || recording.isRecording)
            ForEach(0..<3, id: \.self) { i in
                let title = ["Length", "Width", "Height"][i]
                LabeledContent("\(title) (m)") {
                    TextField(title, value: $dimensions[i], format: .number.precision(.fractionLength(0...2)))
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
            }
            let modes = dimensions.compactMap { $0 }.filter { (0.5...100).contains($0) }.map { Int((171.5 / $0).rounded()) }
            if modes.count == 3 {
                Text("First axial modes near \(modes.map { String($0) }.joined(separator: ", ")) Hz for a rectangular room. Estimates only. Check with the microphone.")
            }
        }
    }

    private var prepare: some View {
        Section("2 · Measurement setup") {
            Picker("Layout", selection: $group) {
                ForEach(SpeakerGroup.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Microphone", selection: $mic) {
                ForEach(RoomMic.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if mic == .calibrated {
                Button(calibration == nil ? "Load mic calibration…" : "Replace calibration…") { picking = true }
                Text("Match the serial number and angle. Use a response file with Hz and dB columns spanning 40–1280 Hz.")
            } else {
                Text("Relative check only. Keep the mic orientation fixed. Uncalibrated cuts are limited to 3 dB below 300 Hz.")
            }
            Text("Connect wired speakers. Stop playback and streaming. Close track inputs and turn off Headphone Spatial. Preparing opens the mic without a tone and clears any prior profile. No mic recording is saved.")
            if engine.isInputOpen && !recording.isRecording && engine.roomProbe == nil {
                Button("Disarm and close track input") { recording.closeInput() }
            }
            Button("Check audio connections", action: connect)
                .disabled(!engine.canMeasureRoom || streaming.isOn || recording.isRecording || (mic == .calibrated && calibration == nil))
        }
    }

    @ViewBuilder private func patch(_ connection: RoomConnection) -> some View {
        let labels = group.labels(count: connection.output.channels)
        Section("3 · Check the patch") {
            Text("\(connection.inputName) → \(connection.output.name) · \(Int(connection.output.rate)) Hz")
            if labels.count > connection.output.channels {
                Text("\(group.rawValue) needs \(labels.count) separate outputs. This route offers \(connection.output.channels). Choose a smaller group or a custom setup.")
            } else {
                Picker("Mic input", selection: $input) {
                    ForEach(0..<connection.channels, id: \.self) { Text("In \($0 + 1)").tag($0) }
                }.disabled(!passes.isEmpty).onChange(of: input) { confirmed = false }
                Picker("Speaker", selection: $role) {
                    ForEach(labels.indices, id: \.self) { Text(labels[$0]).tag($0) }
                }.onChange(of: role) { _, next in
                    output = passes.first(where: { $0.value.label == labels[next] })?.key ?? next
                    confirmed = false
                }
                Picker("Physical output", selection: $output) {
                    ForEach(0..<connection.output.channels, id: \.self) { Text("Out \($0 + 1)").tag($0) }
                }.onChange(of: output) { confirmed = false; advice = "" }
                Text("Use the speaker controller with crossovers engaged. Disconnect headphones. Mute direct mic monitoring and loopbacks. Start with hardware volume low. Keep a physical mute ready.")
                Toggle("I checked this speaker path", isOn: $confirmed)
                let conflict = passes.contains { ($0.key == output) != ($0.value.label == labels[role]) }
                if conflict {
                    Text("That output or speaker already belongs to another pass. Keep the mapping or reset the pass.")
                } else {
                    measureButtons(labels[role])
                }
            }
        }
    }

    @ViewBuilder private func measureButtons(_ label: String) -> some View {
        let count = passes[output]?.positions.count ?? 0
        Text(count == 0 ? "Place the mic at ear height at the listening position. Stay quiet for five seconds."
             : "For another position move 20–30 cm to either side. For verification keep the last position and gain unchanged.")
        if count < 5 {
            Button("Measure position \(count + 1) · Out \(output + 1)") { measure(label, verify: false) }
                .disabled(!confirmed)
        }
        if let pass = passes[output], !pass.cuts.isEmpty {
            Button("Verify with EQ · Out \(output + 1)") { measure(label, verify: true) }
                .disabled(!confirmed)
        }
    }

    private func result(_ pass: SpeakerPass) -> some View {
        Section("4 · \(pass.label) · Out \(output + 1)") {
            if let last = pass.positions.last {
                RoomCurve(dry: last, check: pass.check)
                Text("\(pass.positions.count) position(s) · estimated SNR \(Int(last.snrDB.rounded())) dB")
                if pass.cuts.isEmpty {
                    Text("No consistent peak needs a cut. Leave this output unchanged.")
                } else {
                    Text(description(pass.cuts))
                    if let check = pass.check {
                        ForEach(pass.cuts, id: \.hz) { cut in
                            if let i = last.frequencies.firstIndex(of: cut.hz) {
                                let change = last.levelsDB[i] - check.levelsDB[i]
                                Text("\(Int(cut.hz.rounded())) Hz · \(NumberText.string(change, decimals: 1, unit: "dB")) reduction")
                            }
                        }
                        Text(pass.verified ? "Check passed at the last position." : "Check failed. This output will stay dry.")
                    } else {
                        Text("Verify the proposed cuts at the same spot before using them.")
                    }
                }
                if OnDeviceModel.status.isAvailable {
                    Button("Ask EchoelAI for the next step") { ask(pass) }
                    if !advice.isEmpty { Text(advice) }
                }
            }
            Button("Reset this output", role: .destructive) { passes[output] = nil; confirmed = false; advice = "" }
        }
    }

    private func summary(_ connection: RoomConnection) -> some View {
        let verified = passes.filter { $0.value.verified }.mapValues { $0.cuts }
        return Section("5 · Review \(group.rawValue)") {
            ForEach(passes.keys.sorted(), id: \.self) { key in
                if let pass = passes[key] {
                    Text("\(pass.label) → \(key + 1) · \(pass.verified ? "EQ verified" : "Unchanged")")
                }
            }
            Text("Only listed and verified outputs receive cuts. Measure each remaining speaker separately. Keep subwoofer alignment and delays in the speaker controller.")
            Button("Use EQ on \(verified.count) verified output(s)") {
                guard let probe, valid(connection, probe) else { cancel(); return }
                engine.finishRoom(keeping: RoomProfile(output: connection.output, cuts: verified))
                clear()
                message = engine.roomEnabled ? "Room EQ on. Play music to compare with bypass." : "The playback route changed. EQ stays off."
            }.disabled(verified.isEmpty)
            Button("End without EQ", role: .cancel) { cancel() }
        }
    }

    private func description(_ cuts: [RoomCut]) -> String {
        cuts.map { "\(Int($0.hz.rounded())) Hz · \(NumberText.string($0.gainDB, decimals: 1, unit: "dB")) · Q 4" }
            .joined(separator: "\n")
    }

    private func importMic(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, (1...1_048_576).contains(size) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: 1_048_577), data.count == size,
              let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        try RoomMeasurement.validateCalibration(text)
        calibration = text
        message = "Mic response loaded. Check the serial number and angle."
    }

    private func connect() {
        message = "Checking wired output and microphone…"
        task = Task { @MainActor in
            guard !Task.isCancelled else { return }
            let connected = await engine.prepareRoom(mic)
            guard !Task.isCancelled else { return }
            task = nil
            guard let connected, let opened = engine.roomProbe else {
                message = "This mic and output could not open together. Check microphone access and the wired interface."
                return
            }
            connection = connected
            probe = opened
            message = ""
        }
    }

    private func valid(_ route: RoomConnection, _ capture: RoomProbe) -> Bool {
        engine.roomProbe === capture && !capture.invalid && !streaming.isOn && engine.isUp &&
            !engine.isPlaying && RoomConnection.current(for: mic) == route
    }

    private func measure(_ label: String, verify: Bool) {
        guard confirmed, let probe, let connection, valid(connection, probe) else { cancel(); return }
        let target = output
        let curve = mic == .calibrated ? calibration : nil
        let bands = verify ? (passes[target]?.cuts ?? []) : []
        // A failed repeat must never keep permission from a previous successful pass.
        passes[target]?.check = nil
        message = "Measuring \(label) · Out \(target + 1)…"
        task = Task { @MainActor in
            guard !Task.isCancelled else { return }
            guard valid(connection, probe),
                  probe.start(input: input, output: target, verify: bands) else { cancel(); return }
            for _ in 0..<140 {
                if probe.complete { break }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard valid(connection, probe) else { break }
            }
            guard valid(connection, probe), let samples = probe.take() else {
                cancel()
                message = "Measurement stopped. Check input level and routing."
                return
            }
            message = "Checking the sweep…"
            do {
                let rate = connection.output.rate
                let response = try await Task.detached(priority: .userInitiated) {
                    try RoomMeasurement.analyze(samples, sampleRate: rate, calibration: curve)
                }.value
                guard !Task.isCancelled, valid(connection, probe) else { return }
                var pass = passes[target] ?? SpeakerPass(label: label)
                if verify { pass.check = response } else { pass.positions.append(response); pass.check = nil }
                passes[target] = pass
                advice = ""
                message = ""
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            task = nil
        }
    }

    /// The local model only chooses between compatible guidance cards. Free text, gain
    /// settings, audio, physical identifiers and microphone calibration never cross this boundary.
    private func ask(_ pass: SpeakerPass) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard let last = pass.positions.last, task == nil else { return }
            let prompt = "Positions \(pass.positions.count), SNR dB \(Int(last.snrDB)), calibrated \(last.calibrated), proposed cuts \(pass.cuts.count), verification attempted \(pass.check != nil), passed \(pass.verified)."
            message = "Reviewing locally…"
            task = Task { @MainActor in
                let session = LanguageModelSession(tools: [], instructions: "Return only one word for the best next room measurement step. POSITION samples another nearby seat, CHECK verifies proposed cuts, REVIEW compares the verified profile or leaves a flat output unchanged. Prefer more positions before verification when the evidence is limited.")
                let answer = try? await session.respond(to: prompt).content
                guard !Task.isCancelled else { return }
                let choice = answer?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if choice == "POSITION", pass.positions.count < 5 {
                    advice = "Measure another position at ear height. Keep the mic angle and gain fixed."
                } else if choice == "CHECK", !pass.cuts.isEmpty {
                    advice = "Repeat at this exact position with the proposed EQ. Compare the measured peaks."
                } else if choice == "REVIEW", pass.verified || pass.cuts.isEmpty {
                    advice = "Review the channel list and continue with the next speaker."
                } else {
                    advice = "No additional recommendation. Follow the measured result above."
                }
                message = ""
                task = nil
            }
        }
        #endif
    }

    private func clear() {
        task?.cancel()
        task = nil
        connection = nil
        probe = nil
        input = 0
        output = 0
        role = 0
        confirmed = false
        passes = [:]
        advice = ""
        message = ""
    }

    private func cancel() {
        if let probe, engine.roomProbe === probe { engine.finishRoom() }
        clear()
    }
}

/// The measured 1/12-octave bands, not the predicted filter response.
private struct RoomCurve: View {
    let dry: RoomResponse
    let check: RoomResponse?

    var body: some View {
        VStack(alignment: .leading) {
            Text("Relative response · ±18 dB").font(.caption)
            Canvas { context, size in
                for mark in [CGFloat(0), 0.25, 0.5, 0.75, 1.0] {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: mark * size.height))
                    path.addLine(to: CGPoint(x: size.width, y: mark * size.height))
                    context.stroke(path, with: .color(.secondary.opacity(0.35)), lineWidth: 1)
                }
                context.stroke(curve(dry, size), with: .color(.primary), lineWidth: 2)
                if let check {
                    context.stroke(curve(check, size), with: .color(.mint), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                }
            }
            .frame(height: 130)
            .accessibilityHidden(true)
            HStack {
                ForEach([40, 80, 160, 320, 640, 1280], id: \.self) { hz in
                    if hz != 40 { Spacer(minLength: 0) }
                    Text(String(hz))
                }
            }.font(.caption2).monospacedDigit()
            Text(check == nil ? "Hz · solid line measured" : "Hz · solid before · dashed after")
                .font(.caption)
            DisclosureGroup("Read band levels") {
                ForEach(dry.frequencies.indices, id: \.self) { i in
                    let a = NumberText.string(dry.levelsDB[i], decimals: 1, unit: "dB")
                    let b = check.map { " → " + NumberText.string($0.levelsDB[i], decimals: 1, unit: "dB") } ?? ""
                    LabeledContent("\(Int(dry.frequencies[i].rounded())) Hz", value: a + b)
                }
            }
        }
    }

    private func curve(_ data: RoomResponse, _ size: CGSize) -> Path {
        var path = Path()
        for (i, db) in data.levelsDB.enumerated() {
            let x = CGFloat(i) / CGFloat(max(1, data.levelsDB.count - 1))
            let y = CGFloat(0.5 - min(18, max(-18, db)) / 36)
            let point = CGPoint(x: x * size.width, y: y * size.height)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
