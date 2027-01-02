/// A producer's transition on one track, written as editable volume automation.
public enum ArrangementBridge {
    public enum Style: String, CaseIterable, Identifiable, Sendable {
        case pullback, fadeAndReturn
        public var id: Self { self }
    }

    public enum Rejection: Error, Equatable, Sendable {
        case invalidTrack, invalidSpan, existingMovement, noHeadroom, laneFull
    }

    /// The bar containing the cue and the bar line after a one- or two-bar span, in the song's
    /// actual meter. A signature change inside the bridge does not move the return off the bar.
    public static func span(in meter: MeterMap, cue: Tick, bars: Int) throws -> ClosedRange<Tick> {
        guard (0...MusicalTime.maximumTick).contains(cue), (1...2).contains(bars) else {
            throw Rejection.invalidSpan
        }
        let first = meter.bar(at: cue)
        let start = meter.tick(ofBar: first)
        let end = meter.tick(ofBar: first + Int64(bars))
        guard start >= 0, end <= MusicalTime.maximumTick, end - start >= 4 else {
            throw Rejection.invalidSpan
        }
        return start...end
    }

    public static func command(in project: Project, track: TrackID, cue: Tick, bars: Int,
                               style: Style) throws -> Command {
        guard let source = project.track(track), source.kind == .audio || source.kind == .instrument else {
            throw Rejection.invalidTrack
        }
        let meter = project.meterMap
        let span = try span(in: meter, cue: cue, bars: bars)
        let start = span.lowerBound, end = span.upperBound
        let target = ParameterAddress.volume(track)
        let lane = project.automation(for: target)
        let before = lane?.points ?? []
        let baseline = lane?.value(at: start) ?? source.mixer.volumeDB
        // Only write on a flat stretch. No interior point may be replaced, even one on a flat line.
        // If a nonconstant segment crosses either boundary, monotonic interpolation means its
        // values at the two boundaries differ unless there are intervening points (already rejected).
        guard !before.contains(where: { start < $0.tick && $0.tick < end }),
              (lane?.value(at: end) ?? baseline) == baseline else {
            throw Rejection.existingMovement
        }
        let floor = MixerStrip.volumeRange.lowerBound
        let depth: Double = style == .pullback ? 24 : 12
        let low = max(floor, baseline - depth)
        guard low < baseline else { throw Rejection.noHeadroom }

        let attack = max(1, min((end - start) / 4, meter.ticksPerBeat(at: start) / 8))
        let release = max(1, min((end - start) / 4, meter.ticksPerBeat(at: end - 1) / 8))
        var bridge = [AutomationPoint(tick: start, value: baseline)]
        if style == .pullback {
            bridge += [AutomationPoint(tick: start + attack, value: low),
                       AutomationPoint(tick: end - release, value: low)]
        } else {
            bridge += [AutomationPoint(tick: end - release, value: low)]
        }

        // Reuse the outgoing curve at an existing end point. If the end falls later on a flat
        // segment, adding a point with the same value does not change it.
        bridge.append(before.first(where: { $0.tick == end }) ?? AutomationPoint(tick: end, value: baseline))
        var points = Array(before.prefix { $0.tick < start })
        points.append(contentsOf: bridge)
        points.append(contentsOf: before.drop(while: { $0.tick <= end }))
        guard points.count <= AutomationLane.maximumPoints else { throw Rejection.laneFull }
        return .setAutomation(target, points: points)
    }
}
