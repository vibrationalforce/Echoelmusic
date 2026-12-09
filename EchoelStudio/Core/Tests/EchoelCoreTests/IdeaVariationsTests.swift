import XCTest
@testable import EchoelCore

final class IdeaVariationsTests: XCTestCase {
    private var request: IdeaEngine.Request {
        IdeaEngine.Request(context: MusicalContext(root: 0, scale: .major), meter: TimeSignature(4, 4), bars: 8, seed: 7, bass: true)
    }

    func testVariationsAreDistinctDeterministicAndInTheSongKey() throws {
        let choices = IdeaEngine.variations(request)
        XCTAssertGreaterThan(choices.count, 1)
        XCTAssertLessThanOrEqual(choices.count, 8)
        XCTAssertEqual(choices, IdeaEngine.variations(request))
        XCTAssertEqual(choices.first?.seed, request.seed)
        XCTAssertEqual(choices.first?.proposal, IdeaEngine.propose(request))
        for (index, choice) in choices.enumerated() {
            XCTAssertEqual(choice.proposal, IdeaEngine.propose(request.withSeed(choice.seed)))
            XCTAssertEqual(choice.proposal.length, Tick(request.bars) * MusicalTime.ticksPerBar(request.meter))
            for note in choice.proposal.notes {
                XCTAssertTrue(request.context.contains(note.pitch))
                XCTAssertGreaterThan(note.length, 0)
                XCTAssertGreaterThanOrEqual(note.start, 0)
                XCTAssertLessThanOrEqual(note.start + note.length, choice.proposal.length)
            }
            for other in choices.prefix(index) {
                XCTAssertNotEqual(choice.proposal.notes, other.proposal.notes)
            }
        }
    }

    func testNoKeyAndMissingKickDoNotOfferInvalidChoices() {
        var input = request
        input.context = MusicalContext(root: 0, scale: .chromatic)
        XCTAssertTrue(IdeaEngine.variations(input).isEmpty)
        input = request
        input.kickClip = Clip(name: "Empty", length: 0)
        XCTAssertTrue(IdeaEngine.variations(input).isEmpty)
    }

    func testChoiceDoesNotMutateProjectAndAcceptIsOneUndo() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let id = TrackID()
            try store.perform(.addTrack(id: id, name: "Keys", kind: .instrument, index: nil))
            let before = store.project
            let input = IdeaEngine.Request(context: MusicalContext(root: 0, scale: .major), meter: TimeSignature(4, 4), bars: 8, seed: 7, bass: true)
            let choices = IdeaEngine.variations(input)
            let selected = try XCTUnwrap(choices.last)
            XCTAssertEqual(store.project, before)
            try store.perform(selected.proposal.commands(on: id, in: before), title: "Idea")
            let clip = try XCTUnwrap(store.project.track(id)?.clips.first)
            XCTAssertEqual(clip.length, selected.proposal.length)
            let actual = clip.notes.map { "\($0.pitch):\($0.velocity):\($0.start):\($0.length)" }.sorted()
            let expected = selected.proposal.notes.map { "\($0.pitch):\($0.velocity):\($0.start):\($0.length)" }.sorted()
            XCTAssertEqual(actual, expected)
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }
}
