import Foundation

/// Which body data may leave the device over a connection, and when. Ported from the earlier
/// app's `BioEgressPolicy` (its two gates are kept as they were proven) and given the third gate
/// Echoel Studio adds: nothing of the body goes out until the musician turns body sharing on in
/// the Connections panel. Pure; `ConnectionsPolicyTests` replays every decision.
///
/// Three questions, asked in this order, each failing closed:
/// 1. **May this body's numbers leave at all?** Only what Echoel measures itself — the camera,
///    a chest strap and the phone's own motion sensors. Anything read from the Health store stays on the device, whatever the
///    musician switches on (App Store Review 5.1.3: Health data is never shared with third
///    parties, and a UDP packet to a typed host is beyond our vouching).
/// 2. **Did the musician ask?** `Consent.sharesBody` is the panel's toggle, off at every launch.
/// 3. **May this number leave?** A `.derived` value is what the instrument plays with — a pulse in
///    beats per minute, a coherence 0 … 1 — and goes with body sharing. A `.clinical` value is
///    what a cardiologist would read off (RMSSD, SDNN, pNN50 in medical units) and needs its own
///    consent. `.raw` — a waveform, an interval series — never leaves; no switch reaches it.
/// An address nobody classified is refused, so a new address ships silent until someone decides.
public enum BioEgressPolicy {
    public enum FieldClass: String, Sendable, CaseIterable {
        case derived
        case clinical
        case raw
    }

    /// What the musician has switched on. Both start off and are not stored across launches.
    public struct Consent: Equatable, Sendable {
        public var sharesBody: Bool
        public var sharesClinicalDetail: Bool

        public init(sharesBody: Bool = false, sharesClinicalDetail: Bool = false) {
            self.sharesBody = sharesBody
            self.sharesClinicalDetail = sharesClinicalDetail
        }

        public static let off = Consent()

        /// A live grant covers the receivers the musician chose. Editing a host or port
        /// on a route that can carry the body needs a fresh grant, even with its socket off.
        /// Compare the committed values so a repeat submission leaves the performance alone.
        public func afterReceiverEdit<Value: Equatable>(from old: Value, to new: Value,
                                                        carriesBody: Bool) -> Self {
            carriesBody && old != new ? .off : self
        }
    }

    /// Gate 1. No `default`, on purpose: a source added to `BodyChannel.Source` does not compile
    /// here until someone decides whether it may leave the device — that compile error is the
    /// review step. A default would hand a future Health-derived source the answer silently.
    public static func allowsEgress(_ source: BodyChannel.Source) -> Bool {
        switch source {
        case .camera, .ble, .motion:
            return true
        case .health:
            return false
        }
    }

    /// Whether a modulation source measures the body: its stored name begins with `body.` — the
    /// pulse, HRV, coherence, the breath and the phone's own motion. An LFO, a macro, a wheel and
    /// the song's Weave do not.
    public static func measuresBody(_ source: ModulationSource) -> Bool {
        source.rawValue.hasPrefix("body.")
    }

    /// Whether a value of `source` may leave the device on a wire that is not a Connections
    /// address: a note's pressure and slide on a MIDI output, the body in the live stream's
    /// picture. A body source needs the same consent as every other connection (gate 2) — a MIDI
    /// output and a stream are wires off the device like any other. A source that is not the
    /// body's needs none. Whether the READING may leave — never one from the Health store — is
    /// decided where the value is stored (`ModulationInputs.shareableValue`), which is gate 1.
    public static func allowsLeaving(of source: ModulationSource, consent: Consent) -> Bool {
        !measuresBody(source) || consent.sharesBody
    }

    /// Whether Flow may follow the pulse now (`FlowTempo`). On this device, always. While the tempo
    /// this phone plays leaves it — a MIDI clock out, a jam it hosts, the OSC connection's tempo
    /// and beat, the light's beat on Art-Net or sACN — a tempo that follows the pulse is the body's on a wire off the device, in small
    /// steps, and needs the same consent as every other (gate 2). Without it Flow holds the tempo
    /// where it is: the caller hands Flow no pulse, which is what Flow does with an untrusted one.
    public static func allowsFollowingThePulse(tempoLeaves: Bool, consent: Consent) -> Bool {
        !tempoLeaves || consent.sharesBody
    }

    /// Whether a pulse may be taken into the song now (Cycle Tones, Body): one gesture, not a
    /// follow, but the tempo it writes is the pulse moved by whole octaves — between 60 and 119 the
    /// pulse itself — and the key is made from it. So it asks what following asks, and more: never
    /// a pulse read from the Health store (gate 1 — a song's tempo can leave later, whatever is on
    /// now), and while the tempo this phone plays leaves it, only with Share Body Data on (gate 2).
    public static func allowsTakingThePulse(from source: BodyChannel.Source, tempoLeaves: Bool, consent: Consent) -> Bool {
        allowsEgress(source) && allowsFollowingThePulse(tempoLeaves: tempoLeaves, consent: consent)
    }

    public static let clinicalAddresses: Set<String> = [
        "/echoelmusic/bio/heart/rmssd",
        "/echoelmusic/bio/heart/pnn50",
        "/echoelmusic/bio/heart/sdnn",
    ]

    public static let derivedAddresses: Set<String> = [
        "/echoelmusic/bio/synthetic",
        "/echoelmusic/bio/heart/bpm",
        "/echoelmusic/bio/heart/hrv",
        "/echoelmusic/bio/breath/rate",
        "/echoelmusic/bio/breath/phase",
        "/echoelmusic/bio/coherence",
        "/echoelmusic/bio/motion",
    ]

    /// The song's own state — not the body. Listed one by one rather than as a prefix, so an
    /// address added to the namespace ships silent until it is classified here.
    public static let musicAddresses: Set<String> = [
        "/echoelmusic/music/tempo",
        "/echoelmusic/music/key/root",
        "/echoelmusic/music/beat/phase",
        "/echoelmusic/music/level/master",
        "/echoelmusic/music/note/count",
    ]

    /// Namespaces whose every member is a derived control value.
    public static let derivedPrefixes: [String] = [
        "/echoelmusic/bio/event/",
        "/echoelmusic/mod/",
    ]

    /// The namespaces whose addresses may carry a body: every `/bio/` address is a measurement,
    /// and a modulation tap (`/mod/`) carries whatever a route feeds it — a body route included,
    /// and the address cannot say which. Both need consent; everything else under
    /// `/echoelmusic/` is the song's.
    public static let bodyPrefixes: [String] = [
        "/echoelmusic/bio/",
        "/echoelmusic/mod/",
    ]

    /// Whether an address may carry body data at all (gates 1 and 2 apply), as against the song's.
    public static func carriesBody(address: String) -> Bool {
        bodyPrefixes.contains { address.hasPrefix($0) }
    }

    /// The class of an address, or nil when nothing here knows it — which the caller reads as "do
    /// not send", never as "probably fine".
    public static func fieldClass(ofOSCAddress address: String) -> FieldClass? {
        if clinicalAddresses.contains(address) { return .clinical }
        if derivedAddresses.contains(address) { return .derived }
        if musicAddresses.contains(address) { return .derived }
        if derivedPrefixes.contains(where: { address.hasPrefix($0) }) { return .derived }
        return nil
    }

    /// Gate 3 alone. `.raw` ignores the consent: there is no setting under which it is true.
    public static func allowsEgress(fieldClass: FieldClass, consent: Consent) -> Bool {
        switch fieldClass {
        case .derived: return true
        case .clinical: return consent.sharesClinicalDetail
        case .raw: return false
        }
    }

    /// The whole decision for one message. A body address needs an allowed source, body sharing
    /// and an allowed class; a song address needs only its class. Callers ask this and never
    /// re-state the rule at the call site — a rule copied there is a rule whose test passes with
    /// the real guard deleted.
    public static func allowsEgress(address: String, source: BodyChannel.Source?, consent: Consent) -> Bool {
        guard let fieldClass = fieldClass(ofOSCAddress: address) else { return false }
        if carriesBody(address: address) {
            guard consent.sharesBody, let source, allowsEgress(source) else { return false }
        }
        return allowsEgress(fieldClass: fieldClass, consent: consent)
    }
}
