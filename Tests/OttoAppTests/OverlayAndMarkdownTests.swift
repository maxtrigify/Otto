import CoreGraphics
import Foundation
import OttoModels
import SwiftUI
import Testing

@testable import OttoApp

// MARK: - Top Notch Island State & Priority Ranking

@Suite("Notch Island state & priority")
struct NotchIslandStateTests {
  private func makePrompt(
    name: String = "Nova",
    question: String = "Ship the release?",
    agentID: UUID? = UUID()
  ) -> NotchIslandPrompt {
    NotchIslandPrompt(
      id: UUID(),
      agentName: name,
      colorHex: "#7C5CFF",
      accessory: .none,
      question: question,
      options: [
        NotchIslandPromptOption(id: 1, title: "Ship now", subtitle: "Publish to production"),
        NotchIslandPromptOption(id: 2, title: "Hold", subtitle: "Wait for review"),
      ],
      agentID: agentID,
      profileID: nil
    )
  }

  private func makeApproval(
    title: String = "Run migration",
    sourceKey: String? = "approval:1"
  ) -> NotchIslandApproval {
    NotchIslandApproval(
      id: UUID(),
      agentName: "Nova",
      colorHex: "#7C5CFF",
      accessory: .none,
      title: title,
      detail: "Needs write access",
      toolName: "bash",
      agentID: UUID(),
      profileID: nil,
      reviewID: nil,
      sourceKey: sourceKey
    )
  }

  private func makeTakeover(title: String = "Captcha required") -> NotchIslandTakeover {
    NotchIslandTakeover(
      id: UUID(),
      agentName: "Scout",
      colorHex: "#38BDF8",
      accessory: .none,
      title: title,
      detail: "Complete verification in browser",
      agentID: UUID(),
      profileID: nil
    )
  }

  private func makeFailure(title: String = "Build failed") -> NotchIslandFailure {
    NotchIslandFailure(
      id: UUID(),
      agentName: "Builder",
      colorHex: "#F43F5E",
      accessory: .none,
      title: title,
      detail: "Exit code 1",
      agentID: UUID(),
      profileID: nil,
      sourceKey: "failed:1"
    )
  }

  private func makeWorking(name: String = "Worker") -> [NotchIslandWorkingAgent] {
    [
      NotchIslandWorkingAgent(
        id: UUID(),
        name: name,
        colorHex: "#10B981",
        accessory: .none,
        statusText: "Running tests"
      )
    ]
  }

  private func makeMessage(title: String = "Daily brief") -> NotchIslandMessage {
    NotchIslandMessage(
      id: UUID(),
      agentName: "Chief",
      colorHex: "#F59E0B",
      accessory: .none,
      title: title,
      body: "3 PRs merged overnight.",
      source: "brief",
      agentID: nil,
      profileID: nil,
      suggestionID: nil
    )
  }

  @Test func modeKindPriorityOrderingMatchesContract() {
    let ordered: [NotchIslandModeKind] = [
      .question,
      .approval,
      .takeover,
      .failed,
      .working,
      .message,
      .idle,
    ]
    for index in 0..<(ordered.count - 1) {
      #expect(ordered[index] < ordered[index + 1])
      #expect(ordered[index].rawValue < ordered[index + 1].rawValue)
    }
  }

  @Test @MainActor func higherPriorityModesPreemptLowerPriorityModes() {
    let state = NotchIslandState()
    #expect(state.activeMode == .idle)
    #expect(!state.activeMode.isVisible)

    let message = makeMessage()
    state.submitMode(.message(message), expand: true)
    #expect(state.activeMode == .message(message))
    #expect(state.activeMode.isVisible)
    #expect(state.isExpanded)

    let working = makeWorking()
    state.submitMode(.working(working), expand: false)
    #expect(state.activeMode == .working(working))
    #expect(!state.isExpanded)

    let failure = makeFailure()
    state.submitMode(.failed(failure), expand: true)
    #expect(state.activeMode == .failed(failure))
    #expect(state.isExpanded)

    let takeover = makeTakeover()
    state.submitMode(.takeover(takeover), expand: true)
    #expect(state.activeMode == .takeover(takeover))

    let approval = makeApproval()
    state.submitMode(.approval(approval), expand: true)
    #expect(state.activeMode == .approval(approval))

    let prompt = makePrompt()
    state.submitMode(.question(prompt), expand: true)
    #expect(state.activeMode == .question(prompt))
    #expect(state.prompt == prompt)
  }

  @Test @MainActor func lowerPriorityModesDoNotPreemptHigherPriorityActiveMode() {
    let state = NotchIslandState()
    let prompt = makePrompt()
    state.submitMode(.question(prompt), expand: true)

    state.submitMode(.approval(makeApproval()), expand: true)
    state.submitMode(.takeover(makeTakeover()), expand: true)
    state.submitMode(.failed(makeFailure()), expand: true)
    state.submitMode(.working(makeWorking()), expand: false)
    state.submitMode(.message(makeMessage()), expand: true)

    #expect(state.activeMode == .question(prompt))
    #expect(state.prompt == prompt)

    // Same-kind update replaces the current mode and keeps prompt synchronized.
    let updatedPrompt = makePrompt(question: "Updated question?")
    state.submitMode(.question(updatedPrompt), expand: true)
    #expect(state.activeMode == .question(updatedPrompt))
    #expect(state.prompt == updatedPrompt)

    // forceReplace overrides priority checks and clears prompt when leaving .question.
    let working = makeWorking()
    state.submitMode(.working(working), expand: false, forceReplace: true)
    #expect(state.activeMode == .working(working))
    #expect(state.prompt == nil)
    #expect(!state.isExpanded)
  }

  @Test @MainActor func typingDraftLocksInteractionAndQueuesHighestPriorityUpdate() {
    let state = NotchIslandState()
    let initialMessage = makeMessage(title: "Initial")
    state.submitMode(.message(initialMessage), expand: true)

    // Whitespace-only draft does not lock interaction.
    state.draft = "   \n\t  "
    #expect(!state.isLocked)

    // Non-empty draft locks interaction even without an explicit lockInteraction() call.
    state.draft = "Let me finish typing"
    #expect(state.isLocked)

    // Incoming higher-priority updates queue instead of yanking active UI.
    let failure = makeFailure()
    state.submitMode(.failed(failure), expand: true)
    #expect(state.activeMode == .message(initialMessage))
    #expect(state.queuedMode == .failed(failure))

    // Lower-priority update does not displace a higher-priority queued item.
    state.submitMode(.working(makeWorking()), expand: false)
    #expect(state.queuedMode == .failed(failure))

    // Idle submission is ignored while locked.
    state.submitMode(.idle)
    #expect(state.activeMode == .message(initialMessage))
    #expect(state.queuedMode == .failed(failure))

    // Higher-priority update replaces the queued item.
    let approval = makeApproval(title: "Approve deploy")
    state.submitMode(.approval(approval), expand: true)
    #expect(state.queuedMode == .approval(approval))

    // Releasing lock while draft still has text keeps the queue pending.
    state.releaseInteractionLock()
    #expect(state.activeMode == .message(initialMessage))
    #expect(state.queuedMode == .approval(approval))

    // Clearing the draft and releasing the lock flushes the queued mode.
    state.draft = ""
    state.isExpanded = false
    state.releaseInteractionLock()
    #expect(state.activeMode == .approval(approval))
    #expect(state.queuedMode == nil)
    #expect(state.isExpanded)
  }

  @Test @MainActor func explicitInteractionLockAndClearActiveModePromoteQueuedMode() {
    let state = NotchIslandState()
    let prompt = makePrompt()
    state.submitMode(.question(prompt), expand: true)
    state.lockInteraction()
    #expect(state.isLocked)

    // Queue a lower-priority mode while user is hovering/interacting with a question.
    let failure = makeFailure()
    state.submitMode(.failed(failure), expand: true)
    #expect(state.activeMode == .question(prompt))
    #expect(state.queuedMode == .failed(failure))

    // Releasing lock without clearing .question does not downgrade .question to .failed,
    // and consumes the queued item.
    state.releaseInteractionLock()
    #expect(state.activeMode == .question(prompt))
    #expect(state.queuedMode == nil)

    // Re-lock and queue .working; clearActiveMode() resets state and promotes the queued item.
    state.lockInteraction()
    state.draft = "partial reply"
    let working = makeWorking()
    state.submitMode(.working(working), expand: false)
    #expect(state.queuedMode == .working(working))

    state.clearActiveMode()
    #expect(state.activeMode == .working(working))
    #expect(state.prompt == nil)
    #expect(state.draft.isEmpty)
    #expect(!state.isInteractionLocked)
    #expect(state.queuedMode == nil)
  }
}

// MARK: - Side Agent Dock State & Results Shelf

@Suite("Side Agent Dock", .serialized)
struct SideAgentDockTests {
  private func makeSeat(
    id: UUID = UUID(),
    name: String,
    isWaiting: Bool = false,
    isWorking: Bool = false,
    unreadCount: Int = 0
  ) -> SideDockSeat {
    SideDockSeat(
      id: id,
      name: name,
      colorHex: "#7C5CFF",
      accessory: .none,
      isWaiting: isWaiting,
      isWorking: isWorking,
      unreadCount: unreadCount
    )
  }

  private func makeResult(
    seatID: UUID,
    agentName: String,
    title: String,
    summary: String = "Completed task",
    isProactive: Bool = false
  ) -> SideDockFinishedResult {
    SideDockFinishedResult(
      id: UUID(),
      seatID: seatID,
      agentName: agentName,
      colorHex: "#7C5CFF",
      accessory: .none,
      title: title,
      summary: summary,
      createdAt: Date(timeIntervalSince1970: 1_700_000_000),
      isProactive: isProactive
    )
  }

  @Test @MainActor func perBotStateAndOpenSeatResolution() {
    let state = SideAgentDockState()
    let alpha = makeSeat(name: "Alpha", isWorking: true, unreadCount: 0)
    let beta = makeSeat(name: "Beta", isWaiting: true, unreadCount: 2)
    let gamma = makeSeat(name: "Gamma", unreadCount: 1)

    state.seats = [alpha, beta]
    state.unpinnedSeats = [gamma]

    #expect(state.openSeat == nil)

    state.openSeatID = beta.id
    #expect(state.openSeat == beta)
    #expect(state.openSeat?.isWaiting == true)
    #expect(state.openSeat?.unreadCount == 2)

    // Unpinned seat ID is not resolved as an open docked seat.
    state.openSeatID = gamma.id
    #expect(state.openSeat == nil)
  }

  @Test @MainActor func resultsShelfLifecycleOnSeatToggleAndTeardown() {
    let controller = SideAgentDockController()
    let alpha = makeSeat(name: "Alpha", unreadCount: 1)
    let beta = makeSeat(name: "Beta", unreadCount: 2)

    let alphaResult = makeResult(seatID: alpha.id, agentName: "Alpha", title: "Alpha finished")
    let betaResult = makeResult(
      seatID: beta.id, agentName: "Beta", title: "Beta update", isProactive: true)

    controller.state.seats = [alpha, beta]
    controller.state.finishedResults = [alphaResult, betaResult]
    controller.state.showingAddPopover = true
    controller.state.composerDraft = "stale draft"
    controller.state.messages = [SideDockChatMessage(id: UUID(), isUser: true, text: "old")]

    // Opening Alpha dismisses only Alpha's result pills, clears popover/composer/messages, and opens Alpha.
    controller.toggleSeat(alpha.id)
    #expect(controller.state.openSeatID == alpha.id)
    #expect(controller.state.openSeat == alpha)
    #expect(!controller.state.showingAddPopover)
    #expect(controller.state.composerDraft.isEmpty)
    #expect(controller.state.messages.isEmpty)
    #expect(controller.state.finishedResults == [betaResult])

    // Toggling the already-open seat closes the drawer and clears pin state without touching Beta's shelf pill.
    controller.state.isPinned = true
    controller.toggleSeat(alpha.id)
    #expect(controller.state.openSeatID == nil)
    #expect(controller.state.openSeat == nil)
    #expect(!controller.state.isPinned)
    #expect(controller.state.finishedResults == [betaResult])

    // Teardown clears all remaining results on the shelf.
    controller.teardown()
    #expect(controller.state.finishedResults.isEmpty)
  }

  @Test @MainActor func edgeTogglingAndVerticalOffsetState() {
    let defaults = UserDefaults.standard
    let previousEdge = defaults.object(forKey: SideAgentDockPreferences.edgeKey)
    let previousOffset = defaults.object(forKey: SideAgentDockPreferences.verticalOffsetKey)
    defer {
      if let previousEdge {
        defaults.set(previousEdge, forKey: SideAgentDockPreferences.edgeKey)
      } else {
        defaults.removeObject(forKey: SideAgentDockPreferences.edgeKey)
      }
      if let previousOffset {
        defaults.set(previousOffset, forKey: SideAgentDockPreferences.verticalOffsetKey)
      } else {
        defaults.removeObject(forKey: SideAgentDockPreferences.verticalOffsetKey)
      }
    }

    let controller = SideAgentDockController()
    controller.setEdge(.right)
    #expect(controller.state.edge == .right)
    #expect(SideAgentDockPreferences.edge == .right)

    controller.toggleEdge()
    #expect(controller.state.edge == .left)
    #expect(SideAgentDockPreferences.edge == .left)

    // Verify vertical offset preference persistence & state preservation across open/close.
    defaults.set(140.0, forKey: SideAgentDockPreferences.verticalOffsetKey)
    #expect(SideAgentDockPreferences.verticalOffset == 140.0)

    let freshState = SideAgentDockState()
    #expect(freshState.verticalOffset == 140.0)

    controller.state.verticalOffset = -120.0
    let seat = makeSeat(name: "Solo")
    controller.state.seats = [seat]
    controller.toggleSeat(seat.id)
    #expect(controller.state.verticalOffset == -120.0)
    controller.closeChat()
    #expect(controller.state.verticalOffset == -120.0)

    // Concave ear geometry stays strictly within its bounds on both screen edges.
    let rect = CGRect(x: 0, y: 0, width: 68, height: 260)
    for edge in [SideDockEdge.right, .left] {
      let path = ConcaveEdgeEarShape(earWidth: 58, filletHeight: 38, edge: edge).path(in: rect)
      #expect(!path.isEmpty)
      let bounds = path.boundingRect
      #expect(bounds.minX >= rect.minX - 0.5)
      #expect(bounds.maxX <= rect.maxX + 0.5)
      #expect(bounds.minY >= rect.minY - 0.5)
      #expect(bounds.maxY <= rect.maxY + 0.5)
    }
  }
}

// MARK: - MarkdownBlockParser Incremental Streaming Cache

@Suite("MarkdownBlockParser incremental streaming")
struct MarkdownBlockParserStreamingTests {
  private func makeRichDocument(salt: String) -> String {
    """
    # Report \(salt)

    First paragraph with **bold**, `inline code`, and UTF-8 emoji 🚀 café.

    - Item one
    - [ ] Open task
    - [x] Done task

    > Quoted observation
    > spanning two lines.

    | Metric | Value |
    | --- | --- |
    | Latency | 12ms |
    | Cache | 99% |

    ```swift
    let greeting = "hello 🌍"
    print(greeting)
    ```

    ---

    Closing paragraph after rule.
    """
  }

  @Test func incrementalStreamingMatchesFreshFullParseAndPreservesSettledPrefix() {
    let streamedDoc = makeRichDocument(salt: "stream-\(UUID().uuidString)")
    let freshDoc = makeRichDocument(salt: "fresh-\(UUID().uuidString)")

    // Stream the document in uneven character chunks (cutting across lines, UTF-8, code fences, and tables).
    let chunkSizes = [7, 13, 5, 19, 11, 23, 3, 17]
    var cursor = streamedDoc.startIndex
    var step = 0
    var settledHeaderBlock: MarkdownBlock?
    var settledParagraphBlock: MarkdownBlock?
    var finalStreamedBlocks: [MarkdownBlock] = []

    while cursor < streamedDoc.endIndex {
      let stride = chunkSizes[step % chunkSizes.count]
      let next =
        streamedDoc.index(cursor, offsetBy: stride, limitedBy: streamedDoc.endIndex)
        ?? streamedDoc.endIndex
      cursor = next
      step += 1

      let prefix = String(streamedDoc[..<cursor])
      let blocks = MarkdownBlockParser.parse(prefix)
      finalStreamedBlocks = blocks

      // Block IDs must always remain contiguous from 0.
      for (index, block) in blocks.enumerated() {
        #expect(block.id == index)
      }

      // Once the heading line has a trailing newline, block 0 is settled and never changes.
      if prefix.contains("\n") {
        if let expected = settledHeaderBlock {
          #expect(blocks.first == expected)
        } else {
          settledHeaderBlock = blocks.first
        }
      }

      // Once the first paragraph is terminated by a blank line, block 1 is settled and never changes.
      if prefix.contains("café.\n\n") {
        if let expected = settledParagraphBlock {
          #expect(blocks.count > 1)
          #expect(blocks[1] == expected)
        } else if blocks.count > 1 {
          settledParagraphBlock = blocks[1]
        }
      }
    }

    // Parse an equivalent document with a distinct salt in one shot so it cannot hit the stream cache.
    let freshBlocks = MarkdownBlockParser.parse(freshDoc)

    #expect(finalStreamedBlocks.count == freshBlocks.count)
    #expect(finalStreamedBlocks.count == 8)
    #expect(Array(finalStreamedBlocks.dropFirst()) == Array(freshBlocks.dropFirst()))

    // Verify expected block types across the full document.
    if case .heading(let level, _) = finalStreamedBlocks[0].content {
      #expect(level == 1)
    } else {
      Issue.record("Expected heading at index 0")
    }
    if case .paragraph(let text) = finalStreamedBlocks[1].content {
      #expect(text.contains("🚀 café"))
    } else {
      Issue.record("Expected paragraph at index 1")
    }
    if case .list(let items) = finalStreamedBlocks[2].content {
      #expect(items.count == 3)
      #expect(items[1].marker == "◻")
      #expect(items[2].marker == "✓")
    } else {
      Issue.record("Expected list at index 2")
    }
    if case .quote(let quote) = finalStreamedBlocks[3].content {
      #expect(quote == "Quoted observation\nspanning two lines.")
    } else {
      Issue.record("Expected quote at index 3")
    }
    if case .table(let header, let rows) = finalStreamedBlocks[4].content {
      #expect(header == ["Metric", "Value"])
      #expect(rows == [["Latency", "12ms"], ["Cache", "99%"]])
    } else {
      Issue.record("Expected table at index 4")
    }
    if case .code(let language, let code) = finalStreamedBlocks[5].content {
      #expect(language == "swift")
      #expect(code.contains("hello 🌍"))
    } else {
      Issue.record("Expected code block at index 5")
    }
    #expect(finalStreamedBlocks[6].content == .rule)
    #expect(finalStreamedBlocks[7].content == .paragraph("Closing paragraph after rule."))
  }

  @Test func streamingUnclosedCodeFenceTransitionsCleanlyToClosedBlock() {
    let salt = UUID().uuidString
    let part1 = "# Fence \(salt)\n\n```python\ndef add(a, b):"
    let part2 = part1 + "\n  return a + b"
    let part3 = part2 + "\n```\n\nAfter fence."

    let b1 = MarkdownBlockParser.parse(part1)
    #expect(b1.count == 2)
    #expect(b1[0].content == .heading(level: 1, text: "Fence \(salt)"))
    #expect(b1[1].content == .code(language: "python", code: "def add(a, b):"))

    let b2 = MarkdownBlockParser.parse(part2)
    #expect(b2.count == 2)
    #expect(b2[0] == b1[0])
    #expect(b2[1].content == .code(language: "python", code: "def add(a, b):\n  return a + b"))

    let b3 = MarkdownBlockParser.parse(part3)
    #expect(b3.count == 3)
    #expect(b3[0] == b1[0])
    #expect(b3[1] == b2[1])
    #expect(b3[2].content == .paragraph("After fence."))
  }
}

// MARK: - WorkingContextMonitors Zero-Consumer Eviction

@Suite("WorkingContextMonitors eviction")
struct WorkingContextMonitorsTests {
  @Test @MainActor func evictsMonitorWhenLastConsumerDetaches() {
    let dir = "/tmp/otto-wc-test-\(UUID().uuidString)"
    let first = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dir)
    let second = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: "  \(dir)\n ")

    // Normalized keys return the same shared monitor instance.
    #expect(first === second)

    first.acquire()
    second.acquire()

    // Releasing one of two consumers keeps the monitor cached.
    first.release()
    let stillCached = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dir)
    #expect(stillCached === first)

    // Releasing the last consumer evicts the cached entry.
    second.release()
    let replacement = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dir)
    #expect(replacement !== first)

    // Clean up replacement so no entry leaks.
    replacement.release()
  }

  @Test @MainActor func staleReleaseDoesNotEvictReplacementMonitor() {
    let dir = "/tmp/otto-wc-stale-\(UUID().uuidString)"
    let first = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dir)
    first.acquire()
    first.release()

    let replacement = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dir)
    #expect(replacement !== first)
    replacement.acquire()

    // Extra release on the already-evicted monitor must not evict the new entry.
    first.release()
    let current = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dir)
    #expect(current === replacement)

    replacement.release()
  }

  @Test @MainActor func distinctKeysRemainIsolatedOnEviction() {
    let dirA = "/tmp/otto-wc-a-\(UUID().uuidString)"
    let dirB = "/tmp/otto-wc-b-\(UUID().uuidString)"

    let monitorA = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dirA)
    let monitorB = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dirB)
    #expect(monitorA !== monitorB)

    monitorA.acquire()
    monitorB.acquire()

    monitorA.release()
    let reloadedA = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dirA)
    let stillB = WorkingContextMonitors.monitor(processID: nil, fallbackDirectory: dirB)
    #expect(reloadedA !== monitorA)
    #expect(stillB === monitorB)

    reloadedA.release()
    monitorB.release()
  }
}
