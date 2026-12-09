import EchoelCore
import EchoelDSP
import Foundation

/// The stretches of a rendered song between its markers: where a musician asks "how loud is the
/// chorus". Frames come from the same cue points the WAV file carries (`WAVFile.cues`), so a
/// section starts at the frame its marker sits at in the written file — one time base, one rounding.
public enum MarkerSections {
    public struct Section: Equatable, Sendable {
        public let name: String
        public let span: SectionLoudness.Span
    }

    /// Name of the stretch before the first marker, when the first marker is not at the start.
    public static let startName = "Start"

    /// One section per marker, each running to the next marker and the last to `frameCount`; the
    /// stretch before a first marker past frame 0 is named `startName`. A marker at or past the end
    /// and a section of no length are left out, no markers give no sections, and at most
    /// `SectionLoudness.maximumSections` come back.
    public static func sections(for project: Project, sampleRate: Double, frameCount: Int) -> [Section] {
        sections(cues: WAVFile.cues(for: project, sampleRate: sampleRate), frameCount: frameCount)
    }

    public static func sections(cues: [WAVCue], frameCount: Int) -> [Section] {
        guard frameCount > 0 else { return [] }
        let inOrder = cues.enumerated()
            .filter { $0.element.frame >= 0 && $0.element.frame < frameCount }
            .sorted { ($0.element.frame, $0.offset) < ($1.element.frame, $1.offset) }
            .map(\.element)
        guard let first = inOrder.first else { return [] }
        var starts = inOrder.map { (frame: $0.frame, name: $0.name) }
        if first.frame > 0 { starts.insert((frame: 0, name: startName), at: 0) }
        var sections: [Section] = []
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1].frame : frameCount
            guard end > start.frame else { continue }
            sections.append(Section(name: start.name, span: SectionLoudness.Span(startFrame: start.frame, endFrame: end)))
            if sections.count == SectionLoudness.maximumSections { break }
        }
        return sections
    }
}
