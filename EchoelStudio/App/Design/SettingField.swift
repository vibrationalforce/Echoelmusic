import EchoelCore
import Foundation
import SwiftUI

/// A whole number that belongs to this device, not to the song — a port, a universe, a DMX
/// channel, a stream's bit rate — in Echoel's value field: label above, value, a thin bar for where
/// it sits in its range. It reads and behaves like `ParameterField`: drag sideways (slowly for
/// fine steps, quickly across the range, `DragPrecision`), tap to type it on Echoel's number pad
/// (when the page hosts one, `numberPadHost()`), double-tap for the standard value. A device
/// setting is no `Command`, so the field hands the new value to `commit` instead of the writer.
struct SettingField: View {
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    let title: String
    let value: Int
    let range: ClosedRange<Int>
    /// Shown after the number with a space ("kbit/s"); empty for a plain count.
    var unit = ""
    /// Decimal places the whole-number value is shown with: 2 shows 150 as 1.50 (a colour
    /// correction's exposure in hundredths of a stop). 0 shows it as it is.
    var decimals = 0
    /// The grid the value lands on (100 for a bit rate, 1 for a port).
    var step = 1
    /// One VoiceOver swipe, where the grid is finer than a step anyone would swipe: a tempo kept in
    /// hundredths moves a whole BPM, a fade a hundredth of a second (audit A3 #14: a swipe moved
    /// 0.01 BPM, one cent, one millisecond). Nil swipes by `step`.
    var adjustStep: Int?
    /// What double-tap and the pad's Default key return to; nil when there is none.
    var standard: Int?
    /// Spoken after the number instead of `unit` ("kilobits a second").
    var spokenUnit: String?
    var spokenTitle: String?
    /// False where every change reopens something (a live connection's port): the value is then
    /// typed or stepped, never dragged through thousands of intermediate values.
    var drags = true
    /// Inside an editable canvas, keep a drag local until it finishes with one finger.
    var canvasContacts: ArrangeContacts?
    /// Several rows can have the same title while editing different values.
    var padOwner: String?
    /// For values displayed at lower precision than they are stored. True moves up one swipe.
    var exactAdjustment: ((Bool) -> Void)?
    let commit: (Int) -> Void
    /// Called when a change is complete — a drag lifts, a value is typed, a VoiceOver step or a
    /// reset lands — so a caller that coalesces a drag's commits into one undo step can close it.
    var ended: (() -> Void)?
    /// The drag in progress: the unrounded value it has reached and the translation last read.
    @State private var drag: (value: Double, translation: CGFloat)?

    /// Points of travel for the full range at full speed (as `ParameterField`).
    private static let travel: CGFloat = 240

    var body: some View {
        let span = Double(range.upperBound - range.lowerBound)
        let bounded = Swift.min(Swift.max(displayedValue, range.lowerBound), range.upperBound)
        let position = span > 0 ? Double(bounded - range.lowerBound) / span : 0
        let engaged = drag != nil || pad?.request?.owner == owner
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .lineLimit(1)
            Text(shown)
                .font(Theme.Font.value)
                .foregroundStyle(engaged ? Theme.Color.accent : Theme.Color.text)
                .lineLimit(1)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.Color.surfaceRaised)
                    Rectangle().fill(Theme.Color.accent).frame(width: geometry.size.width * CGFloat(position))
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
        .parameterScrub(enabled: drags, changed: { translation, speed in
            guard canvasContacts?.blocksEdits != true else { return }
            let reached = drag ?? (value: Double(value), translation: 0)
            let moved = translation - reached.translation
            let scale = DragPrecision.scale(speed: Double(speed))
            let next = Swift.min(Swift.max(reached.value + Double(moved / Self.travel) * span * scale,
                                           Double(range.lowerBound)), Double(range.upperBound))
            drag = (value: next, translation: translation)
            let landed = snapped(Int(next.rounded()))
            if canvasContacts == nil, landed != value { commit(landed) }
        }, ended: { completed in
            if completed, let canvasContacts, !canvasContacts.blocksEdits, let drag {
                let landed = snapped(Int(drag.value.rounded()))
                if landed != value { commit(landed) }
            }
            drag = nil
            ended?()
        })
        .onTapGesture(count: 2) { if canvasContacts?.blocksEdits != true, let standard { finish(snapped(standard)) } }
        .onTapGesture { if canvasContacts?.blocksEdits != true { typeValue() } }
        .sensoryFeedback(.selection, trigger: value) { old, new in
            drag != nil && DragPrecision.reachesDetent(from: Double(old), to: Double(new),
                                                       standard: standard.map { Double(snapped($0)) },
                                                       range: Double(range.lowerBound)...Double(range.upperBound))
        }
        .accessibilityElement()
        .accessibilityLabel(spokenTitle ?? title)
        .accessibilityValue(spokenUnit.map { "\(number) \($0)" } ?? shown)
        .accessibilityAdjustableAction { direction in
            if let exactAdjustment {
                exactAdjustment(direction == .increment)
                ended?()
                return
            }
            let swipe = Swift.max(adjustStep ?? step, step)
            finish(snapped(value + (direction == .increment ? swipe : -swipe)))
        }
        // As `ParameterField`: VoiceOver's double-tap types the value, as a tap does, and never
        // falls through to the touch double-tap that returns it to the standard (W18); Reset is an
        // action of its own where there is a standard.
        .accessibilityAction { typeValue() }
        .accessibilityAction(named: "Type a Value", typeValue)
        .accessibilityActions {
            if let standard {
                Button("Reset") { finish(snapped(standard)) }
            }
        }
    }

    /// One whole change: committed, then closed.
    private func finish(_ landed: Int) {
        commit(landed)
        ended?()
    }

    private var displayedValue: Int {
        guard let canvasContacts, !canvasContacts.blocksEdits, let drag else { return value }
        return snapped(Int(drag.value.rounded()))
    }

    private var number: String {
        guard decimals > 0 else { return String(displayedValue) }
        return String(format: "%.\(decimals)f", Double(displayedValue) / divisor)
    }

    private var divisor: Double { Foundation.pow(10, Double(Swift.min(decimals, 6))) }

    private var shown: String { unit.isEmpty ? number : "\(number) \(unit)" }

    private var owner: String { padOwner ?? "setting.\(title)" }

    /// The value on Echoel's number pad, whole numbers; it lands on the field's grid.
    private func typeValue() {
        guard let pad else { return }
        let bounds = range
        let grid = step
        let deliver = commit
        let close = ended
        pad.open(NumberPadRequest(owner: owner, title: spokenTitle ?? title,
                                  format: NumberEntryFormat(scale: 1 / divisor, decimals: decimals, unit: unit),
                                  range: Double(bounds.lowerBound)...Double(bounds.upperBound),
                                  value: Double(value), standard: standard.map { Double(Self.snapped($0, step: grid, in: bounds)) }) { typed in
            deliver(Self.snapped(Int(typed.rounded()), step: grid, in: bounds))
            close?()
        })
    }

    private func snapped(_ candidate: Int) -> Int { Self.snapped(candidate, step: step, in: range) }

    static func snapped(_ candidate: Int, step: Int, in range: ClosedRange<Int>) -> Int {
        let grid = Swift.max(1, step)
        let rounded = grid == 1 ? candidate : (candidate + grid / 2) / grid * grid
        return Swift.min(range.upperBound, Swift.max(range.lowerBound, rounded))
    }
}
