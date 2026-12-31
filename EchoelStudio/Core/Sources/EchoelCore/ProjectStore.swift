import Observation

/// The one owner of the open project. Every change goes through `perform`, every change is
/// one undo step, and a failed command changes nothing.
///
/// Undo keeps whole-document snapshots. `Project` is made of value types with copy-on-write
/// storage, so a snapshot shares every array it did not change — a fader move copies a few
/// bytes, not the song. Audio data never lives in the document, only references to files.
@MainActor
@Observable
public final class ProjectStore {
    public private(set) var project: Project
    public private(set) var undoStack: [Step] = []
    public private(set) var redoStack: [Step] = []

    /// Counts the documents opened in this store: whoever started work on one song can tell,
    /// before writing, that a different song has been opened since.
    public private(set) var documentGeneration = 0

    /// How many steps undo remembers. The oldest step is dropped beyond it.
    public var undoLimit = 500

    /// The coalescing key of the gesture that is still open (a fader being dragged). Further
    /// performs with the same key extend the last step instead of adding one.
    @ObservationIgnored private var openCoalescingKey: String?

    @ObservationIgnored private var gestureOverride: String?

    /// How many steps were ever added. The length of the stack says nothing once it is full.
    @ObservationIgnored private var stepsMade = 0

    /// Told before an edit takes hosted plugins out of the song, whoever makes it: what they play now
    /// goes in first (`PluginHost`), or it is gone with them. It may perform or absorb their settings.
    @ObservationIgnored public var beforePluginsLeave: ((LeavingPlugins) -> Void)?

    /// Hosted plugins the song holds before an edit and not after it.
    public struct LeavingPlugins: Equatable, Sendable {
        /// Tracks that no longer play their plugin.
        public var instruments: [TrackID] = []
        public var inserts: [InsertID] = []
        public var isEmpty: Bool { instruments.isEmpty && inserts.isEmpty }

        init(instruments: [TrackID], inserts: [InsertID]) {
            self.instruments = instruments
            self.inserts = inserts
        }

        init(from before: Project, to after: Project) {
            func playing(_ track: Track?) -> PluginComponent? {
                guard let track, track.kind == .instrument, track.instrument.device == .plugin else { return nil }
                return track.instrument.plugin
            }
            func hosted(_ song: Project) -> [InsertID: PluginComponent] {
                let all = song.tracks.flatMap(\.inserts) + song.masterInserts
                return Dictionary(all.map { ($0.id, $0.plugin) }, uniquingKeysWith: { first, _ in first })
            }
            instruments = before.tracks.filter { playing($0) != nil && playing(after.track($0.id)) != playing($0) }.map(\.id)
            let kept = hosted(after)
            inserts = hosted(before).filter { kept[$0.key] != $0.value }.map(\.key)
        }
    }

    /// One control can move several automation lanes per event. Only writes inside this call
    /// take the shared key, so another control used between events keeps its own history.
    public func withGesture<T>(key: String, _ body: () throws -> T) rethrows -> T {
        let previous = gestureOverride
        gestureOverride = key
        defer { gestureOverride = previous }
        return try body()
    }

    public struct Step: Equatable, Sendable {
        public let title: String
        public let before: Project
        public let after: Project
    }

    public init(project: Project = Project()) {
        self.project = project
    }

    /// Per take that is being recorded or on its way into the song: how many steps the history had
    /// then. Such a take is not in the song yet, so Undo would reach the good one before it, and the
    /// landing, an edit like any other, would empty Redo: that one would be gone for good.
    private var takeFloors: [MediaID: Int] = [:]

    /// Record: until this take has landed or was given up, Undo stops at what the song held before.
    /// Edits made since can be undone as ever.
    public func takeBegan(_ id: MediaID) {
        openCoalescingKey = nil
        takeFloors[id] = undoStack.count
    }

    /// The take is in the song, or given up. What it added is as safe from the landing of a take
    /// still on its way as everything before it.
    public func takeEnded(_ id: MediaID) {
        guard takeFloors.removeValue(forKey: id) != nil else { return }
        for other in takeFloors.keys { takeFloors[other] = undoStack.count }
    }

    public var canUndo: Bool { undoStack.count > (takeFloors.values.max() ?? 0) }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoTitle: String? { canUndo ? undoStack.last?.title : nil }
    public var redoTitle: String? { redoStack.last?.title }

    /// Performs one command as one undo step.
    ///
    /// - Parameter coalescingKey: give a continuous gesture (dragging a fader, a knob) the
    ///   same key on every call and call `endGesture()` when the finger lifts. The whole drag
    ///   then undoes in one step.
    public func perform(_ command: Command, coalescingKey: String? = nil) throws {
        try perform([command], title: CommandCatalog.spec(for: command.kind).title, coalescingKey: coalescingKey)
    }

    /// Performs several commands as ONE undo step, all or nothing. A command that throws
    /// leaves the project exactly as it was — no half-applied edit.
    public func perform(_ commands: [Command], title: String, coalescingKey: String? = nil) throws {
        guard !commands.isEmpty else { return }
        var draft = project
        for command in commands {
            try command.apply(to: &draft)
        }
        guard draft != project else { return }

        // Only edits that can take a plugin out look for one: a fader does not pay for it.
        if let beforePluginsLeave, commands.contains(where: \.canTakePluginOut) {
            let leaving = LeavingPlugins(from: project, to: draft)
            if !leaving.isEmpty {
                let song = project, gesture = gestureOverride
                gestureOverride = nil
                beforePluginsLeave(leaving)
                gestureOverride = gesture
                if project != song {
                    draft = project
                    for command in commands { try command.apply(to: &draft) }
                }
            }
        }

        let coalescingKey = gestureOverride ?? coalescingKey
        if let key = coalescingKey, key == openCoalescingKey, let last = undoStack.last {
            undoStack[undoStack.count - 1] = Step(title: last.title, before: last.before, after: draft)
        } else {
            undoStack.append(Step(title: title, before: project, after: draft))
            stepsMade += 1
            if undoStack.count > undoLimit {
                let dropped = undoStack.count - undoLimit
                undoStack.removeFirst(dropped)
                for (id, floor) in takeFloors { takeFloors[id] = Swift.max(0, floor - dropped) }
            }
        }
        openCoalescingKey = coalescingKey
        redoStack.removeAll()
        project = draft
    }

    /// Captures settings before saving or exporting without adding an undo step or clearing redo.
    /// A snapshot receives plugin settings only if its slot still has the same plugin and the
    /// same settings as the live project immediately before capture. Earlier explicit edits
    /// keep their own state. The live project receives either all commands or none.
    public func absorb(_ commands: [Command]) throws {
        guard !commands.isEmpty else { return }
        var draft = project
        for command in commands {
            try command.apply(to: &draft)
        }
        guard draft != project else { return }
        let song = project
        func absorbed(_ snapshot: Project) -> Project {
            var copy = snapshot
            for command in commands where Self.belongs(command, capturedIn: song, to: snapshot) {
                var attempt = copy
                guard (try? command.apply(to: &attempt)) != nil else { continue }
                copy = attempt
            }
            return copy
        }
        undoStack = undoStack.map { Step(title: $0.title, before: absorbed($0.before), after: absorbed($0.after)) }
        redoStack = redoStack.map { Step(title: $0.title, before: absorbed($0.before), after: absorbed($0.after)) }
        project = draft
    }

    /// A capture follows its plugin and pre-capture state across undo and redo snapshots.
    private static func belongs(_ command: Command, capturedIn song: Project, to snapshot: Project) -> Bool {
        switch command {
        case let .setPluginState(track, _):
            guard let now = song.trackIndex(track), let then = snapshot.trackIndex(track) else { return false }
            let current = song.tracks[now].instrument
            let previous = snapshot.tracks[then].instrument
            return current.plugin == previous.plugin && current.pluginState == previous.pluginState
        case let .setInsertState(track, id, _):
            guard let now = try? song.requireInsert(id, on: track),
                  let then = try? snapshot.requireInsert(id, on: track) else { return false }
            let current = song.tracks[now.0].inserts[now.1]
            let previous = snapshot.tracks[then.0].inserts[then.1]
            return current.plugin == previous.plugin && current.state == previous.state
        case let .setMasterInsertState(id, _):
            guard let now = song.masterInserts.first(where: { $0.id == id }),
                  let then = snapshot.masterInserts.first(where: { $0.id == id }) else { return false }
            return now.plugin == then.plugin && now.state == then.state
        default:
            return true
        }
    }

    /// Closes an open gesture, so the next perform starts a new undo step.
    public func endGesture() {
        openCoalescingKey = nil
    }

    public func undo() {
        guard canUndo, let step = undoStack.popLast() else { return }
        openCoalescingKey = nil
        project = step.before
        redoStack.append(step)
    }

    /// Undo for a button that names a change the song does not hold yet: `takeIn` hands it over, and
    /// that step is taken back. When nothing came of it (a knob turned and turned back, settings that
    /// cannot be read) nothing is undone: the step before was not what the button named, and it can be
    /// a take. False then. Without such a promise it is `undo` after `takeIn`.
    @discardableResult
    public func undo(promisingNewStep promised: Bool, takeIn: () -> Void) -> Bool {
        let before = stepsMade
        takeIn()
        guard !promised || stepsMade != before else { return false }
        undo()
        return true
    }

    public func redo() {
        guard let step = redoStack.popLast() else { return }
        openCoalescingKey = nil
        project = step.after
        undoStack.append(step)
    }

    /// Opens a different project. Undo history belongs to a document and does not carry over.
    public func open(_ project: Project) {
        openCoalescingKey = nil
        undoStack.removeAll()
        redoStack.removeAll()
        takeFloors.removeAll()
        documentGeneration += 1
        self.project = project
    }
}

private extension Command {
    var canTakePluginOut: Bool {
        switch self {
        case .removeTrack, .setInstrumentDevice, .setInstrumentPlugin, .removeInsert, .removeMasterInsert, .removeMedia: true
        default: false
        }
    }
}
