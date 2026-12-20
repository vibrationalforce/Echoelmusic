import SwiftUI
#if os(iOS)
import EchoelCore
import UIKit
#endif

/// The one switch style. The system switch is a green pill with a sliding knob; Echoel's is a
/// small rectangle with the earlier instrument's radius: bio-green when on (the accent means
/// "active"), a raised surface with a control boundary when off. The knob does not slide — it
/// fades from one end to the other, because motion here is opacity and colour only. Colour is
/// never the only cue: the knob's end says on or off, and VoiceOver hears a switch with its value.
///
/// It lives in `Plugins/Shared` and draws from `EchoelBrand`, so the app and the AUv3 extension
/// compile the same switch (`project.yml`: the app lists it by path) — a toggle in a host's plugin
/// window is the Studio's toggle.
///
/// Set once for a page with `.echoelList()` (or `.toggleStyle(EchoelToggleStyle())`). A toggle
/// inside a `Menu` is drawn by the system as a checkmark row, and that is right.
struct EchoelToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        EchoelToggleRow(configuration: configuration)
    }
}

/// The row a toggle draws: its label, then the switch, the whole row one touch target.
private struct EchoelToggleRow: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: EchoelBrand.Space.m) {
                configuration.label
                    .font(EchoelBrand.Font.body)
                    .foregroundStyle(EchoelBrand.Color.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                EchoelSwitch(isOn: configuration.isOn)
            }
            .frame(minHeight: EchoelBrand.touch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

/// The switch itself, drawn from the theme.
struct EchoelSwitch: View {
    let isOn: Bool

    private static let width: CGFloat = 46
    private static let height: CGFloat = 26
    private static let inset: CGFloat = 3

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: EchoelBrand.Radius.medium)
                .fill(isOn ? EchoelBrand.Color.accent : EchoelBrand.Color.surfaceRaised)
            RoundedRectangle(cornerRadius: EchoelBrand.Radius.medium)
                .strokeBorder(EchoelBrand.Color.borderStrong, lineWidth: 1)
                .opacity(isOn ? 0 : 1)
            HStack(spacing: 0) {
                knob.opacity(isOn ? 0 : 1)
                Spacer(minLength: 0)
                knob.opacity(isOn ? 1 : 0)
            }
            .padding(Self.inset)
        }
        .frame(width: Self.width, height: Self.height)
        .animation(EchoelBrand.Motion.quick, value: isOn)
        .accessibilityHidden(true)
    }

    private var knob: some View {
        RoundedRectangle(cornerRadius: EchoelBrand.Radius.small)
            .fill(isOn ? EchoelBrand.Color.onAccent : EchoelBrand.Color.textSecondary)
            .frame(width: Self.height - 2 * Self.inset, height: Self.height - 2 * Self.inset)
    }
}

// Shared by the app and its AUv3 editor. A recognizer that fails before it begins
// lets the surrounding scroll view own the entire vertical pan.
extension View {
    func parameterScrub(enabled: Bool = true,
                        changed: @escaping (CGFloat, CGFloat) -> Void,
                        ended: @escaping (Bool) -> Void) -> some View {
        #if os(iOS)
        gesture(ParameterPan(enabled: enabled, changed: changed, ended: ended))
        #else
        // The native Mac editor uses a mouse drag; trackpad scrolling is a separate event.
        gesture(DragGesture(minimumDistance: 2)
            .onChanged { changed(-$0.translation.height, -$0.velocity.height) }
            .onEnded { _ in ended(true) }, including: enabled ? .all : .subviews)
        #endif
    }
}

#if os(iOS)
enum MixerDrag: Equatable { case level, pan }

extension View {
    /// The fader follows the absolute local y coordinate. Pan follows horizontal translation.
    func mixerDrag(_ control: MixerDrag, changed: @escaping (CGFloat) -> Void,
                   ended: @escaping () -> Void) -> some View {
        gesture(ParameterPan(enabled: true, changed: { value, _ in changed(value) },
                             ended: { _ in ended() }, mixer: control))
    }
}

private struct ParameterPan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let changed: (CGFloat, CGFloat) -> Void
    let ended: (Bool) -> Void
    var mixer: MixerDrag? = nil

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        context.coordinator.vertical = mixer == .level
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        context.coordinator.vertical = mixer == .level
        if pan.isEnabled != enabled { pan.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began:
            if mixer == nil {
                context.coordinator.lastTranslation = 0
                pan.setTranslation(.zero, in: nil)
                return
            }
            context.coordinator.lastTranslation = nil
            fallthrough
        case .changed, .ended:
            // After lift there is no finger whose absolute location could set a level.
            if mixer == .level, pan.state == .ended {
                ended(true)
                return
            }
            let travel = mixer == .level ? context.converter.localLocation.y : pan.translation(in: nil).x
            if travel.isFinite, travel != context.coordinator.lastTranslation {
                context.coordinator.lastTranslation = travel
                changed(travel, pan.velocity(in: nil).x)
            }
            if pan.state == .ended { ended(true) }
        case .cancelled:
            ended(false)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var vertical = false
        var lastTranslation: CGFloat?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let travel = pan.translation(in: nil)
            if vertical { return DragPrecision.startsVerticalEdit(x: Double(travel.x), y: Double(travel.y)) }
            return DragPrecision.startsHorizontalEdit(x: Double(travel.x), y: Double(travel.y))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer,
                  let view = gestureRecognizer.view else { return false }
            return view === scroll || view.isDescendant(of: scroll)
        }
    }
}
#endif
