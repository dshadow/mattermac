import MattermacCore
import SwiftUI

extension UserAvailability {
  var title: String {
    switch self {
    case .online: "Online"
    case .away: "Away"
    case .dnd: "Do Not Disturb"
    case .offline: "Offline"
    }
  }

  var summary: String {
    switch self {
    case .online: "Shown as available to others"
    case .away: "Shown as away from your computer"
    case .dnd: "Pauses desktop notifications"
    case .offline: "Appear offline to others"
    }
  }

  var symbol: String {
    switch self {
    case .online: "checkmark.circle.fill"
    case .away: "clock.fill"
    case .dnd: "minus.circle.fill"
    case .offline: "circle.dotted"
    }
  }

  var color: Color {
    switch self {
    case .online: .green
    case .away: .orange
    case .dnd: .red
    case .offline: .secondary
    }
  }
}

/// Sidebar account block: profile picture with a status badge, and the status menu below it.
struct AccountStatusView: View {
  let realtime: RealtimeSession
  let user: MattermostUser?
  @State private var editingCustomStatus = false

  private var status: StatusSession { realtime.status }

  var body: some View {
    HStack(spacing: 8) {
      AccountAvatarView(realtime: realtime, userID: user?.id, size: 26)
        .overlay(alignment: .bottomTrailing) {
          if let availability = status.availability {
            Image(systemName: availability.symbol)
              .font(.system(size: 9, weight: .bold))
              .foregroundStyle(.white, availability.color)
              .symbolRenderingMode(.palette)
              .background(Circle().fill(.background).padding(-1))
              .offset(x: 3, y: 3)
              .accessibilityHidden(true)
          }
        }
        .help(user.map { "@\($0.username)" } ?? "Signed in")
        .accessibilityLabel(user.map { "Signed in as \($0.username)" } ?? "Signed in")
      statusMenu
    }
    .padding(.horizontal, 4)
    .sheet(isPresented: $editingCustomStatus) {
      CustomStatusEditor(
        status: status, reactions: realtime.reactions, emoji: realtime.messageEmoji)
    }
  }

  private var statusMenu: some View {
    Menu {
      if let custom = status.visibleCustomStatus {
        Section("Custom Status") {
          Button {
            editingCustomStatus = true
          } label: {
            Text(customTitle(custom))
            if let ends = custom.expiresAt { Text(StatusExpiryText.until(ends)) }
          }
          Button("Clear Custom Status", systemImage: "xmark.circle") {
            Task { await status.clearCustomStatus() }
          }
        }
      } else {
        Button("Set a Custom Status…", systemImage: "face.smiling") {
          editingCustomStatus = true
        }
      }
      Section("Status") {
        availabilityItem(.online)
        availabilityItem(.away)
        Menu {
          ForEach(DoNotDisturbDuration.allCases) { duration in
            Button(duration.title) {
              Task { await status.setAvailability(.dnd, dndEnds: duration.expiry()) }
            }
          }
        } label: {
          statusLabel(.dnd, detail: dndDetail)
        }
        availabilityItem(.offline)
      }
    } label: {
      menuLabel
    }
    .menuStyle(.button)
    .buttonStyle(.borderless)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(status.isSaving || realtime.state != .connected)
    .help(helpText)
    .accessibilityLabel("Status: \(helpText)")
  }

  private var menuLabel: some View {
    HStack(spacing: 5) {
      if let custom = status.visibleCustomStatus, !custom.emoji.isEmpty {
        ReactionEmojiView(name: custom.emoji, store: realtime.messageEmoji, size: 14)
      } else if let availability = status.availability {
        Image(systemName: availability.symbol)
          .symbolRenderingMode(.palette)
          .foregroundStyle(availability.color)
      } else {
        Image(systemName: "circle.dashed").foregroundStyle(.secondary)
      }
      Text(labelText)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: 200, alignment: .leading)
      Image(systemName: "chevron.down")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .contentShape(Capsule())
  }

  /// Custom status text when set, otherwise the availability name.
  private var labelText: String {
    if let custom = status.visibleCustomStatus, !custom.text.isEmpty { return custom.text }
    return status.availability?.title ?? "Status"
  }

  private func availabilityItem(_ availability: UserAvailability) -> some View {
    Toggle(
      isOn: Binding(
        get: { status.availability == availability },
        set: { _ in Task { await status.setAvailability(availability) } })
    ) {
      statusLabel(availability, detail: availability.summary)
    }
  }

  private func statusLabel(_ availability: UserAvailability, detail: String) -> some View {
    Label {
      Text(availability.title)
      Text(detail)
    } icon: {
      Image(systemName: availability.symbol)
        .symbolRenderingMode(.palette)
        .foregroundStyle(availability.color)
    }
  }

  private var dndDetail: String {
    guard status.availability == .dnd else { return UserAvailability.dnd.summary }
    return status.dndEnds.map { StatusExpiryText.until($0) } ?? "On until you turn it off"
  }

  private func customTitle(_ custom: CustomStatus) -> String {
    let glyph = custom.emoji.isEmpty ? "" : (MessageInline.glyph(named: custom.emoji) ?? "")
    let text = custom.text.isEmpty ? "Custom status" : custom.text
    return glyph.isEmpty ? text : "\(glyph) \(text)"
  }

  private var helpText: String {
    var parts = [status.availability?.title ?? "Unknown"]
    if let custom = status.visibleCustomStatus, !custom.text.isEmpty { parts.append(custom.text) }
    return parts.joined(separator: " · ")
  }
}
