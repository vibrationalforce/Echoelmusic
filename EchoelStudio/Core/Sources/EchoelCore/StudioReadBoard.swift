import Foundation

/// Up to three public sources side by side. Each channel has its own address, its own choice, its
/// own run and its own result, so stopping, resetting or failing one never touches another.
/// State only: the app owns the tasks and the network, and nothing here starts a request.
public struct StudioReadBoard: Sendable {
    public static let count = 3
    /// The second round shows whether a playlist moves on.
    public static let maximumRounds = 2

    public enum Phase: Equatable, Sendable {
        /// Nothing was requested since the address was entered.
        case idle
        case reading(round: Int)
        /// The first round is in; the second one is still to come.
        case pausing
        /// Ended by the musician. Rounds already finished stay.
        case stopped
        case finished
    }

    /// Why a channel cannot be chosen.
    public enum Refusal: Equatable, Sendable {
        case empty
        case tooLong
        case notPublic
        case sameAs(channel: Int)
    }

    /// The right to report into one run of one channel. A reset, a stop, a new address or a newer
    /// run ends it, and a late answer is then ignored.
    public struct Ticket: Equatable, Sendable {
        public let channel: Int
        public let source: StudioReadSource
        public let rounds: Int
        fileprivate let run: UUID
    }

    public struct Channel: Sendable {
        public fileprivate(set) var address = ""
        public fileprivate(set) var isChosen = false
        public fileprivate(set) var phase = Phase.idle
        public fileprivate(set) var samples: [StudioProbe] = []
        fileprivate var run: UUID?

        public var isRunning: Bool { run != nil }
        public var isBlank: Bool { address.isEmpty && samples.isEmpty && run == nil }
        public var latest: StudioProbe? { samples.last }
        /// The round the latest one is compared with.
        public var base: StudioProbe? { samples.count > 1 ? samples.first : nil }
    }

    public private(set) var channels = [Channel](repeating: Channel(), count: count)

    public init() {}

    // MARK: - Addresses and choice

    /// A new address ends the channel's run, drops its result and takes back its choice: what was
    /// agreed to was the old address.
    public mutating func setAddress(_ text: String, channel: Int) {
        guard channels.indices.contains(channel) else { return }
        let draft = StudioReadSource.draft(text)
        guard draft != channels[channel].address else { return }
        channels[channel] = Channel()
        channels[channel].address = draft
    }

    public func refusal(_ channel: Int) -> Refusal? {
        guard channels.indices.contains(channel) else { return .empty }
        let text = channels[channel].address
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        if text == StudioReadSource.tooLong { return .tooLong }
        guard let source = StudioReadSource(text) else { return .notPublic }
        // One address is read once: it belongs to the channel that reads or has read it, else to the first.
        let same = channels.indices.filter { StudioReadSource(channels[$0].address) == source }
        let owner = same.first { channels[$0].isRunning || !channels[$0].samples.isEmpty } ?? same.first ?? channel
        return owner == channel ? nil : .sameAs(channel: owner)
    }

    public func source(_ channel: Int) -> StudioReadSource? {
        refusal(channel) == nil ? StudioReadSource(channels[channel].address) : nil
    }

    public mutating func setChosen(_ chosen: Bool, channel: Int) {
        guard channels.indices.contains(channel), !channels[channel].isRunning else { return }
        channels[channel].isChosen = chosen && refusal(channel) == nil
    }

    /// The chosen channels that could start now: readable and not already running.
    public var ready: [Int] {
        channels.indices.filter { channels[$0].isChosen && !channels[$0].isRunning && refusal($0) == nil }
    }

    public var running: [Int] { channels.indices.filter { channels[$0].isRunning } }
    public var isBlank: Bool { channels.allSatisfy(\.isBlank) }

    // MARK: - Runs

    /// Begins one channel. Its earlier result goes; the others keep theirs.
    public mutating func begin(_ channel: Int, rounds: Int) -> Ticket? {
        guard (1...Self.maximumRounds).contains(rounds), let source = source(channel),
              channels[channel].isChosen, !channels[channel].isRunning else { return nil }
        let run = UUID()
        channels[channel].run = run
        channels[channel].samples = []
        channels[channel].phase = .reading(round: 1)
        return Ticket(channel: channel, source: source, rounds: rounds, run: run)
    }

    public func holds(_ ticket: Ticket) -> Bool {
        channels.indices.contains(ticket.channel) && channels[ticket.channel].run == ticket.run
    }

    /// The pause is over and the second round starts.
    public mutating func resume(_ ticket: Ticket) -> Bool {
        guard holds(ticket), channels[ticket.channel].phase == .pausing else { return false }
        channels[ticket.channel].phase = .reading(round: channels[ticket.channel].samples.count + 1)
        return true
    }

    /// Takes one finished round. False when the run is over or the answer is for another address.
    public mutating func record(_ sample: StudioProbe, for ticket: Ticket) -> Bool {
        guard holds(ticket), sample.source == ticket.source,
              case .reading = channels[ticket.channel].phase else { return false }
        channels[ticket.channel].samples.append(sample)
        if channels[ticket.channel].samples.count < ticket.rounds {
            channels[ticket.channel].phase = .pausing
        } else {
            channels[ticket.channel].phase = .finished
            channels[ticket.channel].run = nil
        }
        return true
    }

    /// Ends one run. A round that had finished stays, an open one is dropped.
    public mutating func stop(_ channel: Int) {
        guard channels.indices.contains(channel), channels[channel].isRunning else { return }
        channels[channel].run = nil
        channels[channel].phase = .stopped
    }

    /// A run that ended without an answer, under its own ticket only.
    public mutating func abandon(_ ticket: Ticket) {
        if holds(ticket) { stop(ticket.channel) }
    }

    public mutating func reset(_ channel: Int) {
        guard channels.indices.contains(channel) else { return }
        channels[channel] = Channel()
    }

    // MARK: - Results

    /// One sentence for the screen and VoiceOver. An answered request alone says nothing about a
    /// playlist moving on, and a stopped channel is named as stopped.
    public var summary: String {
        let read = channels.filter { !$0.samples.isEmpty }
        let halted = channels.filter { $0.phase == .stopped }.count
        guard !read.isEmpty else { return halted > 0 ? "Gestoppt. Keine Ergebnisse." : "Noch nichts gelesen." }
        var parts = [read.count == 1 ? "1 Quelle gelesen" : "\(read.count) Quellen gelesen"]
        let lists = read.filter { channel in channel.samples.contains { $0.playlist != nil } }
        let compared = lists.filter { $0.samples.count == Self.maximumRounds }
        if !compared.isEmpty {
            let moving = compared.filter { $0.latest?.state(since: $0.base) == .progressing }.count
            parts.append("HLS-Fortschritt bei \(moving) von \(compared.count)")
        }
        if lists.count > compared.count { parts.append("\(lists.count - compared.count) HLS ohne Vergleich") }
        let errors = read.flatMap(\.samples).filter { $0.problem != nil }.count
        parts.append(errors == 1 ? "1 Abruffehler" : "\(errors) Abruffehler")
        if halted > 0 { parts.append("\(halted) gestoppt") }
        return parts.joined(separator: " · ")
    }

    /// Every channel's rounds under its own number, for the receipt.
    public var samples: [[StudioProbe]] { channels.map(\.samples) }
}
