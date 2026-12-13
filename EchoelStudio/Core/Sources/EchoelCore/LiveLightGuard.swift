/// One per live output. Hold retains the last limited values, never a future cue.
/// Fresh routes start dark. Blackout wins even if released while Hold stays on.
/// Maintenance frames and the output's shutdown path remain the sender's responsibility.
public struct LiveLightGuard: Sendable {
    private var single = LightSlew()
    private var rig = RigFlashGuard()
    private var patch: [PatchedFixture] = []
    private var previous: RigState = [:]
    private var heldDark = false

    public init() {}

    private mutating func shouldDarken(hold: Bool, blackout: Bool) -> Bool {
        heldDark = hold && (heldDark || blackout)
        return blackout || heldDark
    }

    /// The caller creates a new guard when the receiver, universe or slot layout changes.
    public mutating func fixture(_ target: @autoclosure () -> LightFixture.Look, after seconds: Double,
                                 hold: Bool, blackout: Bool) -> LightFixture.Look {
        if !patch.isEmpty { self = Self() }
        let dark = shouldDarken(hold: hold, blackout: blackout)
        let goal = dark ? LightFixture.Look.dark : (hold ? single.current : target())
        return single.next(towards: goal, after: seconds)
    }

    public mutating func show(_ target: RigState, lighting: Lighting, after seconds: Double,
                              hold: Bool, blackout: Bool) -> RigState {
        if patch != lighting.fixtures {
            // Never route the former fixture's held brightness to a new address.
            // A rename alone does not affect the patch.
            let retained = Set(lighting.fixtures.compactMap { fixture -> FixtureID? in
                guard let old = patch.first(where: { $0.id == fixture.id }),
                      old.universe == fixture.universe, old.address == fixture.address,
                      old.profileName == fixture.profileName else { return nil }
                return fixture.id
            })
            var refreshed = lighting.restState
            for id in retained {
                if let last = previous[id] { refreshed[id] = last }
            }
            previous = refreshed
            rig.retain(retained)
            single = LightSlew()
            patch = lighting.fixtures
        }
        let dark = shouldDarken(hold: hold, blackout: blackout)
        var goal = dark ? RigFlashGuard.dark(previous) : (hold ? previous : target)
        if hold && !dark {
            for fixture in patch {
                if fixture.profile == .strobe { goal[fixture.id]?[.dimmer] = 0 }
                if fixture.profile == .rgbaUV { goal[fixture.id]?[.uv] = 0 }
            }
        }
        previous = rig.next(towards: goal, after: seconds)
        return previous
    }

    /// Preserve the last sent pan and tilt even while newer cues are being calculated.
    public var positionForExit: RigState? { previous.isEmpty ? nil : previous }
}
