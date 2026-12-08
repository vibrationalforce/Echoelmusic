import EchoelCore
import SwiftUI

struct SpatialObjectView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(PhoneMotionSource.self) private var motion
    @Environment(\.dismiss) private var dismiss
    let track: TrackID
    @State private var documentGeneration: Int?
    @State private var draft = SpatialPosition.from(pan: 0)
    @State private var reference: UUID?
    @State private var note: String?
    @State private var needsFreshCapture = false

    @State private var firstSight: RoomBearing?
    @State private var baselineMetres = 1.0
    @State private var radiusMetres = 4.0
    @State private var hasRoomPreview = false

    var body: some View {
        NavigationStack {
            Form {
                if let channel = store.project.track(track) {
                    Section(channel.name) {
                        Text(channel.spatialObject.map { "ADM object " + String($0.number) } ?? "Position follows stereo pan.")
                        Text("Front is 0°, left is +90°, and behind is ±180°. Distance runs from the listener (0) to the speaker circle (1).")
                        pad
                        axis("Azimuth", value: binding(\.azimuth), range: -180...180, step: 1)
                        axis("Elevation", value: binding(\.elevation), range: -90...90, step: 1)
                        axis("Distance", value: binding(\.distance), range: 0...1, step: 0.01)
                    }
                    Section("Phone direction") {
                        if motion.isOn {
                            Button("Set Neutral Here") {
                                invalidateCapture()
                                note = motion.setPointingNeutral() ? "Neutral direction set." : "Aim near the horizon."
                            }.disabled(!motion.pointingStatus.canSetNeutral)
                            Button("Preview Measured Direction") {
                                guard let measured = motion.objectPosition(keeping: draft) else { invalidateCapture(); return }
                                hasRoomPreview = false
                                reference = measured.0
                                draft = measured.1
                                needsFreshCapture = false
                                note = "Measured direction ready. Distance stays as entered."
                            }.disabled(motion.pointingStatus.reference == nil)
                        } else {
                            Button("Turn On Phone Motion") { motion.start() }
                        }
                    }
                    if motion.isOn { roomSurvey }
                    Section("ADM-OSC and ADM BWF") {
                        Button("Set Static Position") { apply(timed: false) }.disabled(needsFreshCapture)
                        Button("Write Position at Playhead") { apply(timed: true) }.disabled(needsFreshCapture)
                        Button("Read Position at Playhead") { readCurrent() }
                        if channel.spatialObject != nil {
                            Button("Restore Stereo Pan and Remove 3D Points") {
                                do { try store.perform(.setSpatialPosition(track: track, position: nil)); readCurrent() }
                                catch { note = error.localizedDescription }
                            }
                        }
                        Button("Undo") { store.undo(); readCurrent() }.disabled(!store.canUndo)
                    }
                    if let note { Text(note).font(Theme.Font.caption) }
                }
            }
            .navigationTitle("3D Object")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .onAppear {
            documentGeneration = store.documentGeneration
            readCurrent()
        }
        .onChange(of: store.documentGeneration) { dismiss() }
        .onChange(of: motion.pointingStatus.reference) { _, current in
            if firstSight?.reference != current { firstSight = nil }
            if let reference, reference != current { invalidateCapture() }
        }
    }

    private var roomSurvey: some View {
        Section("Measure a Room Target") {
            Text("At the listener, aim straight ahead with the phone level and set Neutral. Mark a second spot directly to your right.")
            Stepper(value: $baselineMetres, in: 0.25...10, step: 0.05) {
                LabeledContent("Distance between marks", value: metres(baselineMetres))
            }
            Stepper(value: $radiusMetres, in: 0.25...30, step: 0.25) {
                LabeledContent("Speaker radius", value: metres(radiusMetres))
            }
            Button("Sight Target from Listener") {
                invalidateCapture()
                firstSight = motion.roomBearing()
                note = firstSight == nil ? "Set a fresh neutral direction first." : "First sighting captured."
            }.disabled(motion.pointingStatus.reference == nil)
            Text("Move to the right-hand mark at the same height. Aim the back of the phone at the same spot.")
            Button("Preview Target from Right Mark") { previewRoomTarget() }
                .disabled(firstSight == nil || motion.pointingStatus.reference == nil)
            if hasRoomPreview { Button("Discard Room Preview") { readCurrent() } }
        }
        .onChange(of: baselineMetres) { invalidateRoomPreview() }
        .onChange(of: radiusMetres) { invalidateRoomPreview() }
    }

    private func metres(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + " m"
    }

    private func invalidateRoomPreview() {
        if hasRoomPreview {
            invalidateCapture()
            note = "Scale changed. Preview the target again."
        }
    }

    private func previewRoomTarget() {
        invalidateCapture()
        guard let firstSight, let second = motion.roomBearing() else {
            note = "Motion tracking expired. Capture both sightings again."
            return
        }
        do {
            let result = try firstSight.target(sightedFromRight: second, baselineMetres: baselineMetres,
                                               radiusMetres: radiusMetres)
            draft = result.position
            reference = second.reference
            needsFreshCapture = false
            hasRoomPreview = true
            note = "Target at " + metres(result.rangeMetres) + ". Set a static position or write it at the playhead."
        } catch { note = error.localizedDescription }
    }

    private var pad: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surfaceRaised)
                Rectangle().fill(Theme.Color.textSecondary).frame(width: 1)
                Rectangle().fill(Theme.Color.textSecondary).frame(height: 1)
                Circle().fill(Theme.Color.text).frame(width: 16, height: 16)
                    .position(x: geo.size.width * CGFloat((180-draft.azimuth)/360),
                              y: geo.size.height * CGFloat((90-draft.elevation)/180))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                guard geo.size.width > 0, geo.size.height > 0 else { return }
                reference = nil; needsFreshCapture = false; hasRoomPreview = false
                draft.azimuth = 180 - 360 * Double(min(1,max(0,event.location.x / geo.size.width)))
                draft.elevation = 90 - 180 * Double(min(1,max(0,event.location.y / geo.size.height)))
            })
        }
        .frame(height: 150)
        .accessibilityHidden(true) // The sliders expose all three coordinates to assistive input.
    }

    private func binding(_ key: WritableKeyPath<SpatialPosition, Double>) -> Binding<Double> {
        Binding(get: { draft[keyPath: key] }, set: { value in
            if key != \.distance { reference = nil; needsFreshCapture = false }
            hasRoomPreview = false
            draft[keyPath: key] = value
        })
    }

    private func axis(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading) {
            HStack { Text(title); Spacer(); Text(value.wrappedValue, format: .number.precision(.fractionLength(0...2))).monospacedDigit() }
            Slider(value: value, in: range, step: step).accessibilityLabel(title)
        }
    }

    private func readCurrent() {
        guard let channel = store.project.track(track) else { return }
        draft = store.project.spatialPosition(of: channel, at: Double(engine.playheadTick(in: store.project)))
        reference = nil; needsFreshCapture = false; note = nil
        firstSight = nil; hasRoomPreview = false
    }

    private func invalidateCapture() {
        hasRoomPreview = false
        if reference != nil { needsFreshCapture = true; note = "Motion changed. Capture a new direction or edit the pad." }
        reference = nil
    }

    private func apply(timed: Bool) {
        guard documentGeneration == store.documentGeneration, store.project.track(track) != nil else {
            dismiss()
            return
        }
        if needsFreshCapture || (reference != nil && motion.objectPosition(keeping: draft)?.0 != reference) {
            invalidateCapture(); return
        }
        do {
            let tick = timed ? engine.playheadTick(in: store.project) : nil
            let commands = store.project.spatialCommands(track: track, position: draft, at: tick)
            try store.perform(commands, title: timed ? "Write 3D Position" : "Place Spatial Object")
            note = timed ? "Position written at the playhead." : "Static position saved. Automation takes precedence."
            reference = nil; hasRoomPreview = false
        } catch { note = error.localizedDescription }
    }
}
