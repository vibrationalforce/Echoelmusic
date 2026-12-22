/// Cold-path policy for the Studio route editor. It prepares the existing song command without
/// mutating the song, activating an input, or adding another route graph.
public enum ModulationRouteEdit {
    public enum Failure: Error, Equatable { case target, depth, duplicatePair, capacity, stale }

    public static func targets(for owner: ParameterAddress.Owner, in project: Project) -> [ParameterAddress] {
        switch owner {
        case .master: return [.masterVolume, .masterPan]
        case .project: return []
        case .track(let id):
            guard let track = project.track(id), track.kind != .video else { return [] }
            var list: [ParameterAddress] = [.volume(id), .pan(id)]
            list += track.sends.map { .send(id, to: $0.target) }
            if track.kind == .instrument {
                list += track.instrument.device.parameters.map { ParameterAddress(.track(id), $0.key) }
            }
            return list.filter { project.descriptor(for: $0) != nil }
        }
    }

    /// For an edit, only strength, polarity, curve and enabled may change. The original must
    /// still match, preventing a stale sheet from overwriting or resurrecting a route. Older
    /// songs may already have doubled pairs; edit by ID without rejecting these existing routes.
    public static func save(_ proposed: ModulationRoute, replacing original: ModulationRoute?,
                            owner: ParameterAddress.Owner, in project: Project) throws -> Command? {
        guard proposed.target.owner == owner else { throw Failure.target }
        guard proposed.depth.isFinite, (-1...1).contains(proposed.depth) else { throw Failure.depth }
        if let original {
            guard original.id == proposed.id, original.source == proposed.source, original.target == proposed.target,
                  project.modRoutes.first(where: { $0.id == original.id }) == original else { throw Failure.stale }
            if proposed == original { return nil }
        } else {
            guard !project.modRoutes.contains(where: {
                $0.source == proposed.source && $0.target == proposed.target
            }) else { throw Failure.duplicatePair }
            guard !project.modRoutes.contains(where: { $0.id == proposed.id }),
                  !project.storedRoutes.kept.contains(where: { $0.id == proposed.id }) else { throw Failure.stale }
            guard project.storedRoutes.count < Modulation.routeLimit else { throw Failure.capacity }
        }
        guard targets(for: owner, in: project).contains(proposed.target) else { throw Failure.target }
        return .setModRoute(proposed)
    }

    /// Dormant routes can be removed, but a stale editor cannot remove a recent edit.
    public static func remove(_ original: ModulationRoute, owner: ParameterAddress.Owner,
                              in project: Project) throws -> Command {
        guard original.target.owner == owner,
              project.modRoutes.first(where: { $0.id == original.id }) == original else { throw Failure.stale }
        return .removeModRoute(original.id)
    }
}
