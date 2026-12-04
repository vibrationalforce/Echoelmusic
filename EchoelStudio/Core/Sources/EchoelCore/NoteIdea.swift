import Foundation

/// The last Idea rolled in a piano roll: what it rolled from, with which seed, and what it left.
/// Again rolls the same notes with the next seed while the clip still holds what it left and the
/// same notes are still the ones chosen.
public struct NoteIdea: Sendable {
    public let part: NoteDice.Part
    public var seed: UInt64
    /// The chosen notes before the first roll; every Again rolls from these.
    public let original: [Note]
    /// One undo step for a roll and all its Agains (`ProjectStore.perform(_:title:coalescingKey:)`).
    public let undoKey: String
    public var result: [Note] = []

    public init(part: NoteDice.Part, seed: UInt64, original: [Note], undoKey: String) {
        self.part = part
        self.seed = seed
        self.original = original
        self.undoKey = undoKey
    }

    /// Whether Again is offered: the clip still holds the notes the roll left, unchanged, and the
    /// notes chosen now are the ones the idea was rolled on. With other notes chosen, Again would
    /// change notes that are no longer the choice and leave the chosen ones untouched.
    public func stands(in clip: Clip, selection: [Note]) -> Bool {
        guard !result.isEmpty, Set(selection.map(\.id)) == Set(original.map(\.id)) else { return false }
        let byID = Dictionary(clip.notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return result.allSatisfy { byID[$0.id] == $0 }
    }
}
