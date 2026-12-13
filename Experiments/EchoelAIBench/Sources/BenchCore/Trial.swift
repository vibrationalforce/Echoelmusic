import Foundation

public enum Fixture {
  public static let model = "mlx-community/Qwen2.5-0.5B-Instruct-4bit"
  public static let revision = "a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3"
  public static let limit = 96
  public static let prompt = """
    An audio editor accepts a JSON object with an actions array. Each action has a command \
    and an arguments object with string values. Return just one action to mute the selected \
    track. Use track.setMute with track set to selected and muted set to true.
    """

  // Score the one synthetic task, never execute a command. An extra field is a miss.
  public static func matches(_ text: String) -> Bool {
    guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      Set(object.keys) == ["actions"], let actions = object["actions"] as? [[String: Any]],
      actions.count == 1, let action = actions.first,
      Set(action.keys) == ["command", "arguments"]
    else { return false }
    return action["command"] as? String == "track.setMute"
      && action["arguments"] as? [String: String] == ["track": "selected", "muted": "true"]
  }
}

public struct Sample: Sendable, Codable {
  public var firstTextMs: Double?
  public var firstTokenMs: Double?
  public var lastTokenMs: Double?
  public var generatedTokens: Int?
  public var elapsedMs: Double
  public var result: String

  public init(
    firstTextMs: Double? = nil, firstTokenMs: Double? = nil, lastTokenMs: Double? = nil,
    generatedTokens: Int? = nil,
    elapsedMs: Double, result: String
  ) {
    self.firstTextMs = firstTextMs
    self.firstTokenMs = firstTokenMs
    self.lastTokenMs = lastTokenMs
    self.generatedTokens = generatedTokens
    self.elapsedMs = elapsedMs
    self.result = result
  }

  /// The first token is already present at the start of this interval.
  public var decodeTokensPerSecond: Double? {
    guard let count = generatedTokens, count > 1, let first = firstTokenMs,
      let last = lastTokenMs, last > first
    else { return nil }
    return Double(count - 1) * 1_000 / (last - first)
  }
}

public func milliseconds(since start: ContinuousClock.Instant) -> Double {
  let parts = start.duration(to: .now).components
  return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
}
