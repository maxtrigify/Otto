import Foundation
import OttoModels
import Testing

@testable import OttoServices

// MARK: - Test helpers

private actor FakeCalendarReader: ProactiveConnectorReader {
  var items: [ProactiveConnectorItem]
  private(set) var calls: [(connectorID: String, tool: String, arguments: [String: String])] = []

  init(items: [ProactiveConnectorItem] = []) {
    self.items = items
  }

  func connectors() async -> [ProactiveConnectorDescriptor] { [] }

  func read(connectorID: String, tool: String, arguments: [String: String]) async throws
    -> [ProactiveConnectorItem]
  {
    calls.append((connectorID, tool, arguments))
    return items
  }
}

private actor EventRecorder {
  private(set) var events: [AmbientProactiveEvent] = []
  func record(_ event: AmbientProactiveEvent) {
    events.append(event)
  }
}

private actor ReviewRecorder {
  private(set) var staged: [HomeReview] = []
  func stage(_ review: HomeReview) -> HomeReview {
    staged.append(review)
    return review
  }
}

private actor Counter {
  private(set) var value = 0
  func increment() { value += 1 }
}

private actor BriefRecorder {
  private(set) var payloads: [ProactiveSurfacePayload] = []
  func record(_ payload: ProactiveSurfacePayload) {
    payloads.append(payload)
  }
}

private final class NotificationRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var entries: [(name: Notification.Name, payload: ProactiveSurfacePayload)] = []

  func record(name: Notification.Name, payload: ProactiveSurfacePayload) {
    lock.withLock {
      entries.append((name, payload))
    }
  }

  var all: [(name: Notification.Name, payload: ProactiveSurfacePayload)] {
    lock.withLock { entries }
  }
}

private let utcCalendar: Calendar = {
  var cal = Calendar(identifier: .gregorian)
  cal.timeZone = TimeZone(identifier: "UTC")!
  return cal
}()

private func utcDate(year: Int = 2026, month: Int = 12, day: Int = 8, hour: Int, minute: Int = 0)
  -> Date
{
  utcCalendar.date(
    from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func isoString(_ date: Date) -> String {
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime]
  return formatter.string(from: date)
}

private func makeSuggestion(
  id: UUID = UUID(),
  title: String = "Prepare meeting brief",
  reason: String = "Design Review starts in 12m.",
  source: String = "Google Calendar",
  watcherKind: ProactiveWatcherKind? = .calendarUpcoming,
  fingerprint: String? = nil,
  urgency: ProactiveUrgency = .normal,
  confidence: Double? = 0.85,
  action: ProactiveAction = .runPrompt(agent: "Chief", prompt: "Draft a short brief."),
  createdAt: Date = utcDate(hour: 10)
) -> ProactiveSuggestion {
  ProactiveSuggestion(
    id: id,
    title: title,
    reason: reason,
    source: source,
    watcherKind: watcherKind,
    signalFingerprint: fingerprint ?? "fp:\(id.uuidString)",
    urgency: urgency,
    proposedAction: action,
    createdAt: createdAt,
    confidenceScore: confidence
  )
}

// MARK: - 1. CalendarUpcomingChecker

@Suite("CalendarUpcomingChecker")
struct CalendarUpcomingCheckerTests {
  private func makeWatcher(connectorID: String = "gcal:primary") -> ProactiveWatcher {
    ProactiveWatcher(
      name: "Work Calendar",
      kind: .calendarUpcoming,
      config: ProactiveWatcherConfig(connectorID: connectorID),
      sourceConnector: "Google Calendar"
    )
  }

  @Test("Raises upcoming signal at T-15m and escalates urgency within T-5m")
  func upcomingMeetings() async throws {
    let now = utcDate(hour: 10, minute: 0)
    let t15Item = ProactiveConnectorItem(
      id: "evt-t15",
      title: "Design Review",
      url: "https://calendar.google.com/event/t15",
      markers: [
        "start=\(isoString(now.addingTimeInterval(15 * 60)))",
        "end=\(isoString(now.addingTimeInterval(45 * 60)))",
      ]
    )
    let t4Item = ProactiveConnectorItem(
      id: "evt-t4",
      title: "Incident Sync",
      url: "javascript:alert(1)",
      markers: [
        "start=\(isoString(now.addingTimeInterval(4 * 60)))",
        "end=\(isoString(now.addingTimeInterval(34 * 60)))",
      ]
    )
    let reader = FakeCalendarReader(items: [t15Item, t4Item])
    let checker = CalendarUpcomingChecker(reader: reader)

    let result = try await checker.check(makeWatcher(), now: now)

    #expect(result.signals.count == 2)

    let first = try #require(result.signals.first { $0.metadata["eventID"] == "evt-t15" })
    #expect(first.kind == .calendarUpcoming)
    #expect(first.title == "Design Review starts in 15m")
    #expect(first.urgency == .normal)
    #expect(first.fingerprint == "calendar:gcal:primary:upcoming:evt-t15")
    #expect(first.metadata["phase"] == "upcoming")
    #expect(first.metadata["minutesUntilStart"] == "15")
    #expect(first.url == "https://calendar.google.com/event/t15")
    #expect(first.confidenceScore == 0.85)

    let urgent = try #require(result.signals.first { $0.metadata["eventID"] == "evt-t4" })
    #expect(urgent.title == "Incident Sync starts in 4m")
    #expect(urgent.urgency == .urgent)
    #expect(urgent.url == nil)
  }

  @Test("Raises post-meeting follow-up signal at T+5m after end")
  func postMeetingFollowUp() async throws {
    let now = utcDate(hour: 11, minute: 5)
    let endedItem = ProactiveConnectorItem(
      id: "evt-retro",
      title: "Sprint Retro",
      detail:
        "Starts \(isoString(now.addingTimeInterval(-35 * 60))), Ends \(isoString(now.addingTimeInterval(-5 * 60)))"
    )
    let reader = FakeCalendarReader(items: [endedItem])
    let checker = CalendarUpcomingChecker(reader: reader)

    let result = try await checker.check(makeWatcher(), now: now)

    #expect(result.signals.count == 1)
    let signal = try #require(result.signals.first)
    #expect(signal.title == "Sprint Retro just ended")
    #expect(signal.urgency == .normal)
    #expect(signal.fingerprint == "calendar:gcal:primary:ended:evt-retro")
    #expect(signal.metadata["phase"] == "ended")
    #expect(signal.metadata["minutesSinceEnd"] == "5")
    #expect(signal.confidenceScore == 0.78)
  }

  @Test("Ignores far-future and long-ended calendar events")
  func ignoresFarFutureAndOldEvents() async throws {
    let now = utcDate(hour: 10, minute: 0)
    let farFuture = ProactiveConnectorItem(
      id: "evt-future",
      title: "Quarterly Planning",
      markers: [
        "start=\(isoString(now.addingTimeInterval(3 * 3600)))",
        "end=\(isoString(now.addingTimeInterval(4 * 3600)))",
      ]
    )
    let longEnded = ProactiveConnectorItem(
      id: "evt-old",
      title: "Morning Standup",
      markers: [
        "start=\(isoString(now.addingTimeInterval(-2 * 3600)))",
        "end=\(isoString(now.addingTimeInterval(-90 * 60)))",
      ]
    )
    let reader = FakeCalendarReader(items: [farFuture, longEnded])
    let checker = CalendarUpcomingChecker(reader: reader)

    let result = try await checker.check(makeWatcher(), now: now)

    #expect(result.signals.isEmpty)
  }
}

// MARK: - 2. AmbientEventBus

@Suite("AmbientEventBus")
struct AmbientEventBusTests {
  @Test("emit delivers AmbientProactiveEvent values in order and records history")
  func emitDeliversToSubscriber() async {
    let recorder = EventRecorder()
    let bus = AmbientEventBus(onEvent: { event in
      await recorder.record(event)
    })

    let nodeID = UUID()
    let projectID = UUID()
    let expected: [AmbientProactiveEvent] = [
      .webhookReceived(slug: "github-push", summary: "3 commits pushed", payloadDigest: "abc123"),
      .messagingActivity(
        channel: "#eng", source: "Slack", summary: "Deploy blocked", author: "Alice"),
      .calendarBoundary(
        connectorID: "gcal:primary", eventID: "evt-1", title: "1:1", isStartingSoon: true),
      .agentRunCompleted(
        nodeID: nodeID, agentName: "Builder", summary: "Tests passed", projectID: projectID),
      .custom(
        source: "CI", title: "Main red", summary: "Build #42 failed", urgency: .urgent,
        fingerprint: "ci:42", projectID: projectID),
    ]

    for event in expected {
      await bus.emit(event)
    }

    let delivered = await recorder.events
    let count = await bus.emittedCount
    let recent = await bus.recentEvents

    #expect(delivered == expected)
    #expect(count == expected.count)
    #expect(recent == expected)
  }

  @Test("setHandler swaps the active subscriber for subsequent emissions")
  func setHandlerReplacesSubscriber() async {
    let first = EventRecorder()
    let second = EventRecorder()
    let bus = AmbientEventBus(onEvent: { await first.record($0) })

    let e1 = AmbientProactiveEvent.webhookReceived(slug: "first", summary: "one")
    let e2 = AmbientProactiveEvent.webhookReceived(slug: "second", summary: "two")

    await bus.emit(e1)
    await bus.setHandler { await second.record($0) }
    await bus.emit(e2)

    #expect(await first.events == [e1])
    #expect(await second.events == [e2])
  }
}

// MARK: - 3. ProactiveSilentPrepService

@Suite("ProactiveSilentPrepService")
struct ProactiveSilentPrepServiceTests {
  @Test("Skips suggestions with confidence below 0.65 (including nil)")
  func skipsLowConfidence() async {
    let generatorCalls = Counter()
    let recorder = ReviewRecorder()
    let service = ProactiveSilentPrepService(
      config: ProactiveSilentPrepConfig(minimumConfidence: 0.65, maxDailyPreps: 5),
      draftGenerator: { _, _ in
        await generatorCalls.increment()
        return "Should not run"
      },
      reviewStager: { review in
        await recorder.stage(review)
      }
    )

    let low = makeSuggestion(confidence: 0.64)
    let missing = makeSuggestion(confidence: nil)

    let lowOutcome = await service.prepareIfEligible(
      suggestion: low, powerState: .nominal, now: utcDate(hour: 10), calendar: utcCalendar)
    let nilOutcome = await service.prepareIfEligible(
      suggestion: missing, powerState: .nominal, now: utcDate(hour: 10), calendar: utcCalendar)

    #expect(lowOutcome == .skippedLowConfidence(0.64))
    #expect(nilOutcome == .skippedLowConfidence(0.0))
    #expect(await generatorCalls.value == 0)
    #expect(await recorder.staged.isEmpty)
  }

  @Test("Suppresses [[no-update]] drafts without staging or consuming daily budget")
  func suppressesNoUpdate() async {
    let recorder = ReviewRecorder()
    let service = ProactiveSilentPrepService(
      config: ProactiveSilentPrepConfig(minimumConfidence: 0.65, maxDailyPreps: 1),
      draftGenerator: { _, _ in "Nothing changed. [[no-update]]" },
      reviewStager: { review in
        await recorder.stage(review)
      }
    )

    let now = utcDate(hour: 10)
    let outcome = await service.prepareIfEligible(
      suggestion: makeSuggestion(confidence: 0.9),
      powerState: .nominal,
      now: now,
      calendar: utcCalendar
    )

    #expect(outcome == .suppressedNoUpdate)
    #expect(await recorder.staged.isEmpty)
    #expect(await service.prepsToday(at: now, calendar: utcCalendar) == 0)
  }

  @Test("Respects daily budget cap and resets on the next calendar day")
  func respectsDailyBudgetCap() async {
    let recorder = ReviewRecorder()
    let service = ProactiveSilentPrepService(
      config: ProactiveSilentPrepConfig(minimumConfidence: 0.65, maxDailyPreps: 2),
      draftGenerator: { suggestion, _ in "Prepared draft for \(suggestion.title)" },
      reviewStager: { review in
        await recorder.stage(review)
      }
    )

    let day1 = utcDate(day: 8, hour: 10)
    let day2 = utcDate(day: 9, hour: 10)

    let first = await service.prepareIfEligible(
      suggestion: makeSuggestion(title: "Brief 1", fingerprint: "fp:1", confidence: 0.8),
      powerState: .nominal, now: day1, calendar: utcCalendar)
    let second = await service.prepareIfEligible(
      suggestion: makeSuggestion(title: "Brief 2", fingerprint: "fp:2", confidence: 0.85),
      powerState: .nominal, now: day1, calendar: utcCalendar)
    let third = await service.prepareIfEligible(
      suggestion: makeSuggestion(title: "Brief 3", fingerprint: "fp:3", confidence: 0.95),
      powerState: .nominal, now: day1, calendar: utcCalendar)

    guard case .staged = first else {
      Issue.record("Expected first prep to stage, got \(first)")
      return
    }
    guard case .staged = second else {
      Issue.record("Expected second prep to stage, got \(second)")
      return
    }
    #expect(third == .skippedDailyBudgetReached)
    #expect(await service.prepsToday(at: day1, calendar: utcCalendar) == 2)
    #expect(await recorder.staged.count == 2)

    let nextDay = await service.prepareIfEligible(
      suggestion: makeSuggestion(title: "Brief 4", fingerprint: "fp:4", confidence: 0.9),
      powerState: .nominal, now: day2, calendar: utcCalendar)
    guard case .staged = nextDay else {
      Issue.record("Expected next-day prep to stage, got \(nextDay)")
      return
    }
    #expect(await service.prepsToday(at: day2, calendar: utcCalendar) == 1)
    #expect(await recorder.staged.count == 3)
  }

  @Test("Stages valid high-confidence draft and deduplicates repeat attempts")
  func stagesValidDraftAndDeduplicates() async throws {
    let recorder = ReviewRecorder()
    let service = ProactiveSilentPrepService(
      config: ProactiveSilentPrepConfig(minimumConfidence: 0.65, maxDailyPreps: 5),
      draftGenerator: { _, _ in "  Key talking points:\n- Roadmap\n- Hiring  " },
      reviewStager: { review in
        await recorder.stage(review)
      }
    )

    let now = utcDate(hour: 11)
    let suggestion = makeSuggestion(
      title: "Board Sync prep",
      source: "Google Calendar",
      fingerprint: "calendar:gcal:upcoming:board-sync",
      confidence: 0.85
    )

    let outcome = await service.prepareIfEligible(
      suggestion: suggestion, powerState: .nominal, now: now, calendar: utcCalendar)

    guard case .staged(let reviewID, let draft) = outcome else {
      Issue.record("Expected .staged outcome, got \(outcome)")
      return
    }
    #expect(draft == "Key talking points:\n- Roadmap\n- Hiring")
    let staged = await recorder.staged
    #expect(staged.count == 1)
    let review = try #require(staged.first)
    #expect(review.id == reviewID)
    #expect(review.title == "Board Sync prep")
    #expect(review.requester == "Otto · Google Calendar")
    #expect(review.draft == draft)

    let duplicate = await service.prepareIfEligible(
      suggestion: suggestion, powerState: .nominal, now: now, calendar: utcCalendar)
    #expect(duplicate == .skippedDuplicate)
  }

  @Test("Skips silent prep when Low Power Mode or serious thermal state is active")
  func skipsInConstrainedPowerState() async {
    let service = ProactiveSilentPrepService(
      config: ProactiveSilentPrepConfig(
        minimumConfidence: 0.65, maxDailyPreps: 5, skipInLowPowerMode: true),
      draftGenerator: { _, _ in "Draft" }
    )
    let suggestion = makeSuggestion(confidence: 0.95)

    let lowPower = await service.prepareIfEligible(
      suggestion: suggestion,
      powerState: ProactivePowerState(lowPowerMode: true, thermalState: .nominal),
      now: utcDate(hour: 10),
      calendar: utcCalendar
    )
    let seriousHeat = await service.prepareIfEligible(
      suggestion: suggestion,
      powerState: ProactivePowerState(lowPowerMode: false, thermalState: .serious),
      now: utcDate(hour: 10),
      calendar: utcCalendar
    )

    #expect(lowPower == .skippedPowerState)
    #expect(seriousHeat == .skippedPowerState)
  }
}

// MARK: - 4. ProactiveInterruptionRouter

@Suite("ProactiveInterruptionRouter")
struct ProactiveInterruptionRouterTests {
  @Test("Routes score < 0.45 silently to HomeBrief without posting notifications")
  func routesLowScoreSilently() async {
    let briefs = BriefRecorder()
    let notifications = NotificationRecorder()
    let router = ProactiveInterruptionRouter(
      focusState: .normal,
      briefSink: { await briefs.record($0) },
      poster: { name, payload in notifications.record(name: name, payload: payload) }
    )

    // 0.45 (low) * 0.80 * 1.0 = 0.36 < 0.45
    let suggestion = makeSuggestion(urgency: .low, confidence: 0.80)
    let decision = await router.route(
      suggestion: suggestion,
      quietHours: .off,
      now: utcDate(hour: 14),
      calendar: utcCalendar
    )

    #expect(decision.destination == .homeBrief)
    #expect(abs(decision.interruptScore - 0.36) < 0.0001)
    #expect(await briefs.payloads.count == 1)
    #expect(notifications.all.isEmpty)
  }

  @Test("Routes score in 0.45..<0.75 to ottoProactiveAmbient")
  func routesMediumScoreToAmbientDock() async throws {
    let briefs = BriefRecorder()
    let notifications = NotificationRecorder()
    let router = ProactiveInterruptionRouter(
      focusState: .normal,
      briefSink: { await briefs.record($0) },
      poster: { name, payload in notifications.record(name: name, payload: payload) }
    )

    // 0.75 (normal) * 0.80 * 1.0 = 0.60 in 0.45..<0.75
    let suggestion = makeSuggestion(urgency: .normal, confidence: 0.80)
    let decision = await router.route(
      suggestion: suggestion,
      quietHours: .off,
      now: utcDate(hour: 14),
      calendar: utcCalendar
    )

    #expect(decision.destination == .ambientDock)
    #expect(abs(decision.interruptScore - 0.60) < 0.0001)
    #expect(await briefs.payloads.isEmpty)
    let posted = try #require(notifications.all.first)
    #expect(notifications.all.count == 1)
    #expect(posted.name == .ottoProactiveAmbient)
    #expect(posted.payload.suggestionID == suggestion.id)
    #expect(posted.payload.agentName == "Chief")
  }

  @Test("Routes score >= 0.75 to ottoProactiveInterrupt")
  func routesHighScoreToNotchInterrupt() async throws {
    let briefs = BriefRecorder()
    let notifications = NotificationRecorder()
    let router = ProactiveInterruptionRouter(
      focusState: .normal,
      briefSink: { await briefs.record($0) },
      poster: { name, payload in notifications.record(name: name, payload: payload) }
    )

    // 1.0 (urgent) * 0.90 * 1.0 = 0.90 >= 0.75
    let suggestion = makeSuggestion(urgency: .urgent, confidence: 0.90)
    let decision = await router.route(
      suggestion: suggestion,
      quietHours: .off,
      now: utcDate(hour: 14),
      calendar: utcCalendar
    )

    #expect(decision.destination == .notchInterrupt)
    #expect(abs(decision.interruptScore - 0.90) < 0.0001)
    #expect(await briefs.payloads.isEmpty)
    let posted = try #require(notifications.all.first)
    #expect(notifications.all.count == 1)
    #expect(posted.name == .ottoProactiveInterrupt)
    #expect(posted.payload.suggestionID == suggestion.id)
  }

  @Test("Quiet hours forces silent HomeBrief routing even for urgent high-confidence signals")
  func quietHoursForcesSilent() async {
    let briefs = BriefRecorder()
    let notifications = NotificationRecorder()
    let router = ProactiveInterruptionRouter(
      focusState: .normal,
      briefSink: { await briefs.record($0) },
      poster: { name, payload in notifications.record(name: name, payload: payload) }
    )

    let quietTime = utcDate(hour: 23, minute: 30)
    let urgent = makeSuggestion(urgency: .urgent, confidence: 1.0)

    let decision = await router.route(
      suggestion: urgent,
      quietHours: .proactiveDefault,  // 22:00-07:00, allowUrgentBypass: false
      now: quietTime,
      calendar: utcCalendar
    )

    #expect(decision.destination == .homeBrief)
    #expect(decision.interruptScore == 1.0)
    #expect(await briefs.payloads.count == 1)
    #expect(notifications.all.isEmpty)
  }

  @Test("Deep focus halves the interrupt score, downgrading notch interrupts to ambient")
  func deepFocusDowngradesInterrupt() async throws {
    let notifications = NotificationRecorder()
    let router = ProactiveInterruptionRouter(
      focusState: .deepFocus,
      poster: { name, payload in notifications.record(name: name, payload: payload) }
    )

    // 1.0 (urgent) * 1.0 * 0.5 = 0.50 -> ambientDock
    let decision = await router.route(
      suggestion: makeSuggestion(urgency: .urgent, confidence: 1.0),
      quietHours: .off,
      now: utcDate(hour: 14),
      calendar: utcCalendar
    )

    #expect(decision.destination == .ambientDock)
    #expect(abs(decision.interruptScore - 0.50) < 0.0001)
    let posted = try #require(notifications.all.first)
    #expect(posted.name == .ottoProactiveAmbient)
  }
}

// MARK: - 5. Event-driven routine promotion

@Suite("Zero-cron routine promotion triggers")
struct ZeroCronRoutinePromotionTests {
  @Test("Promotes event-capable watchers to event triggers instead of cron schedules")
  func prefersEventTriggersOverCron() {
    let blueprint = ProactiveRoutineBlueprint(
      name: "Watch",
      cron: ProactiveRoutineBlueprint.defaultCron,
      prompt: "Check it",
      sourceSuggestionID: UUID()
    )

    let gitSuggestion = makeSuggestion(watcherKind: .gitWorkspace)
    let gitWatcher = ProactiveWatcher(
      name: "Repo", kind: .gitWorkspace,
      config: ProactiveWatcherConfig(target: "/tmp/acme-repo"))
    let gitTrigger = ApplicationServices.preferredRoutineTrigger(
      for: gitSuggestion, blueprint: blueprint, watcher: gitWatcher, signals: [],
      defaultWorkspacePath: "/tmp/default")
    #expect(gitTrigger == .gitEvent(repoPath: "/tmp/acme-repo", kinds: [.commit, .branch]))

    let calSuggestion = makeSuggestion(watcherKind: .calendarUpcoming)
    let calTrigger = ApplicationServices.preferredRoutineTrigger(
      for: calSuggestion, blueprint: blueprint, watcher: nil, signals: [],
      defaultWorkspacePath: "/tmp/default")
    #expect(
      calTrigger
        == .agentEvent(
          types: ["proactive.calendar.upcoming", "proactive.calendar.ended"], nodeID: nil))

    let explicitCronSuggestion = makeSuggestion(
      watcherKind: .calendarUpcoming,
      action: .createRoutine(name: "Weekly", cron: "0 8 * * 1", prompt: "Summarize week")
    )
    let explicitTrigger = ApplicationServices.preferredRoutineTrigger(
      for: explicitCronSuggestion, blueprint: blueprint, watcher: nil, signals: [],
      defaultWorkspacePath: "/tmp/default")
    #expect(explicitTrigger == .schedule(cron: "0 8 * * 1", intervalSeconds: nil))
  }
}
