/// Two optional shortcuts into the song's ordinary modulation matrix. Sensor selection,
/// freshness and consent belong to the existing producers. Heart rate is a continuous
/// reading, never a beat trigger or a transport clock.
public enum ZetaBodyMapping: CaseIterable, Hashable, Sendable {
    case breath, heartRate

    public enum Availability: Equatable, Sendable {
        case available, mapped, muted, preserved, full, unavailable
    }

    public var title: String {
        switch self {
        case .breath: "Breath → Character"
        case .heartRate: "Heart Rate → Cutoff"
        }
    }

    private var source: ModulationSource {
        switch self {
        case .breath: .breath
        case .heartRate: .heartRate
        }
    }

    private func target(_ id: TrackID) -> ParameterAddress {
        let parameter: SynthParameter = self == .breath ? .character : .cutoff
        return ParameterAddress(.track(id), parameter.key)
    }

    /// The Zeta presets start near the top of Character. Move back toward the harmonic
    /// series, and open the filter by at most 6% of its exponential travel. If a custom
    /// patch has too little room, choose the opposite direction once, at insertion.
    private func depth(in project: Project, track id: TrackID) -> Double? {
        let address = target(id)
        guard let track = project.track(id), track.kind == .instrument, track.instrument.isZeta,
              let descriptor = project.descriptor(for: address),
              let value = project.value(of: address), value.isFinite else { return nil }
        let base = descriptor.normalized(value)
        switch self {
        case .breath: return base < 0.25 ? 0.25 : -0.25
        case .heartRate: return base > 0.94 ? -0.06 : 0.06
        }
    }

    public func availability(in project: Project, track id: TrackID) -> Availability {
        guard depth(in: project, track: id) != nil else { return .unavailable }
        switch Modulation.pair(source, to: target(id), in: project) {
        case .available: return .available
        case .full: return .full
        case .preserved: return .preserved
        case .existing(let routes): return routes.contains(where: \.enabled) ? .mapped : .muted
        }
    }

    /// Recheck both the open document and the destination at the time of the tap.
    @MainActor public func add(in store: ProjectStore, track id: TrackID, generation: Int) throws {
        guard let amount = depth(in: store.project, track: id),
              var route = Modulation.newRoute(source, to: target(id), in: store, generation: generation) else {
            throw CommandError.invalidValue(parameter: "route", reason: "select an available Zeta mapping")
        }
        route.depth = amount
        try store.perform([.setModRoute(route)], title: title)
    }

    /// Offer quick removal only for a single unchanged default. Edited or stacked
    /// mappings belong to the full editor. The selection validates again on removal.
    @MainActor public func removable(in store: ProjectStore, track id: TrackID) -> ModulationRouteSelection? {
        let song = store.project
        guard let amount = depth(in: song, track: id),
              case .existing(let routes) = Modulation.pair(source, to: target(id), in: song),
              routes.count == 1, let route = routes.first,
              route.enabled, route.depth == amount, route.curve == .linear, route.polarity == .unipolar else {
            return nil
        }
        return ModulationRouteSelection(route, generation: store.documentGeneration)
    }
}
