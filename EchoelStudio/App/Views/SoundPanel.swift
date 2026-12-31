import EchoelCore
import EchoelEngine
import SwiftUI
import UniformTypeIdentifiers

/// An instrument track's sound: which instrument plays it, then that instrument's settings.
///
/// The file picker is this sheet's own presentation: it opens from inside the editor sheet,
/// so it cannot share the root's one slot without closing the editor first.
struct SoundPanel: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(ParameterWriter.self) private var writer
    /// The choice picked during an automation pass: it goes into the lane, not the track, so the
    /// picker would otherwise go on showing the track's value and ignore a tap on it. One for the
    /// page: a pass writes one choice at a time (the synth's engine, the kit's hats …).
    @State private var passPick: Int?
    let track: Track

    @State private var losing: PluginLossQuestion?
    /// The plugin being tried before it takes the instrument's place, and why the last one did not.
    @State private var trying: PluginComponent?
    @State private var notChosen: String?
    @State private var isPickingFile = false
    @State private var pickingWavetable = false
    @State private var sampleTarget: MediaBrowser.SampleTarget?
    @State private var pendingSample: URL?

    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 150

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                devicePicker
                if let line = trying.map({ "Starting \($0.displayName)…" }) ?? notChosen {
                    Text(line).font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
                }
                // Two settings of this instrument side by side, for the session (PRO-W1).
                CompareRow(device: .instrument(track.id))
                // A MIDI effect on whatever plays the track — a built-in instrument or a plugin. At
                // the top, one switch while it is off, so it is seen before the long list of the
                // instrument's own values (hidden-features audit 2026-11-20 #2).
                ArpeggiatorSection(track: track)
                switch track.instrument.device {
                case .drums:
                    worldRhythms
                    // The kit map's one source, shared with the AUv3 drum page and pinned by a test.
                    Text(DrumNoteMap.line)
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                    namedChoice(.drumsKickModel)
                    namedChoice(.drumsSnareModel)
                    namedChoice(.drumsClapModel)
                    namedChoice(.drumsSideStick)
                    namedChoice(.drumsMidTomNotes)
                    namedChoice(.drumsRideNotes)
                    namedChoice(.drumsPercussionNotes)
                    namedChoice(.drumsHatModel)
                    namedChoice(.drumsTomModel)
                    deviceFields(.drums)
                case .sampler:
                    worldRhythms
                    NavigationLink {
                        VideoSamplerView(destination: track.id)
                    } label: {
                        Label("Video Sampler", systemImage: "film.stack").frame(minHeight: Theme.Size.touch)
                    }
                    .accessibilityIdentifier("studio.sound.videoSampler")
                    samplerControls
                case .synth:
                    synthControls
                case .unrecognized:
                    Text("This track's instrument comes from a later version of Echoelmusic. It stays in the song and plays nothing here; choose another instrument to replace it.")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                case .plugin:
                    pluginStatus
                    PluginInterfaceSection(slot: .instrument(track.id))
                        .id(track.instrument.plugin)
                }
                pluginMenu
            }
            .padding(Theme.Space.l)
        }
        .background(Theme.Color.background)
        .asking($losing)
        // A field typed into opens Echoel's number pad at the page's bottom edge, not a sheet.
        .numberPadHost()
        // On the page, not on a picker: a device switch swaps the picker out, and a new view's
        // `onChange` never fires for the value it appears with.
        .onChange(of: writer.isWriting && engine.isPlaying) { _, on in if !on { passPick = nil } }
        .onChange(of: track.id) {
            passPick = nil
            trying = nil
            notChosen = nil
        }
        .onChange(of: track.instrument.device) { passPick = nil }
        .onChange(of: currentSampleTarget) { sampleTarget = nil; pendingSample = nil }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            if pickingWavetable {
                let target = track.id
                Task { await documents.importWavetable(url, onto: target) }
            } else if let sampleTarget, sampleTarget == currentSampleTarget {
                pendingSample = url
            }
        }
    }

    private var worldRhythms: some View {
        NavigationLink {
            WorldRhythmView(source: track.id)
        } label: {
            Label("World Rhythms", systemImage: "drum.fill")
                .frame(minHeight: Theme.Size.touch)
        }
        .accessibilityIdentifier("studio.sound.worldRhythms")
        .accessibilityHint("Hear a rhythm, make a new sampler or play the pattern with your own pads.")
    }

    private var devicePicker: some View {
        let devices = InstrumentDevice.builtIn.map { (device: InstrumentDevice) -> SegmentOption<InstrumentDevice> in
            SegmentOption(device, device.title)
        }
        return EchoelSegments("Instrument", selection: Binding(
            get: { track.instrument.device },
            set: { device in replaceInstrument { try? store.perform(.setInstrumentDevice(track.id, device)) } }
        ), options: devices)
    }

    /// Echoelmusic's own instruments, then every installed Audio Unit instrument, searchable, by
    /// maker and the ones used last (`PluginBrowser`, opened in place); choosing one plays this
    /// track through it.
    private var pluginMenu: some View {
        PluginBrowser(title: "Audio Unit Instrument", systemImage: "puzzlepiece.extension",
                      hint: "Plays this track through the chosen instrument.",
                      installed: engine.plugins.instruments,
                      own: InstrumentDevice.builtIn.compactMap(\.ownComponent), recentsKind: .instruments,
                      emptyText: "No Audio Unit instruments installed") { component in
            choose(component)
        }
    }

    /// The chosen plugin and the switch to it, as one undo step. One of Echoelmusic's own units
    /// switches the track to that built-in instrument; the app never hosts its own components.
    private func choose(_ component: PluginComponent) {
        notChosen = nil
        if let device = InstrumentDevice(ownComponent: component) {
            replaceInstrument { try? store.perform(.setInstrumentDevice(track.id, device)) }
            return
        }
        // Tried first, beside the one that plays: a plugin that does not start left the track silent,
        // and the working instrument was gone.
        let before = track.instrument, generation = store.documentGeneration, id = track.id
        trying = component
        Task {
            let refusal = await engine.plugins.refusal(of: component, isEffect: false)
            guard trying == component else { return }
            trying = nil
            guard generation == store.documentGeneration, let now = store.project.track(id)?.instrument,
                  now.device == before.device, now.plugin == before.plugin else { return }
            if let refusal {
                notChosen = refusal + " This track keeps its instrument."
                return
            }
            replaceInstrument {
                try? store.perform([.setInstrumentPlugin(id, component), .setInstrumentDevice(id, .plugin)], title: "Choose Plugin")
            }
        }
    }

    /// A plug-in is asked for its settings before another instrument takes its place, so Undo
    /// brings back the sound that played.
    private func replaceInstrument(_ edit: @escaping @MainActor () -> Void) {
        losing = engine.plugins.takingOut([.instrument(track.id)], in: store, edit)
    }

    @ViewBuilder private var pluginStatus: some View {
        let host = engine.plugins
        let name = track.instrument.plugin?.displayName ?? "A plugin"
        Group {
            if let problem = host.problems[.instrument(track.id)] {
                Text(problem)
            } else if host.loading.contains(.instrument(track.id)) {
                Text("Loading \(name)…")
            } else if host.revision >= 0 && host.units[track.id] != nil {
                Text("Plays \(name). Notes reach it on the exact frame they fall on.")
            } else {
                Text("\(name) is not loaded yet.")
            }
        }
        .font(Theme.Font.caption)
        .foregroundStyle(Theme.Color.textSecondary)
    }

    private var currentSampleTarget: MediaBrowser.SampleTarget? {
        MediaBrowser.SampleTarget(track: track, generation: store.documentGeneration)
    }

    @ViewBuilder private var samplerControls: some View {
        let loaded = track.instrument.sample.flatMap { store.project.mediaFile($0) }
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(loaded?.name ?? "No Sample")
                .font(Theme.Font.body)
                .foregroundStyle(loaded == nil ? Theme.Color.textSecondary : Theme.Color.text)
                .lineLimit(2)
            if let loaded {
                Text(NumberText.string(loaded.duration, decimals: 2, unit: "s") + " · " + NumberText.string(loaded.sampleRate, decimals: 0, unit: "Hz"))
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)

        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Button {
                pendingSample = nil
                sampleTarget = currentSampleTarget
                pickingWavetable = false
                isPickingFile = true
            } label: {
                Label(documents.isImporting ? "Importing…" : "Import Audio File…", systemImage: "folder")
                    .font(Theme.Font.label)
                    .frame(minHeight: Theme.Size.touch)
            }
            .disabled(documents.isImporting)
            .accessibilityHint("Choose a file to hear before you add it to the song.")
            let songSamples = store.project.media.filter { $0.kind == .audio }
            if !songSamples.isEmpty {
                Menu {
                    ForEach(songSamples) { file in
                        Button {
                            try? store.perform(.setInstrumentSample(track.id, file.id))
                        } label: {
                            if file.id == track.instrument.sample {
                                Label(file.name, systemImage: "checkmark")
                            } else {
                                Text(file.name)
                            }
                        }
                    }
                } label: {
                    Label("Song Samples", systemImage: "waveform")
                        .font(Theme.Font.label)
                        .frame(minHeight: Theme.Size.touch)
                }
            }
        }

        if let url = pendingSample, let sampleTarget, sampleTarget == currentSampleTarget {
            SamplerFileChoice(url: url, target: sampleTarget) { pendingSample = nil }
                .id(url)
        }
        choicePicker(.samplerMode)
        deviceFields(.sampler)

        if track.instrument.slices == nil {
            let root = Int(track.instrument.value(.samplerRoot).rounded())
            Text("Plays the sample at its own pitch on \(NoteEditing.name(of: root)) (MIDI \(root)); other notes transpose it.")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
        }
        // The break slicer: the loaded file cut into pads.
        if let loaded {
            SliceSection(track: track, file: loaded)
        }
    }

    /// A built-in instrument's numbers, one field each; its choices have their own picker.
    private func deviceFields(_ device: InstrumentDevice) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: Theme.Space.s)],
                  alignment: .leading, spacing: Theme.Space.s) {
            ForEach(device.parameters.filter { $0.unit != .choice }, id: \.key) { parameter in
                ParameterField(address: ParameterAddress(.track(track.id), parameter.key))
            }
        }
    }


    @ViewBuilder private var synthControls: some View {
        Menu {
            SynthPresetSections(selected: track.instrument.preset) { name in
                try? store.perform(.loadInstrumentPreset(track.id, name: name))
            }
        } label: {
            HStack {
                Text("Preset").foregroundStyle(Theme.Color.textSecondary)
                Text(track.instrument.preset).foregroundStyle(Theme.Color.text)
                if track.instrument.isEditedFromPreset {
                    Text("· edited").foregroundStyle(Theme.Color.textSecondary)
                }
                Image(systemName: "chevron.down").foregroundStyle(Theme.Color.textSecondary)
                    .accessibilityHidden(true)
            }
            .font(Theme.Font.body)
            .frame(minHeight: Theme.Size.touch)
        }
        .accessibilityLabel("Preset \(track.instrument.preset)\(track.instrument.isEditedFromPreset ? ", edited" : "")")

        choicePicker(.engine, style: .menu)
        let engineIndex = Int(track.instrument.value(.engine).rounded())
        if engineIndex == WavetableSource.engineIndex {
            wavetableControls
        }
        let texture = engineIndex == SynthParameter.textureEngineIndex
        if texture {
            choicePicker(.textureRule, style: .menu)
        }
        if engineIndex == SynthParameter.ddspEngineIndex {
            choicePicker(.ddspProfile, style: .menu)
        }
        choicePicker(.waveform)
        choicePicker(.filter)

        LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: Theme.Space.s)],
                  alignment: .leading, spacing: Theme.Space.s) {
            ForEach(synthFields(texture: texture), id: \.key) { parameter in
                ParameterField(address: ParameterAddress(.track(track.id), parameter.key))
            }
        }
    }

    /// The synth's numbers, one field each; the texture's own (density, rate, seed) only while the
    /// texture engine plays, since no other engine hears them.
    private func synthFields(texture: Bool) -> [SynthParameter] {
        let textureKeys = Set(SynthParameter.textureRows.map(\.key))
        return SynthParameter.all.filter { $0.unit != .choice && (texture || !textureKeys.contains($0.key)) }
    }

    /// The file the Wavetable engine is cut from: its name, a new file, one of the song's, or the
    /// built-in shapes. Character scans the cycles.
    @ViewBuilder private var wavetableControls: some View {
        let source = track.instrument.wavetable
        let loaded = source.flatMap { store.project.mediaFile($0.media) }
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(loaded?.name ?? "Built-in Shapes")
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
                .lineLimit(2)
            Text(source.map { "\($0.frames) cycles cut from the file. Character moves through them." }
                 ?? "Eight shapes from sine to formant. Character moves through them.")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
        }
        .accessibilityElement(children: .combine)
        wavetableButtons(selected: source?.media)
    }

    private func wavetableButtons(selected: MediaID?) -> some View {
        HStack(spacing: Theme.Space.s) {
            Button {
                pickingWavetable = true
                isPickingFile = true
            } label: {
                Label(documents.isImporting ? "Importing…" : "Wavetable from File…", systemImage: "square.and.arrow.down")
                    .font(Theme.Font.label)
                    .frame(minHeight: Theme.Size.touch)
            }
            .disabled(documents.isImporting)
            Menu {
                Button {
                    try? store.perform(.setInstrumentWavetable(track.id, nil))
                } label: {
                    if selected == nil { Label("Built-in Shapes", systemImage: "checkmark") } else { Text("Built-in Shapes") }
                }
                ForEach(store.project.media.filter { $0.kind == .audio }) { file in
                    Button {
                        try? store.perform(.setInstrumentWavetable(track.id,
                                                                   WavetableSource(media: file.id, frames: WavetableSource.frames(for: file))))
                    } label: {
                        if file.id == selected { Label(file.name, systemImage: "checkmark") } else { Text(file.name) }
                    }
                }
            } label: {
                Label("Song Files", systemImage: "waveform")
                    .font(Theme.Font.label)
                    .frame(minHeight: Theme.Size.touch)
            }
        }
    }

    /// A named choice of the instrument (the synth's waveform, the sampler's gate or one-shot).
    /// Through the writer like every other control, so a choice made while automation writing is
    /// armed and the song plays lands in its lane instead of being overridden by it.
    private enum ChoiceStyle { case segmented, menu }

    /// A row of choices with its name above it. The kit has six such rows and three of them
    /// begin with "Noise": without the name only the second word told them apart. The row
    /// itself already carries the name for VoiceOver.
    private func namedChoice(_ parameter: InstrumentParameter) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(parameter.title)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .accessibilityHidden(true)
            choicePicker(parameter)
        }
    }

    /// The engines do not fit a row of cells on a phone: the engine is a menu, the short choices
    /// are a row (`EchoelSegments`).
    @ViewBuilder
    private func choicePicker(_ parameter: InstrumentParameter, style: ChoiceStyle = .segmented) -> some View {
        let address = ParameterAddress(.track(track.id), parameter.key)
        let current = Int(track.instrument.value(parameter).rounded())
        let writing = writer.isWriting && engine.isPlaying
        let choice = Binding<Int>(
            get: { writing ? (passPick ?? current) : current },
            set: { (index: Int) in
                passPick = writing ? index : nil
                writer.set(address, to: Double(index), coalescingKey: nil)
                writer.endGesture()
            }
        )
        switch style {
        case .menu:
            Picker(parameter.title, selection: choice) {
                ForEach(parameter.choices.indices, id: \.self) { Text(parameter.choices[$0]).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityLabel(parameter.title)
        case .segmented:
            EchoelSegments(parameter.title, selection: choice, options: choiceOptions(parameter))
        }
    }

    private func choiceOptions(_ parameter: InstrumentParameter) -> [SegmentOption<Int>] {
        parameter.choices.indices.map { (index: Int) -> SegmentOption<Int> in
            SegmentOption(index, parameter.choices[index])
        }
    }
}


/// The same sound families on the instrument surface and in the track inspector.
struct SynthPresetSections: View {
    let selected: String
    let choose: (String) -> Void

    var body: some View {
        ForEach(InstrumentPreset.Family.allCases, id: \.self) { family in
            Section(family.rawValue) {
                ForEach(InstrumentPreset.all.filter { $0.family == family }, id: \.name) { preset in
                    Button {
                        choose(preset.name)
                    } label: {
                        if preset.name == selected { Label(preset.name, systemImage: "checkmark") }
                        else { Text(preset.name) }
                    }
                    .accessibilityAddTraits(preset.name == selected ? .isSelected : [])
                }
            }
        }
    }
}

/// The file stays outside the song until Use Sample. No automatic playback or second sheet.
private struct SamplerFileChoice: View {
    let url: URL
    let target: MediaBrowser.SampleTarget
    let close: () -> Void
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(StreamingController.self) private var streaming
    @Environment(\.scenePhase) private var phase
    @State private var model = MediaBrowserModel()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(verbatim: url.lastPathComponent).font(Theme.Font.body)
            HStack(spacing: Theme.Space.s) {
                ListenButton(name: url.lastPathComponent, take: model.listening?.take, player: engine.preview,
                             enabled: !streaming.isOn && phase == .active) {
                    if let take = model.listening?.take, engine.preview.isPlaying(take) {
                        stop()
                        return
                    }
                    guard phase == .active, !streaming.isOn,
                          target.matches(store.project, generation: store.documentGeneration) else { return }
                    guard engine.isUp || engine.canPlay() else {
                        model.message = "Audio output is unavailable."
                        return
                    }
                    let item = MediaBrowser.Item(id: "pending", name: url.lastPathComponent,
                                                 kind: .audio, origin: .imported, location: url)
                    model.message = "Preparing preview…"
                    model.listen(item, url: url, loaded: nil, player: engine.preview, mayPlayAfterDecode: previewCheck)
                }
                Text(streaming.isOn ? "Preview is off while streaming." : "Listen before importing")
                    .font(Theme.Font.caption)
            }
            if let message = model.message { Text(message).font(Theme.Font.caption) }
            Button {
                stop()
                close()
                Task { await documents.importAudio(url, onto: target.track, expecting: target) }
            } label: {
                Label("Use Sample", systemImage: "checkmark").frame(minHeight: Theme.Size.touch)
            }
            .disabled(documents.isImporting)
            Button {
                stop()
                close()
            } label: {
                Text("Cancel").frame(minHeight: Theme.Size.touch)
            }
        }
        .onChange(of: streaming.isOn) { _, on in if on { stop() } }
        .onChange(of: phase) { _, next in if next != .active { stop() } }
        .onDisappear { stop() }
    }

    /// Recheck the exact destination when decoding finishes, without retaining the picker.
    private var previewCheck: @MainActor () -> Bool {
        { [target, store, streaming, engine] in
            engine.isUp && !streaming.isOn && target.matches(store.project, generation: store.documentGeneration)
        }
    }

    private func stop() {
        model.stopListening(engine.preview)
        model.message = nil
    }
}
