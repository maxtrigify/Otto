import Foundation
import OttoModels
import OttoTools
import XCTest

@testable import OttoVoice

final class VoiceShortTermMemoryTests: XCTestCase {
  func testRecentTurnsKeepsTurnsInsideWindowAndDropsExpiredOnes() {
    let now = Date(timeIntervalSince1970: 10_000)
    let expired = VoiceConversationRecord(
      turnID: UUID(),
      role: .user,
      text: "Old instruction from an hour ago",
      authority: .authoritative,
      timestamp: now.addingTimeInterval(-60 * 60)
    )
    let recentUser = VoiceConversationRecord(
      turnID: UUID(),
      role: .user,
      text: "First check LinkedIn messages",
      authority: .authoritative,
      timestamp: now.addingTimeInterval(-10 * 60)
    )
    let recentAssistant = VoiceConversationRecord(
      turnID: UUID(),
      role: .assistant,
      text: "Got it, ready for your next step.",
      authority: .authoritative,
      timestamp: now.addingTimeInterval(-9 * 60)
    )
    let blank = VoiceConversationRecord(
      turnID: UUID(),
      role: .user,
      text: "   \n  ",
      authority: .authoritative,
      timestamp: now.addingTimeInterval(-60)
    )

    let turns = VoiceShortTermMemory.recentTurns(
      from: [expired, recentUser, recentAssistant, blank],
      now: now
    )

    XCTAssertEqual(
      turns,
      [
        VoiceShortTermMemory.Turn(role: .user, text: "First check LinkedIn messages"),
        VoiceShortTermMemory.Turn(role: .assistant, text: "Got it, ready for your next step."),
      ]
    )
  }

  func testAppendingReturnsBaseInstructionsWhenNoRecentTurnsExist() {
    let base = "You are Otto."
    let now = Date(timeIntervalSince1970: 10_000)
    let expired = VoiceConversationRecord(
      turnID: UUID(),
      role: .user,
      text: "Yesterday's thought",
      authority: .authoritative,
      timestamp: now.addingTimeInterval(-3 * 3600)
    )

    XCTAssertEqual(VoiceShortTermMemory.appending(to: base, records: [expired], now: now), base)
  }

  func testAppendingIncludesRecentTurnsForVoiceOffOnContinuity() {
    let base = "You are Otto."
    let now = Date(timeIntervalSince1970: 10_000)
    let records = [
      VoiceConversationRecord(
        turnID: UUID(),
        role: .user,
        text: "Draft a reply to Dhruv about issue 175",
        authority: .authoritative,
        timestamp: now.addingTimeInterval(-120)
      ),
      VoiceConversationRecord(
        turnID: UUID(),
        role: .assistant,
        text: "Sure, what should I say?",
        authority: .authoritative,
        timestamp: now.addingTimeInterval(-110)
      ),
    ]

    let combined = VoiceShortTermMemory.appending(to: base, records: records, now: now)
    XCTAssertTrue(combined.hasPrefix("You are Otto.\n\nRecent voice conversation"))
    XCTAssertTrue(combined.contains("User: Draft a reply to Dhruv about issue 175"))
    XCTAssertTrue(combined.contains("Otto: Sure, what should I say?"))
  }

  func testPromptBlockKeepsNewestTurnsWhenOverCharacterBudget() {
    let now = Date(timeIntervalSince1970: 10_000)
    let records = [
      VoiceConversationRecord(
        turnID: UUID(),
        role: .user,
        text: String(repeating: "a", count: 120),
        authority: .authoritative,
        timestamp: now.addingTimeInterval(-300)
      ),
      VoiceConversationRecord(
        turnID: UUID(),
        role: .user,
        text: "Send the final summary to Max",
        authority: .authoritative,
        timestamp: now.addingTimeInterval(-30)
      ),
    ]

    let block = VoiceShortTermMemory.promptBlock(
      from: records,
      now: now,
      maxCharacters: 180
    )

    XCTAssertNotNil(block)
    XCTAssertTrue(block?.contains("Send the final summary to Max") == true)
    XCTAssertFalse(block?.contains(String(repeating: "a", count: 120)) == true)
  }

  func testConversationPrefixFormatsMultiStepUndeliveredTurns() {
    let prefix = VoiceShortTermMemory.conversationPrefix(from: [
      VoiceShortTermMemory.Turn(role: .user, text: "Step one: use the Muse repo"),
      VoiceShortTermMemory.Turn(role: .assistant, text: "Okay, what is step two?"),
    ])

    XCTAssertNotNil(prefix)
    XCTAssertTrue(prefix?.contains("Earlier in this voice conversation") == true)
    XCTAssertTrue(prefix?.contains("User: Step one: use the Muse repo") == true)
    XCTAssertTrue(prefix?.contains("Otto: Okay, what is step two?") == true)
  }

  func testVoiceSessionPreservesConversationAcrossSleepForReconnect() async {
    let registry = ToolRegistry()
    let context = ToolContext(actorID: "voice-test", scopes: [], source: .voice)
    let session = VoiceSession(registry: registry, context: context)
    let provider = ScriptedVoiceProvider()

    await session.connect(provider: provider, microphoneEnabled: false)
    await provider.emit(.connected)
    await provider.emit(.finalTranscript("Step one: remember the budget is 500"))
    await provider.emit(.speaking("Got it, budget is 500."))
    await provider.emit(.speechFinished)
    try? await Task.sleep(for: .milliseconds(50))

    await session.sleep()

    let records = await session.conversationRecords()
    let block = VoiceShortTermMemory.promptBlock(from: records)
    XCTAssertTrue(block?.contains("Step one: remember the budget is 500") == true)
  }
}
