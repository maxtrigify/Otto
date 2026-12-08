import AppKit
import Combine
import OttoCore
import OttoModels
import OttoRuntime
import OttoServices
import SwiftUI

enum NotchIslandPreferences {
  static let enabledKey = "otto.notchIsland.enabled"
  static let idleVisibleKey = "otto.notchIsland.idleVisible"

  static var isEnabled: Bool {
    if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
    return UserDefaults.standard.bool(forKey: enabledKey)
  }
}

/// Shared non-activating macOS floating panel used by both the Top Notch Island and Side Agent Dock.
/// Uses `[.borderless, .nonactivatingPanel]` so clicking or typing inside the overlay never steals
/// focus from the user's active app or pulls Otto's main window forward.
final class FloatingOverlayPanel: NSPanel {
  var wantsKeyboardFocus = false

  override var canBecomeKey: Bool { wantsKeyboardFocus }
  override var canBecomeMain: Bool { false }

  init(contentRect: NSRect, level: NSWindow.Level, staysVisibleOnHide: Bool = false) {
    super.init(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    self.level = level
    self.isOpaque = false
    self.backgroundColor = .clear
    self.hasShadow = false
    self.isMovable = false
    self.hidesOnDeactivate = false
    self.canHide = !staysVisibleOnHide
    self.isExcludedFromWindowsMenu = true
    self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    self.setAccessibilitySubrole(.floatingWindow)
  }
}

// MARK: - Top-Center Notch Prompt Models

struct NotchIslandPromptOption: Identifiable, Equatable {
  let id: Int
  let title: String
  let subtitle: String
}

struct NotchIslandPrompt: Identifiable, Equatable {
  let id: UUID
  let agentName: String
  let colorHex: String
  let accessory: BotFamily.Accessory
  let question: String
  let options: [NotchIslandPromptOption]
  let agentID: UUID?
  let profileID: UUID?

  static func starter(
    agentName: String,
    colorHex: String = "#7C5CFF",
    accessory: BotFamily.Accessory = .none,
    agentID: UUID? = nil,
    profileID: UUID? = nil
  ) -> NotchIslandPrompt {
    NotchIslandPrompt(
      id: UUID(),
      agentName: agentName,
      colorHex: colorHex,
      accessory: accessory,
      question:
        "Ready when you are. Pick a quick start below or tell me what’s on your plate.",
      options: [
        NotchIslandPromptOption(
          id: 1, title: "Unblock a task",
          subtitle: "Walk through a problem and map out the next move."),
        NotchIslandPromptOption(
          id: 2, title: "Research a topic",
          subtitle: "Gather facts, compare options, and cite sources."),
        NotchIslandPromptOption(
          id: 3, title: "Draft something fast",
          subtitle: "Turn rough notes into a clean doc, post, or reply."),
      ],
      agentID: agentID,
      profileID: profileID
    )
  }
}

@MainActor
final class NotchIslandState: ObservableObject {
  @Published var prompt: NotchIslandPrompt?
  @Published var isExpanded = false
  @Published var workingCount = 0
  @Published var draft = ""
}

// MARK: - Top-Center Notch Island Controller

@MainActor
final class NotchIslandController: NSObject {
  static let shared = NotchIslandController()

  let state = NotchIslandState()
  private weak var services: ApplicationServices?
  private var store: CanvasStore?
  private var panel: FloatingOverlayPanel?
  private var host: NSHostingView<NotchIslandContainerView>?
  private var stateCancellable: AnyCancellable?
  private var screenObserver: NSObjectProtocol?

  private let expandedWidth: CGFloat = 516
  private let expandedHeight: CGFloat = 420
  private let compactWidth: CGFloat = 210
  private let compactHeight: CGFloat = 36

  func start(services: ApplicationServices, store: CanvasStore) {
    self.services = services
    self.store = store
    guard NotchIslandPreferences.isEnabled else {
      teardown()
      return
    }
    ensurePanel()
    reposition()
  }

  func presentPrompt(_ prompt: NotchIslandPrompt) {
    state.prompt = prompt
    state.draft = ""
    state.isExpanded = true
    ensurePanel()
    reposition()
    panel?.orderFrontRegardless()
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
  }

  func collapse() {
    state.isExpanded = false
    panel?.wantsKeyboardFocus = false
    reposition()
  }

  func teardown() {
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    screenObserver = nil
    stateCancellable = nil
    panel?.orderOut(nil)
    panel = nil
    host = nil
  }

  private func ensurePanel() {
    guard panel == nil else { return }
    let frame = targetFrame(expanded: state.isExpanded)
    let panel = FloatingOverlayPanel(contentRect: frame, level: .statusBar)
    let root = NotchIslandContainerView(
      state: state,
      onRequestKeyboard: { [weak panel] in
        panel?.wantsKeyboardFocus = true
        panel?.makeKey()
      },
      onSelectOption: { [weak self] text in
        self?.submitAnswer(text)
      },
      onSubmitDraft: { [weak self] text in
        self?.submitAnswer(text)
      },
      onLater: { [weak self] in
        self?.collapse()
      },
      onOpenInOtto: { [weak self] in
        self?.openInMainWindow()
      }
    )
    let host = NSHostingView(rootView: root)
    host.frame = NSRect(origin: .zero, size: frame.size)
    host.autoresizingMask = [.width, .height]
    panel.contentView = host
    self.panel = panel
    self.host = host

    stateCancellable = state.objectWillChange
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        DispatchQueue.main.async { self?.reposition() }
      }

    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.reposition() }
    }

    if state.prompt != nil || state.workingCount > 0 {
      panel.orderFrontRegardless()
    }
  }

  private func targetFrame(expanded: Bool) -> NSRect {
    let screen = NSScreen.main ?? NSScreen.screens.first
    let bounds = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let notchTop = screen?.safeAreaInsets.top ?? 0
    let width = expanded ? expandedWidth : compactWidth
    let height = expanded ? expandedHeight : max(compactHeight, notchTop + 6)
    let x = bounds.midX - width / 2
    let y = bounds.maxY - height - (expanded ? 6 : 0)
    return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
  }

  private func reposition() {
    guard let panel else { return }
    let show = state.prompt != nil || state.workingCount > 0
    if !show {
      panel.orderOut(nil)
      return
    }
    let frame = targetFrame(expanded: state.isExpanded)
    panel.setFrame(frame, display: true, animate: true)
    panel.orderFrontRegardless()
  }

  private func submitAnswer(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let prompt = state.prompt else { return }
    state.draft = ""
    state.prompt = nil
    state.isExpanded = false
    panel?.wantsKeyboardFocus = false
    reposition()

    guard let services else { return }
    Task {
      if let agentID = prompt.agentID {
        try? await services.sendPrompt(agentID: agentID, prompt: trimmed)
      } else if let profileID = prompt.profileID,
        let profile = services.agentProfiles.profile(id: profileID)
      {
        if let nodeID = try? await services.openBotChannel(profile, at: WorldPoint(x: 0, y: 0)) {
          try? await services.sendPrompt(agentID: nodeID, prompt: trimmed)
        }
      }
    }
  }

  private func openInMainWindow() {
    state.isExpanded = false
    panel?.wantsKeyboardFocus = false
    reposition()
    NSApp.activate(ignoringOtherApps: true)
    NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
  }
}

// MARK: - Top-Center Notch Views

struct NotchIslandContainerView: View {
  @ObservedObject var state: NotchIslandState
  let onRequestKeyboard: () -> Void
  let onSelectOption: (String) -> Void
  let onSubmitDraft: (String) -> Void
  let onLater: () -> Void
  let onOpenInOtto: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      if state.isExpanded, let prompt = state.prompt {
        NotchIslandPromptCardView(
          prompt: prompt,
          draft: $state.draft,
          onRequestKeyboard: onRequestKeyboard,
          onSelectOption: onSelectOption,
          onSubmitDraft: onSubmitDraft,
          onLater: onLater,
          onOpenInOtto: onOpenInOtto
        )
      } else if let prompt = state.prompt {
        compactPill(prompt: prompt)
          .onTapGesture { state.isExpanded = true }
      }
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .preferredColorScheme(.dark)
  }

  private func compactPill(prompt: NotchIslandPrompt) -> some View {
    HStack(spacing: 8) {
      OttoFace(
        size: 18,
        bodyColor: Color(hex: prompt.colorHex) ?? Color(red: 0.49, green: 0.36, blue: 1.0),
        showsSparks: false,
        accessory: prompt.accessory
      )
      Text("\(prompt.agentName) asks")
        .font(.ottoDisplay(12).weight(.semibold))
        .foregroundStyle(.white)
      Circle()
        .fill(Color(red: 0.96, green: 0.56, blue: 0.08))
        .frame(width: 7, height: 7)
    }
    .padding(.horizontal, 14)
    .frame(height: 32)
    .background(Color.black, in: Capsule())
    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
  }
}

/// Pixel-faithful Top-Center Notch Agent Prompt card (numbered 1/2/3 teal-tinted rows,
/// inline free-text answer field, Later, and Answer in Otto).
struct NotchIslandPromptCardView: View {
  let prompt: NotchIslandPrompt
  @Binding var draft: String
  var onRequestKeyboard: () -> Void = {}
  var onSelectOption: (String) -> Void = { _ in }
  var onSubmitDraft: (String) -> Void = { _ in }
  var onLater: () -> Void = {}
  var onOpenInOtto: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .top, spacing: 12) {
        OttoFace(
          size: 32,
          bodyColor: Color(hex: prompt.colorHex) ?? Color(red: 0.49, green: 0.36, blue: 1.0),
          showsSparks: false,
          accessory: prompt.accessory
        )
        .padding(.top, 2)

        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 5) {
            Text(prompt.agentName)
              .font(.ottoDisplay(13.5).weight(.semibold))
              .foregroundStyle(.white)
            Text("asks")
              .font(.ottoDisplay(13.5))
              .foregroundStyle(Color.white.opacity(0.65))
          }
          Text(prompt.question)
            .font(.ottoDisplay(13))
            .foregroundStyle(Color.white.opacity(0.86))
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(2)
        }
      }

      if !prompt.options.isEmpty {
        VStack(spacing: 7) {
          ForEach(prompt.options.prefix(3)) { option in
            Button {
              onSelectOption(option.title)
            } label: {
              HStack(spacing: 12) {
                Text("\(option.id)")
                  .font(.ottoDisplay(12).weight(.semibold))
                  .foregroundStyle(Color(red: 0.48, green: 0.85, blue: 0.88))
                  .frame(width: 24, height: 24)
                  .background(
                    Color(red: 0.14, green: 0.34, blue: 0.38).opacity(0.65),
                    in: RoundedRectangle(cornerRadius: 6)
                  )

                VStack(alignment: .leading, spacing: 2) {
                  Text(option.title)
                    .font(.ottoDisplay(13).weight(.semibold))
                    .foregroundStyle(.white)
                  Text(option.subtitle)
                    .font(.ottoDisplay(12))
                    .foregroundStyle(Color.white.opacity(0.54))
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
              }
              .padding(.horizontal, 12)
              .padding(.vertical, 9)
              .background(
                Color(red: 0.055, green: 0.13, blue: 0.155),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .strokeBorder(Color(red: 0.16, green: 0.34, blue: 0.39).opacity(0.45), lineWidth: 1)
              )
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }

      // Inline free-text answer bar
      HStack(spacing: 8) {
        TextField(
          "",
          text: $draft,
          prompt: Text("Type a quick reply…").foregroundStyle(Color.white.opacity(0.44))
        )
        .textFieldStyle(.plain)
        .font(.ottoDisplay(13))
        .foregroundStyle(.white)
        .onTapGesture { onRequestKeyboard() }
        .onSubmit {
          if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onSubmitDraft(draft)
          }
        }

        Button {
          onSubmitDraft(draft)
        } label: {
          Image(systemName: "arrow.up")
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.85))
            .frame(width: 24, height: 24)
            .background(
              draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Color.white.opacity(0.32) : Color.white.opacity(0.95),
              in: Circle()
            )
        }
        .buttonStyle(.plain)
        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .padding(.leading, 14)
      .padding(.trailing, 7)
      .frame(height: 36)
      .background(Color.white.opacity(0.05), in: Capsule())
      .overlay(Capsule().strokeBorder(Color.white.opacity(0.11), lineWidth: 1))

      // Footer actions
      HStack(spacing: 14) {
        Spacer()
        Button("Later", action: onLater)
          .buttonStyle(.plain)
          .font(.ottoDisplay(13).weight(.medium))
          .foregroundStyle(Color.white.opacity(0.6))

        Button("Open in Otto", action: onOpenInOtto)
          .buttonStyle(.plain)
          .font(.ottoDisplay(13).weight(.semibold))
          .foregroundStyle(Color.black)
          .padding(.horizontal, 16)
          .frame(height: 32)
          .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
      .padding(.top, 2)
    }
    .padding(.horizontal, 20)
    .padding(.top, 18)
    .padding(.bottom, 16)
    .frame(width: 452)
    .background(Color.black, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.55), radius: 28, y: 12)
    .preferredColorScheme(.dark)
  }
}
