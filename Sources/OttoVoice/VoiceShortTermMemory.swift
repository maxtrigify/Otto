import Foundation

/// Keeps a rolling window of recent voice turns so the assistant remembers multi-step instructions
/// within a conversation (even when an earlier step produced no tool call) and across brief
/// voice off/on pauses.
public enum VoiceShortTermMemory {
  /// Default rolling retention window across voice off/on toggles (45 minutes).
  public static let defaultWindow: TimeInterval = 45 * 60
  public static let defaultMaxTurns = 20
  public static let defaultMaxCharacters = 4_000

  public struct Turn: Sendable, Equatable {
    public var role: VoiceConversationRole
    public var text: String

    public init(role: VoiceConversationRole, text: String) {
      self.role = role
      self.text = text
    }
  }

  /// Filters conversation records to non-empty user and assistant turns within `window`.
  public static func recentTurns(
    from records: [VoiceConversationRecord],
    now: Date = .now,
    window: TimeInterval = defaultWindow,
    maxTurns: Int = defaultMaxTurns
  ) -> [Turn] {
    guard window > 0, maxTurns > 0 else { return [] }
    let kept = records.compactMap { record -> Turn? in
      guard record.role == .user || record.role == .assistant else { return nil }
      let age = now.timeIntervalSince(record.timestamp)
      guard age <= window, age >= -60 else { return nil }
      let trimmed = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      return Turn(role: record.role, text: trimmed)
    }
    return Array(kept.suffix(maxTurns))
  }

  /// Renders recent turns into a system-prompt continuity block, keeping the newest turns when
  /// bounded by `maxCharacters`.
  public static func promptBlock(
    from records: [VoiceConversationRecord],
    now: Date = .now,
    window: TimeInterval = defaultWindow,
    maxTurns: Int = defaultMaxTurns,
    maxCharacters: Int = defaultMaxCharacters
  ) -> String? {
    let turns = recentTurns(from: records, now: now, window: window, maxTurns: maxTurns)
    return format(
      turns: turns,
      header:
        "Recent voice conversation (for continuity across a brief pause; do not read aloud unless asked):",
      maxCharacters: maxCharacters
    )
  }

  /// Appends recent voice continuity context to base instructions when recent turns exist.
  public static func appending(
    to instructions: String,
    records: [VoiceConversationRecord],
    now: Date = .now,
    window: TimeInterval = defaultWindow,
    maxTurns: Int = defaultMaxTurns,
    maxCharacters: Int = defaultMaxCharacters
  ) -> String {
    guard
      let block = promptBlock(
        from: records,
        now: now,
        window: window,
        maxTurns: maxTurns,
        maxCharacters: maxCharacters
      )
    else { return instructions }
    return instructions + "\n\n" + block
  }

  /// Formats earlier spoken turns from the current conversation that have not yet reached the
  /// worker brain (for example, a first step the voice model answered without delegating).
  public static func conversationPrefix(
    from turns: [Turn],
    maxCharacters: Int = 2_400
  ) -> String? {
    format(
      turns: turns,
      header:
        "Earlier in this voice conversation (before this request; use for continuity):",
      maxCharacters: maxCharacters
    )
  }

  private static func format(
    turns: [Turn],
    header: String,
    maxCharacters: Int
  ) -> String? {
    guard !turns.isEmpty, maxCharacters > 0 else { return nil }
    let lines = turns.map { turn in
      let speaker = turn.role == .user ? "User" : "Otto"
      let compact = turn.text
        .replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
      return "\(speaker): \(compact)"
    }
    // Keep the newest turns first when trimming to fit the character budget.
    var selected: [String] = []
    var total = header.count
    for line in lines.reversed() {
      let addition = 1 + line.count
      if !selected.isEmpty, total + addition > maxCharacters { break }
      if selected.isEmpty, total + addition > maxCharacters {
        let allowed = max(20, maxCharacters - header.count - 4)
        selected.append(String(line.prefix(allowed)) + " …")
        break
      }
      selected.append(line)
      total += addition
    }
    guard !selected.isEmpty else { return nil }
    return ([header] + selected.reversed()).joined(separator: "\n")
  }
}
