import OttoModels
import SwiftUI

struct SidebarGroupHeaderView: View, Equatable {
  @Environment(\.ottoPalette) private var palette
  @Environment(\.ottoMotion) private var motion
  let title: String
  let collapsed: Bool
  let addHelp: String
  let toggleCollapse: () -> Void
  let addAction: () -> Void
  @State private var isHovered = false

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.title == rhs.title
      && lhs.collapsed == rhs.collapsed
      && lhs.addHelp == rhs.addHelp
  }

  var body: some View {
    HStack(spacing: 4) {
      Button(action: toggleCollapse) {
        HStack(spacing: 4) {
          Text(title.uppercased())
            .font(.ottoMicro)
            .tracking(2.2)
            .foregroundStyle(palette.muted)
          Image(systemName: "chevron.down")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(palette.muted)
            .rotationEffect(.degrees(collapsed ? -90 : 0))
            .opacity(isHovered || collapsed ? 1 : 0)
            .animation(motion.enter(.fast), value: collapsed)
            .animation(motion.fade, value: isHovered)
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(collapsed ? "Expand \(title)" : "Collapse \(title)")

      Button(action: addAction) {
        Image(systemName: "plus")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(palette.muted)
          .frame(width: 18, height: 18)
          .opacity(isHovered ? 1 : 0)
          .animation(motion.fade, value: isHovered)
          .contentShape(Rectangle())
      }
      .buttonStyle(.ottoChrome(cornerRadius: 5))
      .help(addHelp)
      .accessibilityLabel(addHelp)
    }
    .padding(.horizontal, 8)
    .frame(height: 26)
    .padding(.top, 12)
    .onHover { hovering in
      if isHovered != hovering { isHovered = hovering }
    }
  }
}

struct SidebarSessionRowView: View, Equatable {
  @Environment(\.ottoPalette) private var palette
  let node: OttoNode
  let active: Bool
  let preview: String
  let statusLabel: String
  let avatarSize: CGFloat
  let onSelect: () -> Void
  let onRename: () -> Void
  let onClear: () -> Void
  var canMoveUp: Bool = false
  var canMoveDown: Bool = false
  var onMoveUp: (() -> Void)? = nil
  var onMoveDown: (() -> Void)? = nil
  let onClose: () -> Void
  @State private var isHovered = false

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.node.id == rhs.node.id
      && lhs.node.displayName == rhs.node.displayName
      && lhs.node.declaredAgentProvider == rhs.node.declaredAgentProvider
      && lhs.node.status == rhs.node.status
      && lhs.active == rhs.active
      && lhs.preview == rhs.preview
      && lhs.statusLabel == rhs.statusLabel
      && lhs.avatarSize == rhs.avatarSize
      && lhs.canMoveUp == rhs.canMoveUp
      && lhs.canMoveDown == rhs.canMoveDown
  }

  var body: some View {
    HStack(spacing: 4) {
      Button(action: onSelect) {
        HStack(spacing: 8) {
          AgentProviderLogo(
            provider: node.declaredAgentProvider, size: 13,
            color: palette.paper.opacity(active ? 0.95 : 0.75)
          )
          .frame(width: avatarSize, height: avatarSize)
          .background(
            palette.paper.opacity(active ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 7))
          VStack(alignment: .leading, spacing: 2) {
            OttoWeightStableText(
              node.displayName, size: 13, active: active,
              activeColor: palette.paper, restingColor: palette.paper.opacity(0.86))
            Text(preview)
              .font(.ottoDisplay(11))
              .foregroundStyle(palette.muted)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          Spacer(minLength: 4)
          if !isHovered, node.status == .working || node.status == .starting {
            ProgressView().controlSize(.mini)
              .accessibilityLabel("Session running")
              .frame(width: 18, height: 18)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(preview.isEmpty ? statusLabel : preview)
      .accessibilityLabel("Open session \(node.displayName)")

      if isHovered {
        Button(action: onRename) {
          Image(systemName: "pencil")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(palette.muted)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Rename session")
        .accessibilityLabel("Rename session \(node.displayName)")

        Button(action: onClose) {
          Image(systemName: "xmark")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(palette.muted)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Close session")
        .accessibilityLabel("Close session \(node.displayName)")
      }
    }
    .padding(.horizontal, 7)
    .frame(height: 44)
    .contentShape(Rectangle())
    .ottoHoverItem("session:\(node.id)")
    .onHover { hovering in
      if isHovered != hovering { isHovered = hovering }
    }
    .contextMenu {
      Button("Rename session…", systemImage: "pencil", action: onRename)
      Button("Clear chat…", systemImage: "eraser", action: onClear)
      if let onMoveUp, let onMoveDown {
        Divider()
        Button("Move up", systemImage: "chevron.up", action: onMoveUp)
          .disabled(!canMoveUp)
        Button("Move down", systemImage: "chevron.down", action: onMoveDown)
          .disabled(!canMoveDown)
      }
      Divider()
      Button("Close session", systemImage: "xmark", role: .destructive, action: onClose)
    }
  }
}
