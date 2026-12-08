import Foundation
import OttoModels

/// Configuration for Tier-2 read-only background silent preparation.
public struct ProactiveSilentPrepConfig: Sendable, Equatable {
  /// Suggestions below this confidence score are not silently prepped.
  public var minimumConfidence: Double
  /// Maximum silent preps allowed per calendar day.
  public var maxDailyPreps: Int
  /// Maximum character length of a staged draft.
  public var maxDraftCharacters: Int
  /// Whether Low Power Mode pauses silent background prep.
  public var skipInLowPowerMode: Bool

  public init(
    minimumConfidence: Double = 0.65,
    maxDailyPreps: Int = 12,
    maxDraftCharacters: Int = HomeReviewStore.maximumDraftCharacters,
    skipInLowPowerMode: Bool = true
  ) {
    self.minimumConfidence = min(max(minimumConfidence, 0.0), 1.0)
    self.maxDailyPreps = max(maxDailyPreps, 0)
    self.maxDraftCharacters = max(maxDraftCharacters, 200)
    self.skipInLowPowerMode = skipInLowPowerMode
  }

  public static let `default` = ProactiveSilentPrepConfig()
}

/// Result of attempting Tier-2 silent prep on a proactive suggestion.
public enum ProactiveSilentPrepOutcome: Sendable, Equatable {
  case staged(reviewID: UUID, draft: String)
  case skippedLowConfidence(Double)
  case skippedPowerState
  case skippedDailyBudgetReached
  case skippedDuplicate
  case suppressedNoUpdate
  case failed(String)
}

/// Tier-2 read-only background prep service:
/// - Evaluates high-confidence suggestions (`confidence >= 0.65`)
/// - Respects `ProactivePowerState` (skips under critical/serious thermal or Low Power Mode)
/// - Enforces a daily budget cap (persisted across restarts)
/// - Honors `[[no-update]]` suppression so empty/unchanged drafts never spam Home
/// - Stages ready-to-approve drafts into `HomeReviewStore`
public actor ProactiveSilentPrepService {
  public static let noUpdateToken = "[[no-update]]"
  public static let dedupeWindow: TimeInterval = 24 * 60 * 60

  public typealias DraftGenerator =
    @Sendable (ProactiveSuggestion, [ProactiveSignal]) async throws -> String
  public typealias ReviewStager = @Sendable (HomeReview) async throws -> HomeReview

  private struct Ledger: Codable {
    var schemaVersion = 1
    var preppedSuggestionIDs: [UUID: Date] = [:]
    var preppedFingerprints: [String: Date] = [:]
    var runs: [Date] = []
  }

  public private(set) var config: ProactiveSilentPrepConfig
  private var ledger = Ledger()
  private let fileURL: URL?
  private var draftGenerator: DraftGenerator
  private var reviewStager: ReviewStager?

  public init(
    workspacePath: String? = nil,
    config: ProactiveSilentPrepConfig = .default,
    draftGenerator: DraftGenerator? = nil,
    reviewStager: ReviewStager? = nil
  ) {
    self.config = config
    self.fileURL = workspacePath.map {
      URL(fileURLWithPath: $0).appending(path: ".otto/proactive/silent-prep-ledger.json")
    }
    self.draftGenerator = draftGenerator ?? Self.defaultReadOnlyDraft
    self.reviewStager = reviewStager
    if let fileURL,
      let saved = WorkspaceJSONFile.loadRecovering(
        Ledger.self, from: fileURL, fileManager: .default)
    {
      ledger = saved
    }
  }

  public func updateConfig(_ newConfig: ProactiveSilentPrepConfig) {
    config = newConfig
  }

  public func setDraftGenerator(_ generator: @escaping DraftGenerator) {
    draftGenerator = generator
  }

  public func setReviewStager(_ stager: ReviewStager?) {
    reviewStager = stager
  }

  public func prepsToday(at now: Date = .now, calendar: Calendar = .current) -> Int {
    ledger.runs.filter { calendar.isDate($0, inSameDayAs: now) }.count
  }

  /// True when a generator returned `[[no-update]]` (or blank output) indicating nothing to stage.
  public static func containsNoUpdateSuppression(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return true }
    return trimmed.range(of: noUpdateToken, options: [.caseInsensitive]) != nil
  }

  /// Evaluates eligibility and stages a ready-to-approve draft into `HomeReviewStore` if warranted.
  @discardableResult
  public func prepareIfEligible(
    suggestion: ProactiveSuggestion,
    signals: [ProactiveSignal] = [],
    powerState: ProactivePowerState = .current(),
    now: Date = .now,
    calendar: Calendar = .current
  ) async -> ProactiveSilentPrepOutcome {
    if powerState.skipsBackgroundTicks
      || powerState.thermalState == .serious
      || (config.skipInLowPowerMode && powerState.lowPowerMode)
    {
      return .skippedPowerState
    }

    let confidence = suggestion.confidenceScore ?? 0.0
    guard confidence >= config.minimumConfidence else {
      return .skippedLowConfidence(confidence)
    }

    prune(now: now)
    if ledger.preppedSuggestionIDs[suggestion.id] != nil {
      return .skippedDuplicate
    }
    if let fp = suggestion.signalFingerprint, ledger.preppedFingerprints[fp] != nil {
      return .skippedDuplicate
    }

    guard prepsToday(at: now, calendar: calendar) < config.maxDailyPreps else {
      return .skippedDailyBudgetReached
    }

    let rawDraft: String
    do {
      rawDraft = try await draftGenerator(suggestion, signals)
    } catch {
      return .failed(error.localizedDescription)
    }

    if Self.containsNoUpdateSuppression(rawDraft) {
      markProcessed(suggestion: suggestion, now: now, countAgainstBudget: false)
      return .suppressedNoUpdate
    }

    let cleanedDraft = String(
      rawDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(config.maxDraftCharacters))
    let title = ProactiveSanitizer.clean(suggestion.title, limit: 120)
    let requester = "Otto · \(ProactiveSanitizer.clean(suggestion.source, limit: 60))"
    let review = HomeReview(
      title: title,
      requester: requester,
      draft: cleanedDraft,
      afterApproval: nil,
      createdAt: now,
      updatedAt: now
    )

    guard let reviewStager else {
      markProcessed(suggestion: suggestion, now: now, countAgainstBudget: true)
      return .staged(reviewID: review.id, draft: review.draft)
    }

    do {
      let staged = try await reviewStager(review)
      markProcessed(suggestion: suggestion, now: now, countAgainstBudget: true)
      return .staged(reviewID: staged.id, draft: staged.draft)
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  /// Deterministic, strictly read-only fallback draft builder used when no custom LLM synthesizer
  /// is attached. Produces a concise, actionable brief ready for HomeReview approval.
  public static let defaultReadOnlyDraft: DraftGenerator = { suggestion, signals in
    var lines: [String] = []
    lines.append("**\(ProactiveSanitizer.clean(suggestion.title, limit: 140))**")
    if !suggestion.reason.isEmpty {
      lines.append("")
      lines.append(ProactiveSanitizer.redact(suggestion.reason))
    }
    if !suggestion.evidence.isEmpty {
      lines.append("")
      lines.append("Evidence:")
      for item in suggestion.evidence.prefix(5) {
        lines.append("- \(item)")
      }
    } else if !signals.isEmpty {
      lines.append("")
      lines.append("Signals:")
      for signal in signals.prefix(5) {
        lines.append("- \(ProactiveSanitizer.clean(signal.title, limit: 120))")
      }
    }
    if case .runPrompt(_, let prompt) = suggestion.proposedAction, !prompt.isEmpty {
      lines.append("")
      lines.append("Suggested next step:")
      lines.append(ProactiveSanitizer.redact(String(prompt.prefix(600))))
    }
    return lines.joined(separator: "\n")
  }

  // MARK: - Ledger

  private func markProcessed(
    suggestion: ProactiveSuggestion, now: Date, countAgainstBudget: Bool
  ) {
    ledger.preppedSuggestionIDs[suggestion.id] = now
    if let fp = suggestion.signalFingerprint {
      ledger.preppedFingerprints[fp] = now
    }
    if countAgainstBudget {
      ledger.runs.append(now)
    }
    save()
  }

  private func prune(now: Date) {
    ledger.preppedSuggestionIDs = ledger.preppedSuggestionIDs.filter {
      now.timeIntervalSince($0.value) < Self.dedupeWindow
    }
    ledger.preppedFingerprints = ledger.preppedFingerprints.filter {
      now.timeIntervalSince($0.value) < Self.dedupeWindow
    }
    ledger.runs.removeAll { now.timeIntervalSince($0) > 2 * 24 * 60 * 60 }
  }

  private func save() {
    guard let fileURL else { return }
    try? WorkspaceJSONFile.saveKeepingBackup(ledger, to: fileURL, fileManager: .default)
  }
}
