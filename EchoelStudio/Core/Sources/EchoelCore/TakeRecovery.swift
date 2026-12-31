import Foundation

/// Takes that reached the song's `Media/` folder and never the song: the app ended between the
/// take's last block and the save that would have named it (a crash, the battery, the system).
/// A take is written as `Media/<its id>.caf` before it is committed, so such a file is found by
/// its name and its age — newer than the document, since every write that names a take or lets
/// one go (an Undo of "Record Take") comes after the take's file. Older files the song does not
/// name were let go on purpose and stay where they are; files of any other shape are not takes.
public enum TakeRecovery {
    /// Recording only adds a track when its original destination disappeared.
    /// Keep the command pattern in the tested core, in recording order.
    public static func replacementTrackNames(in commands: [Command]) -> [String] {
        commands.compactMap { command -> String? in
            guard case let .addTrack(_, name, _, _, _) = command else { return nil }
            return name
        }
    }

    /// A file in the song's media folder: its name and when it was last written.
    public struct FolderFile: Equatable, Sendable {
        public let name: String
        public let modified: Date

        public init(name: String, modified: Date) {
            self.name = name
            self.modified = modified
        }
    }

    /// A take the song does not name, with the length its header states.
    public struct Take: Equatable, Sendable {
        public let id: MediaID
        public let path: String
        public let frameCount: Int
        public let sampleRate: Double

        public init(id: MediaID, path: String, frameCount: Int, sampleRate: Double) {
            self.id = id
            self.path = path
            self.frameCount = frameCount
            self.sampleRate = sampleRate
        }
    }

    /// The name of the track the recovered takes go on, and of each take on it.
    public static let trackName = "Recovered Takes"
    public static let takeName = "Recovered Take"

    /// The paths of `files` that look like takes the song lost, oldest first: `<UUID>.caf`, an id
    /// and a path the song does not hold, written after the document was (`documentModified`;
    /// nil when there is no document date, which counts every such file).
    public static func orphans(in project: Project, files: [FolderFile], documentModified: Date?) -> [(id: MediaID, path: String)] {
        let ids = Set(project.media.map(\.id))
        let paths = Set(project.media.map(\.path))
        return files
            .compactMap { file -> (id: MediaID, path: String, modified: Date)? in
                guard file.name.hasSuffix(".caf") else { return nil }
                guard let uuid = UUID(uuidString: String(file.name.dropLast(4))) else { return nil }
                let id = MediaID(uuid)
                let path = "\(MediaFile.directory)/\(file.name)"
                guard !ids.contains(id), !paths.contains(path) else { return nil }
                if let documentModified, file.modified <= documentModified { return nil }
                return (id, path, file.modified)
            }
            .sorted { $0.modified != $1.modified ? $0.modified < $1.modified : $0.path < $1.path }
            .map { (id: $0.id, path: $0.path) }
    }

    /// Takes found in the folder and not yet back on the song. Reading them takes a moment, and one
    /// recorded meanwhile lands first: they wait for it, and every save until then keeps their files
    /// newer than the document. Otherwise that save would make them look let go on purpose.
    public struct Found: Equatable, Sendable {
        /// The files the song still has to be told about, in its folder.
        public private(set) var paths: [String] = []
        private var read: [Take] = []

        public init() {}
        public init(_ paths: [String]) { self.paths = paths }

        /// The scan is over: a file no take could be read from is not waited for.
        public mutating func finished(_ takes: [Take]) {
            read = takes.filter { paths.contains($0.path) }
            paths = read.map(\.path)
        }

        /// The takes that can go on the song now; none while another is on its way there.
        public func ready(whileOthersLand landing: Bool) -> [Take] { landing ? [] : read }

        /// They are on the song, so what happens to them from here on is the musician's choice.
        public mutating func restored() { self = Found() }
    }

    /// The commands that put `takes` back into the song: one new audio track named `trackName`
    /// ("Recovered Takes 2" while another track carries that name), each take as a media file and
    /// a region on it, back to back from the song's start. Takes without a usable length are left
    /// out; nil when none is left. Performed as one step, one Undo takes them all back.
    public static func commands(for project: Project, takes: [Take], track: TrackID = TrackID()) -> [Command]? {
        // A background scan may finish after another import. Recheck both
        // identities against the live song before making the single undo group.
        let existing = Set(project.media.map(\.id))
        var paths = Set(project.media.map(\.path))
        var ids = existing
        var usable: [MediaFile] = []
        for take in takes {
            var file = MediaFile(id: take.id, name: takeName, path: take.path,
                                 frameCount: take.frameCount, sampleRate: take.sampleRate)
            guard file.hasUsableFormat, MediaFile.isSafePath(file.path),
                  !existing.contains(file.id), paths.insert(file.path).inserted else { continue }
            // On case-sensitive storage two distinct filenames may encode the
            // same UUID. Keep both paths intact and give the second its own ID.
            while !ids.insert(file.id).inserted { file.id = MediaID() }
            usable.append(file)
        }
        guard !usable.isEmpty else { return nil }
        let starts = recoveryStarts(for: usable, map: project.tempoMap)
        var commands: [Command] = [.addTrack(id: track, name: project.uniqueTrackName(trackName), kind: .audio, index: nil)]
        for (number, take) in usable.enumerated() {
            var file = take
            if usable.count > 1 { file.name = "\(takeName) \(number + 1)" }
            commands.append(.addMedia(file))
            commands.append(.placeAudio(track: track, id: RegionID(), media: file.id, start: starts[number]))
        }
        return commands
    }

    /// Use the previous region's actual start on its source clock. Rounding the accumulated
    /// duration down can put the next take on top of the last samples of its predecessor.
    private static func recoveryStarts(for files: [MediaFile], map: TempoMap) -> [Tick] {
        var starts: [Tick] = [0]
        var start: Tick = 0
        for file in files.dropLast() {
            let time = TimeConversion(tempoMap: map, sampleRate: file.sampleRate)
            let end = time.sample(at: start) + Int64(file.frameCount)
            let seconds = time.seconds(at: start) + file.duration
            // Both the inverse tempo map and the renderer round down. At a grid line
            // they can round independently, so check the candidate in both clocks.
            start = map.tick(atSeconds: seconds)
            while start <= MusicalTime.maximumTick &&
                    (time.seconds(at: start).nextUp < seconds || time.sample(at: start) < end) {
                start += 1
            }
            guard start <= MusicalTime.maximumTick else {
                // If rounding up would push the batch past the song limit, keep the old
                // placement for the entire batch. Never discard a file to make space.
                var seconds = 0.0
                return files.map { take in
                    defer { seconds += take.duration }
                    return map.tick(atSeconds: seconds)
                }
            }
            starts.append(start)
        }
        return starts
    }
}
