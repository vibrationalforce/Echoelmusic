import EchoelCore
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The controls every continuous parameter uses — fader and pan today, knobs and value
/// fields later. Each one addresses its parameter by `ParameterAddress` and writes through
/// `Command.setParameter`, so a fader, a MIDI controller and the agent change a value the
/// same way, with the same validation and undo. A drag is one undo step.
enum ParameterFormat {
    /// The reader's decimal mark, as every number on screen (`NumberText`).
    static var marks: NumberMarks { NumberMarks(locale: .current) }

    /// Exact (2026-11-27): a time, a rate, a tempo, octaves, a level or an amount shows every digit
    /// the song holds — a repeating digit with a bar, and past six digits the compact form with
    /// "…" (the full value on a long press). A moved control writes on this grid
    /// (`ParameterDescriptor.movedValue`), so it never needs the mark. A pan reads L/C/R in whole
    /// percent, which is its grid.
    static func text(_ value: Double, unit: ParameterUnit) -> String {
        switch unit {
        case .decibel where value <= MixerStrip.volumeRange.lowerBound:
            return "−∞ dB"
        case .pan:
            let percent = Int((abs(value) * 100).rounded())
            return percent == 0 ? "C" : (value < 0 ? "L\(percent)" : "R\(percent)")
        case .choice:
            return String(Int(value.rounded()))
        default:
            return ParameterText.value(value, unit: unit, marks: marks)?.compact ?? "–"
        }
    }

    /// What VoiceOver reads: the full value, repeating digits in words.
    static func spoken(_ value: Double, unit: ParameterUnit) -> String {
        switch unit {
        case .decibel where value <= MixerStrip.volumeRange.lowerBound, .pan, .choice:
            return text(value, unit: unit)
        default:
            return ParameterText.value(value, unit: unit, marks: marks)?.spoken ?? text(value, unit: unit)
        }
    }

    /// As `text(_:unit:)`, and a whole number shows whole: the sampler's root key is a note
    /// (C4), any other stepped number an integer, never "60.00".
    static func text(_ value: Double, descriptor: ParameterDescriptor) -> String {
        if descriptor.address.key == SynthParameter.samplerRoot.key {
            return NoteEditing.name(of: Int(value.rounded()))
        }
        if descriptor.taper == .stepped, descriptor.unit == .amount { return String(Int(value.rounded())) }
        return text(value, unit: descriptor.unit)
    }

    /// As `spoken(_:unit:)`, with the root key as a note and a stepped number whole.
    static func spoken(_ value: Double, descriptor: ParameterDescriptor) -> String {
        if descriptor.address.key == SynthParameter.samplerRoot.key || (descriptor.taper == .stepped && descriptor.unit == .amount) {
            return text(value, descriptor: descriptor)
        }
        return spoken(value, unit: descriptor.unit)
    }
}

#if os(iOS)
/// Only the iOS mixer uses this recognizer. Other fields, including AUv3
/// parameter scrubbing, retain their system pan, velocity and reset point.
private struct MixerAxisPan: UIGestureRecognizerRepresentable {
    let control: MixerDrag
    let changed: (CGFloat) -> Void
    let ended: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> AxisDrag {
        let drag = AxisDrag(target: nil, action: nil)
        drag.vertical = control == .level
        drag.delegate = context.coordinator
        return drag
    }

    func updateUIGestureRecognizer(_ drag: AxisDrag, context: Context) {
        drag.vertical = control == .level
    }

    func handleUIGestureRecognizerAction(_ drag: AxisDrag, context: Context) {
        switch drag.state {
        case .began, .changed:
            if control == .pan && drag.state == .began { return }
            let value = control == .level ? context.converter.localLocation.y : drag.offsetX
            guard value.isFinite else { return }
            if drag.state == .began || value != context.coordinator.lastValue {
                context.coordinator.lastValue = value
                changed(value)
            }
        case .ended, .cancelled:
            context.coordinator.lastValue = nil
            ended()
        default:
            break
        }
    }

    /// UIKit chooses when to ask a pan recognizer whether it can begin. A single
    /// translation sample at that instant need not clear our 8 pt edit threshold.
    /// Wait for that threshold ourselves, then commit the touch to just one axis.
    final class AxisDrag: UIGestureRecognizer {
        var vertical = false
        private var origin: CGPoint?
        private(set) var offsetX: CGFloat = 0

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard origin == nil, touches.count == 1, let touch = touches.first else {
                stop()
                return
            }
            origin = touch.location(in: nil)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let origin, touches.count == 1, let touch = touches.first else {
                stop()
                return
            }
            let point = touch.location(in: nil)
            let x = point.x - origin.x, y = point.y - origin.y
            guard x.isFinite, y.isFinite else { stop(); return }
            switch state {
            case .possible:
                guard Swift.max(abs(x), abs(y)) >= 8 else { return }
                if vertical {
                    // A thumb can start on an arc. Give an ambiguous, mostly
                    // vertical start a second sample before committing to level.
                    guard abs(y) > abs(x) else { state = .failed; return }
                    guard abs(y) >= 16 || DragPrecision.startsVerticalEdit(x: Double(x), y: Double(y)) else { return }
                } else {
                    guard DragPrecision.startsHorizontalEdit(x: Double(x), y: Double(y)) else {
                        state = .failed
                        return
                    }
                    // Anchor at capture. Crossing the threshold must not jump Pan.
                    self.origin = point
                }
                state = .began
            case .began, .changed:
                offsetX = x
                state = .changed
            default:
                break
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            // An unmoved hold/tap never writes a parameter. Do not sample a lifted finger.
            if state == .possible { state = .failed }
            else if state == .began || state == .changed { state = .ended }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { stop() }

        private func stop() {
            if state == .possible { state = .failed }
            else if state == .began || state == .changed { state = .cancelled }
        }

        override func reset() {
            super.reset()
            origin = nil
            offsetX = 0
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var lastValue: CGFloat?

        // The enclosing scroll pan must wait for this specific control to fail.
        // A cross-axis swipe yields to scrolling before its first write.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer,
                  let view = gestureRecognizer.view else { return false }
            return view === scroll || view.isDescendant(of: scroll) || scroll.isDescendant(of: view)
        }
    }
}
#endif

/// A vertical fader. Drag anywhere on it to set the level (the console law puts 0 dB at
/// about 80 % of the travel); double-tap returns to 0 dB.
///
/// With VoiceOver every value control here acts alike: swipe up or down to adjust, double-tap to
/// type the value on Echoel's number pad, Reset among the actions. The double-tap is the control's
/// own action, so it can never fall through to the touch double-tap that resets the value (W18).
struct Fader: View {
    @Environment(ProjectStore.self) private var store
    @Environment(ParameterWriter.self) private var writer
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    let address: ParameterAddress
    /// What an automation pass wrote under the finger, which the song's own value does not
    /// follow; the strip's level readout shows it too.
    @Binding var passed: Double?
    var height: CGFloat = 180
    @State private var moving = false

    private static let width: CGFloat = 52
    private static let thumbHeight: CGFloat = 12

    var body: some View {
        if let descriptor = store.project.descriptor(for: address), let stored = store.project.value(of: address) {
            let value = passed ?? stored
            let position = descriptor.normalized(value)
            let unity = descriptor.normalized(descriptor.defaultValue)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: Theme.Radius.small)
                    .fill(Theme.Color.borderStrong)
                    .frame(width: 6)
                Rectangle()
                    .fill(Theme.Color.accent)
                    .frame(width: 4, height: CGFloat(position) * (height - Self.thumbHeight) + Self.thumbHeight / 2)
                Rectangle()
                    .fill(Theme.Color.textSecondary)
                    .frame(width: Self.width - 2, height: 1)
                    .offset(y: -CGFloat(unity) * (height - Self.thumbHeight) - Self.thumbHeight / 2)
                RoundedRectangle(cornerRadius: Theme.Radius.small)
                    .fill(moving ? Theme.Color.accent : Theme.Color.text)
                    .frame(width: Self.width - 8, height: Self.thumbHeight)
                    .overlay(Rectangle().fill(Theme.Color.background).frame(width: 26, height: 2))
                    .offset(y: -CGFloat(position) * (height - Self.thumbHeight))
            }
            .frame(width: Self.width, height: height)
            .contentShape(Rectangle())
            .gesture(MixerAxisPan(control: .level, changed: { y in
                guard let n = DragPrecision.faderPosition(y: Double(y), height: Double(height),
                                                          thumbHeight: Double(Self.thumbHeight)) else { return }
                moving = true
                passed = writer.set(address, normalized: n, gesture: true)
            }, ended: finishDrag))
            .onDisappear(perform: finishDrag)
            .onTapGesture(count: 2) { writer.reset(address) }
            .accessibilityElement()
            .overlay(alignment: .top) { ParameterMarkBadges(address: address).offset(y: -2).allowsHitTesting(false) }
            .accessibilityLabel(descriptor.title)
            .accessibilityValue(ParameterFormat.spoken(value, unit: descriptor.unit) + ParameterMarks.spoken(address, in: store.project))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.02 : -0.02
                writer.set(address, normalized: position + step, gesture: false)
            }
            .accessibilityAction { typeValue(descriptor, value: stored) }
            .accessibilityAction(named: "Type a Value") { typeValue(descriptor, value: stored) }
            .accessibilityAction(named: "Reset") { writer.reset(address) }
            .midiLearnable(address, title: descriptor.title)
        }
    }

    private func finishDrag() {
        guard moving else { return }
        moving = false
        passed = nil
        writer.endGesture()
    }

    /// The level on Echoel's number pad, as the strip's readout opens it: one undo step.
    private func typeValue(_ descriptor: ParameterDescriptor, value: Double) {
        pad?.type(address, descriptor: descriptor, value: value, title: descriptor.title, owner: "\(address)", writer: writer)
    }
}

/// A horizontal pan control: drag left or right, tap to type or double-tap to centre. VoiceOver
/// as on the fader; the position is said in words ("20 percent left"), the screen keeps "L20".
struct PanControl: View {
    @Environment(ProjectStore.self) private var store
    @Environment(ParameterWriter.self) private var writer
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    let address: ParameterAddress
    @State private var start: Double?
    /// What an automation pass wrote under the finger (see `Fader.passed`).
    @State private var passed: Double?

    private static let width: CGFloat = 64

    var body: some View {
        if let descriptor = store.project.descriptor(for: address), let stored = store.project.value(of: address) {
            let value = passed ?? stored
            let position = descriptor.normalized(value)
            ZStack(alignment: .leading) {
                // A control's boundary and a centre mark in the secondary text colour: centred, the
                // pan drew no accent bar and nearly vanished on its ground (W18, m5).
                RoundedRectangle(cornerRadius: Theme.Radius.small)
                    .fill(Theme.Color.surfaceRaised)
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small)
                        .strokeBorder(Theme.Color.borderStrong, lineWidth: 1))
                Rectangle()
                    .fill(Theme.Color.accent)
                    .frame(width: abs(CGFloat(position) - 0.5) * Self.width, height: 4)
                    .offset(x: CGFloat(Swift.min(position, 0.5)) * Self.width)
                Rectangle()
                    .fill(Theme.Color.textSecondary)
                    .frame(width: 1, height: 12)
                    .offset(x: Self.width / 2)
                RoundedRectangle(cornerRadius: Theme.Radius.small)
                    .fill(start == nil ? Theme.Color.text : Theme.Color.accent)
                    .frame(width: 6, height: 16)
                    .offset(x: CGFloat(position) * (Self.width - 6))
            }
            .frame(width: Self.width, height: Theme.Size.touch / 2)
            .frame(minHeight: Theme.Size.touch)
            .contentShape(Rectangle())
            .gesture(MixerAxisPan(control: .pan, changed: { translation in
                let origin = start ?? position
                start = origin
                passed = writer.set(address, normalized: origin + Double(translation / (Self.width * 2)), gesture: true)
            }, ended: finishDrag))
            .onDisappear(perform: finishDrag)
            .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { tap in
                switch tap {
                case .first: writer.reset(address)
                case .second: typeValue(descriptor, value: stored)
                }
            })
            .accessibilityElement()
            .overlay(alignment: .topTrailing) { ParameterMarkBadges(address: address).allowsHitTesting(false) }
            .accessibilityLabel(descriptor.title)
            .accessibilityValue(Spoken.pan(value) + ParameterMarks.spoken(address, in: store.project))
            .accessibilityAdjustableAction { direction in
                writer.set(address, normalized: position + (direction == .increment ? 0.05 : -0.05), gesture: false)
            }
            .accessibilityAction { typeValue(descriptor, value: stored) }
            .accessibilityAction(named: "Type a Value") { typeValue(descriptor, value: stored) }
            .accessibilityAction(named: "Reset") { writer.reset(address) }
            .midiLearnable(address, title: descriptor.title)
        }
    }

    private func finishDrag() {
        guard start != nil else { return }
        start = nil
        passed = nil
        writer.endGesture()
    }

    /// The position on Echoel's number pad, in percent (minus is left): one undo step.
    private func typeValue(_ descriptor: ParameterDescriptor, value: Double) {
        pad?.type(address, descriptor: descriptor, value: value, title: descriptor.title, owner: "\(address)", writer: writer)
    }
}

/// A number you drag or type — the earlier instrument's value field. Label above, value below,
/// a thin bar for where it sits in its range. Drag sideways: slowly for fine steps, quickly to
/// cover the range (`DragPrecision`), with a tick under the finger at either end and at the
/// default. Tap to type it on Echoel's number pad (when the page hosts one); double-tap for the
/// default. The one numeric control for every parameter that is not a fader or a pan; a
/// parameter with named values is a picker instead.
struct ParameterField: View {
    @Environment(ProjectStore.self) private var store
    @Environment(ParameterWriter.self) private var writer
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    let address: ParameterAddress
    /// The drag in progress: the control position it has reached and the translation last read.
    @State private var drag: (position: Double, translation: CGFloat)?
    /// What an automation pass wrote under the finger (see `Fader.passed`).
    @State private var passed: Double?

    /// Points of travel for the full range at full speed.
    private static let travel: CGFloat = 240

    var body: some View {
        if let descriptor = store.project.descriptor(for: address), let stored = store.project.value(of: address) {
            VStack(spacing: Theme.Space.xs) {
                field(descriptor, value: passed ?? stored)
                if showsBodyMapping { BodyMappingMenu(target: address) }
            }
        }
    }

    // The mixer also draws empty sends. They start reaching the bus on the first level edit.
    private var showsBodyMapping: Bool {
        guard case .track(let id) = address.owner else { return false }
        guard let bus = address.key.sendTarget else { return true }
        return store.project.track(id)?.send(to: bus) != nil
    }

    private var owner: String { "\(address)" }

    private var isTyped: Bool { pad?.request?.owner == owner }

    /// The tempo the companions are read at: the song's tempo at its start (the tempo map's first
    /// segment is always this value, read here without building the map).
    private var bpm: Double { store.project.tempo }

    /// How times and slow rates read on this device (`TimeReading`), note values by default.
    @AppStorage(TimeReadingSetting.key) private var timeReading = TimeReading.standard.rawValue

    /// The value as a rhythm in the chosen reading: nil for anything that is no time or slow rate.
    private func rhythm(of value: Double, _ descriptor: ParameterDescriptor) -> ParameterText.RhythmText? {
        guard descriptor.address.key != SynthParameter.samplerRoot.key else { return nil }
        return ParameterText.rhythm(value, unit: descriptor.unit, bpm: bpm, reading: TimeReadingSetting.reading(timeReading),
                                    marks: ParameterFormat.marks)
    }

    /// A move to `position` (0…1): on note values at the song's tempo for a rhythmic parameter while
    /// times read as note values, else on the field's own grid (`movedValue`).
    private func move(to position: Double, _ descriptor: ParameterDescriptor) -> Double? {
        if descriptor.isRhythmic, TimeReadingSetting.reading(timeReading) == .noteValue,
           let note = ParameterText.nearestNote(to: descriptor.value(forNormalized: position), unit: descriptor.unit,
                                                range: descriptor.range, bpm: bpm) {
            return writer.set(address, to: note, coalescingKey: "parameter.\(address)")
        }
        return writer.set(address, normalized: position, gesture: true)
    }

    /// What the field shows large.
    private func mainText(of value: Double, _ descriptor: ParameterDescriptor) -> String {
        rhythm(of: value, descriptor)?.main ?? ParameterFormat.text(value, descriptor: descriptor)
    }

    /// The value in the calculator's other two forms, small beside it (2026-11-27): a time as its
    /// rate and note value, a slow rate as its time and note value — "2,6̅ Hz · 1/8 dotted" beside
    /// 375 ms at 120 BPM; "≈ 1/8 dotted" when the time is near the note, not on it. A cutoff in
    /// hertz is a pitch, not a rhythm, and has none.
    private func companions(of value: Double, _ descriptor: ParameterDescriptor) -> String? {
        if let rhythm = rhythm(of: value, descriptor) {
            return rhythm.others.isEmpty ? nil : rhythm.others.joined(separator: " · ")
        }
        let forms = ParameterText.companions(value, unit: descriptor.unit, bpm: bpm, marks: ParameterFormat.marks)
        let parts = [forms.other?.compact, forms.note?.name].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The companions as VoiceOver reads them, after the value.
    private func spokenCompanions(of value: Double, _ descriptor: ParameterDescriptor) -> String {
        if let rhythm = rhythm(of: value, descriptor) {
            return rhythm.othersSpoken.isEmpty ? "" : ", " + rhythm.othersSpoken.joined(separator: ", ")
        }
        let forms = ParameterText.companions(value, unit: descriptor.unit, bpm: bpm, marks: ParameterFormat.marks)
        let parts = [forms.other?.spoken, forms.note?.name].compactMap { $0 }
        return parts.isEmpty ? "" : ", " + parts.joined(separator: ", ")
    }

    /// The long-press menu's exact values: the full value and its other forms, each to copy.
    @ViewBuilder private func exactMenu(_ descriptor: ParameterDescriptor, value: Double) -> some View {
        if let shown = ParameterText.value(value, unit: descriptor.unit, marks: ParameterFormat.marks) {
            let forms = ParameterText.companions(value, unit: descriptor.unit, bpm: bpm, marks: ParameterFormat.marks)
            let tempo = ParameterText.value(bpm, unit: .bpm, marks: ParameterFormat.marks)?.full ?? ""
            let line = [shown.full, forms.other?.full, forms.note.map { "\($0.name) at \(tempo)" }]
                .compactMap { $0 }.joined(separator: " = ")
            Section(line) {
                Button("Copy \(shown.full)", systemImage: "doc.on.doc") { UIPasteboard.general.string = shown.full }
                if let other = forms.other {
                    Button("Copy \(other.full)", systemImage: "doc.on.doc") { UIPasteboard.general.string = other.full }
                }
            }
            if ParameterText.isRhythm(value, unit: descriptor.unit) {
                Section {
                    TimeReadingMenu(unit: descriptor.unit, range: descriptor.range, bpm: bpm) { chosen in
                        writer.set(address, to: chosen, coalescingKey: nil)
                        writer.endGesture()
                    }
                }
            }
        }
    }

    @ViewBuilder private func field(_ descriptor: ParameterDescriptor, value: Double) -> some View {
        let position = descriptor.normalized(value)
        let engaged = drag != nil || isTyped
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs) {
                Text(title(descriptor))
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .lineLimit(1)
                ParameterMarkBadges(address: address)
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text(mainText(of: value, descriptor))
                    .font(Theme.Font.value)
                    .foregroundStyle(engaged ? Theme.Color.accent : Theme.Color.text)
                    .lineLimit(1)
                if let note = companions(of: value, descriptor) {
                    Text(note)
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.Color.surfaceRaised)
                    Rectangle().fill(Theme.Color.accent)
                        .frame(width: geometry.size.width * CGFloat(position))
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
        }
        .padding(Theme.Space.s)
        .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surface))
        // A control's boundary (3.6:1), the accent while it is held or typed into.
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium)
            .strokeBorder(engaged ? Theme.Color.accent : Theme.Color.borderStrong, lineWidth: 1))
        .animation(Theme.Motion.quick, value: engaged)
        .contentShape(Rectangle())
        .parameterScrub(changed: { translation, speed in
            let reached = drag ?? (position: position, translation: 0)
            let moved = translation - reached.translation
            let scale = DragPrecision.scale(speed: Double(speed))
            let next = Swift.min(Swift.max(reached.position + Double(moved / Self.travel) * scale, 0), 1)
            drag = (position: next, translation: translation)
            passed = move(to: next, descriptor)
        }, ended: { _ in
            drag = nil
            passed = nil
            writer.endGesture()
        })
        .onTapGesture(count: 2) { writer.reset(address) }
        .onTapGesture { openPad(descriptor, value: value) }
        .sensoryFeedback(.selection, trigger: value) { old, new in
            drag != nil && DragPrecision.reachesDetent(from: old, to: new, standard: descriptor.defaultValue,
                                                       range: descriptor.range)
        }
        .accessibilityElement()
        .accessibilityLabel(spokenTitle(descriptor))
        .accessibilityValue((rhythm(of: value, descriptor)?.mainSpoken ?? ParameterFormat.spoken(value, descriptor: descriptor))
                            + spokenCompanions(of: value, descriptor) + ParameterMarks.spoken(address, in: store.project))
        .accessibilityAdjustableAction { direction in
            adjust(descriptor, value: value, increment: direction == .increment)
        }
        // A tap and a double-tap hang side by side here: VoiceOver's double-tap is the tap's action,
        // typing, and never the touch double-tap that resets (W18, the double-tap trap).
        .accessibilityAction { openPad(descriptor, value: value) }
        .accessibilityAction(named: "Type a Value") { openPad(descriptor, value: value) }
        .accessibilityAction(named: "Reset") { writer.reset(address) }
        .midiLearnable(address, title: spokenTitle(descriptor)) { exactMenu(descriptor, value: value) }
    }

    /// The pad for this field, typed in the unit a musician reads (ms, %, Hz).
    private func openPad(_ descriptor: ParameterDescriptor, value: Double) {
        pad?.type(address, descriptor: descriptor, value: value, title: spokenTitle(descriptor), owner: owner, writer: writer)
    }

    /// The name as VoiceOver says it and the pad's title shows it: a send in words, "Send to
    /// Return 1" — the field's own "→ Return 1" was read with its arrow (W18, m6).
    private func spokenTitle(_ descriptor: ParameterDescriptor) -> String {
        if let target = address.key.sendTarget, let track = store.project.track(target) { return "Send to \(track.name)" }
        return title(descriptor)
    }

    /// A note-value swipe uses the same musical grid as a drag. Write the exact value as a
    /// separate edit so the ordinary four-digit movement grid cannot round a triplet.
    private func adjust(_ descriptor: ParameterDescriptor, value: Double, increment: Bool) {
        if descriptor.isRhythmic, TimeReadingSetting.reading(timeReading) == .noteValue,
           let next = ParameterText.noteStep(from: value, increment: increment, unit: descriptor.unit,
                                             range: descriptor.range, bpm: bpm) {
            if next != value { writer.set(address, to: next, coalescingKey: nil) }
            return
        }
        let step = Self.step(descriptor)
        writer.set(address, normalized: descriptor.normalized(value) + (increment ? step : -step), gesture: false)
    }

    /// One VoiceOver swipe: one whole step of a stepped value (a semitone of the root key), else
    /// 2 % of the travel.
    private static func step(_ descriptor: ParameterDescriptor) -> Double {
        let span = descriptor.range.upperBound - descriptor.range.lowerBound
        return descriptor.taper == .stepped && span > 0 ? 1 / span : 0.02
    }

    /// The parameter's own name, without the track name the descriptor carries for lists.
    private func title(_ descriptor: ParameterDescriptor) -> String {
        if let target = address.key.sendTarget { return store.project.track(target).map { "→ \($0.name)" } ?? descriptor.title }
        return SynthParameter.builtIn(address.key)?.title ?? descriptor.title
    }
}

extension NumberPadController {
    /// Opens the pad for a song parameter; the typed value goes through the writer, like a drag,
    /// as one undo step. A named choice is not typed (it is a picker), so nothing opens.
    func type(_ address: ParameterAddress, descriptor: ParameterDescriptor, value: Double, title: String,
              owner: String, writer: ParameterWriter) {
        guard let format = NumberEntryFormat(descriptor) else { return }
        open(NumberPadRequest(owner: owner, title: title, format: format, range: descriptor.range,
                              value: value, standard: descriptor.defaultValue) { typed in
            writer.set(address, to: typed, coalescingKey: nil)
            writer.endGesture()
        })
    }
}
