import Foundation
import OttoModels
import OttoRuntime
import Testing

@Suite("Antigravity & persisted transcript restoration")
struct AntigravityTranscriptRestoreTests {
  @Test("ProviderSessionStore restores Antigravity transcript.jsonl turns cleanly")
  func restoresAntigravityTranscript() throws {
    let home = FileManager.default.temporaryDirectory
      .appending(path: "otto-agy-restore-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: home) }

    let sessionID = "conv-test-123"
    let logsDir = home.appending(
      path: ".gemini/antigravity/brain/\(sessionID)/.system_generated/logs",
      directoryHint: .isDirectory
    )
    try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

    let jsonl = """
      {"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"<USER_REQUEST>\\nFix the bug\\n</USER_REQUEST>\\n<ADDITIONAL_METADATA>time</ADDITIONAL_METADATA>"}
      {"step_index":1,"source":"MODEL","type":"GENERIC","content":"tool output ignored"}
      {"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","content":"Fixed all 4 issues."}
      {"step_index":3,"source":"SYSTEM","type":"USER_INPUT","content":"internal system wake ignored"}
      {"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"Now run tests"}
      {"step_index":5,"source":"MODEL","type":"PLANNER_RESPONSE","content":"All 2170 tests passed."}
      """
    try Data(jsonl.utf8).write(to: logsDir.appending(path: "transcript.jsonl"))

    let harvest = ProviderSessionStore.restore(
      provider: .antigravity,
      workingDirectory: "/tmp",
      sessionID: sessionID,
      home: home
    )

    #expect(harvest.sessionID == sessionID)
    #expect(harvest.turns.count == 4)
    #expect(harvest.turns[0] == .init(role: .user, text: "Fix the bug"))
    #expect(harvest.turns[1] == .init(role: .assistant, text: "Fixed all 4 issues."))
    #expect(harvest.turns[2] == .init(role: .user, text: "Now run tests"))
    #expect(harvest.turns[3] == .init(role: .assistant, text: "All 2170 tests passed."))
  }

  @Test("AgentTranscriptEntry encodes and decodes with turnStats preserved")
  func transcriptEntryCodableRoundTrip() throws {
    let original = [
      AgentTranscriptEntry(role: .user, kind: .text, text: "Check prod"),
      AgentTranscriptEntry(
        role: .assistant,
        kind: .text,
        text: "All green",
        turnStats: AgentTurnStats(durationSeconds: 3.4, inputTokens: 1200, outputTokens: 250)
      ),
    ]
    let data = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode([AgentTranscriptEntry].self, from: data)
    #expect(decoded == original)
  }
}
