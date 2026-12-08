import OttoCommercial
import SwiftUI

/// Top-right floating update toast matching OpenBot's unobtrusive CLI/app update card.
/// Morphs in-place into download/install progress when Update is clicked.
struct FloatingUpdateToastView: View {
  @ObservedObject var controller: AppUpdateController
  @State private var dismissedVersion: String?

  var body: some View {
    if let release = controller.availableRelease,
      dismissedVersion != release.version,
      !controller.isPresentingUpdateSheet
    {
      toastCard(
        title: "Otto update available",
        detail: "v\(controller.currentVersion) → v\(release.version)",
        phase: controller.phase,
        onUpdate: { controller.downloadAndInstall() },
        onDismiss: { dismissedVersion = release.version }
      )
      .transition(.move(edge: .top).combined(with: .opacity))
      .animation(.easeOut(duration: 0.2), value: controller.phase)
    }
  }

  /// Stateless card renderer (also usable directly in snapshot tests).
  static func previewCard(
    title: String, detail: String, phase: AppUpdateController.Phase = .idle
  ) -> some View {
    toastCardView(
      title: title,
      detail: detail,
      phase: phase,
      onUpdate: {},
      onDismiss: {}
    )
  }

  private func toastCard(
    title: String,
    detail: String,
    phase: AppUpdateController.Phase,
    onUpdate: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) -> some View {
    Self.toastCardView(
      title: title, detail: detail, phase: phase, onUpdate: onUpdate, onDismiss: onDismiss)
  }

  private static func isBusyPhase(_ phase: AppUpdateController.Phase) -> Bool {
    switch phase {
    case .checking, .downloading, .preparing, .restarting: true
    case .idle, .upToDate, .failed: false
    }
  }

  private static func toastCardView(
    title: String,
    detail: String,
    phase: AppUpdateController.Phase,
    onUpdate: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: "arrow.down.app")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.85))
          .padding(.top, 2)

        VStack(alignment: .leading, spacing: 3) {
          Text(title)
            .font(.ottoDisplay(13).weight(.semibold))
            .foregroundStyle(.white)
          Text(detail)
            .font(.ottoDisplay(12))
            .foregroundStyle(Color.white.opacity(0.56))
        }

        Spacer(minLength: 8)

        if !Self.isBusyPhase(phase) {
          Button(action: onDismiss) {
            Image(systemName: "xmark")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(Color.white.opacity(0.45))
              .frame(width: 20, height: 20)
          }
          .buttonStyle(.plain)
          .help("Dismiss")
        }
      }

      switch phase {
      case .downloading(let progress):
        VStack(alignment: .leading, spacing: 5) {
          ProgressView(value: progress)
            .tint(.white)
          Text("Downloading \(Int((progress * 100).rounded()))%…")
            .font(.ottoDisplay(11.5))
            .foregroundStyle(Color.white.opacity(0.6))
        }
      case .preparing:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Preparing update…")
            .font(.ottoDisplay(12))
            .foregroundStyle(Color.white.opacity(0.7))
        }
      case .restarting:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Restarting Otto…")
            .font(.ottoDisplay(12))
            .foregroundStyle(Color.white.opacity(0.7))
        }
      case .failed(let message):
        HStack(spacing: 10) {
          Text(message)
            .font(.ottoDisplay(11.5))
            .foregroundStyle(Color(red: 0.96, green: 0.44, blue: 0.42))
            .lineLimit(2)
          Spacer(minLength: 4)
          Button("Retry", action: onUpdate)
            .buttonStyle(.plain)
            .font(.ottoDisplay(12).weight(.semibold))
            .foregroundStyle(Color(red: 0.08, green: 0.085, blue: 0.095))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 7))
        }
      case .idle, .checking, .upToDate:
        HStack {
          Spacer()
          Button("Update", action: onUpdate)
            .buttonStyle(.plain)
            .font(.ottoDisplay(12.5).weight(.semibold))
            .foregroundStyle(Color(red: 0.08, green: 0.085, blue: 0.095))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.95), in: RoundedRectangle(cornerRadius: 8))
        }
      }
    }
    .padding(14)
    .frame(width: 286)
    .background(
      Color(red: 0.11, green: 0.115, blue: 0.125).opacity(0.96),
      in: RoundedRectangle(cornerRadius: 13, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 13, style: .continuous)
        .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.36), radius: 22, y: 10)
    .preferredColorScheme(.dark)
  }
}

/// Dismissible bottom-left sidebar community card inspired by OpenBot's "Pull up a chair." card.
struct SidebarCommunityCardView: View {
  @AppStorage("otto.sidebar.communityCardDismissed") private var dismissed = false

  var body: some View {
    if !dismissed {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 7) {
          DiscordGlyph(size: 13, color: Color(red: 0.56, green: 0.62, blue: 0.99))
          Text("Join the Otto community")
            .font(.ottoDisplay(12.5).weight(.semibold))
            .foregroundStyle(.white)
          Spacer(minLength: 4)
          Button {
            dismissed = true
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 9.5, weight: .semibold))
              .foregroundStyle(Color.white.opacity(0.45))
              .frame(width: 18, height: 18)
          }
          .buttonStyle(.plain)
          .help("Dismiss")
        }

        Text("Swap agent setups, share feedback, and get release drops first.")
          .font(.ottoDisplay(11.5))
          .foregroundStyle(Color.white.opacity(0.55))
          .fixedSize(horizontal: false, vertical: true)

        Button {
          OttoCommunityLinks.openDiscord()
        } label: {
          HStack(spacing: 6) {
            DiscordGlyph(size: 12, color: .white)
            Text("Open Discord")
              .font(.ottoDisplay(12).weight(.semibold))
              .foregroundStyle(.white)
          }
          .frame(maxWidth: .infinity)
          .frame(height: 30)
          .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
          .overlay(
            RoundedRectangle(cornerRadius: 8)
              .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
          )
        }
        .buttonStyle(.plain)
      }
      .padding(12)
      .background(
        Color.white.opacity(0.04),
        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
      )
    }
  }
}
