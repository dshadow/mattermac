import MattermacCore
import SwiftUI

struct ChannelSettingsView: View {
  let session: ChannelSettingsSession
  let channel: MattermostChannel
  @Environment(\.dismiss) private var dismiss
  @State private var displayName: String
  @State private var header: String
  @State private var isPrivate: Bool

  init(session: ChannelSettingsSession, channel: MattermostChannel) {
    self.session = session
    self.channel = channel
    _displayName = State(initialValue: channel.displayName)
    _header = State(initialValue: channel.header ?? "")
    _isPrivate = State(initialValue: channel.type == "P")
  }

  private var trimmedName: String {
    displayName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var hasChanges: Bool {
    trimmedName != channel.displayName || header != (channel.header ?? "")
      || isPrivate != (channel.type == "P")
  }

  private var isValid: Bool {
    !trimmedName.isEmpty && trimmedName.count <= MattermostAPIClient.channelDisplayNameLimit
      && header.count <= MattermostAPIClient.channelHeaderLimit
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Channel Settings").font(.title2)
      VStack(alignment: .leading, spacing: 6) {
        Text("Name").font(.headline)
        TextField("Channel name", text: $displayName)
          .textFieldStyle(.roundedBorder)
        counter(trimmedName.count, limit: MattermostAPIClient.channelDisplayNameLimit)
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("Header").font(.headline)
        TextEditor(text: $header)
          .font(.body)
          .frame(minHeight: 90, maxHeight: 160)
          .scrollContentBackground(.hidden)
          .padding(4)
          .background(.background, in: RoundedRectangle(cornerRadius: 6))
          .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
          .accessibilityLabel("Channel header")
        HStack {
          Text("Markdown is supported.").font(.caption).foregroundStyle(.secondary)
          Spacer()
          counter(header.count, limit: MattermostAPIClient.channelHeaderLimit)
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        Toggle("Private channel", isOn: $isPrivate)
          .toggleStyle(.switch)
          .disabled(!session.canManage || session.isLoading)
        Text(privacyNote).font(.caption).foregroundStyle(.secondary)
      }
      if let message = session.message {
        Text(message).foregroundStyle(.red).accessibilityLabel(message)
      }
      Spacer(minLength: 0)
      HStack {
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
          .disabled(session.isSaving)
        Spacer()
        if session.isSaving { ProgressView().controlSize(.small) }
        Button("Save") {
          Task {
            if await session.save(
              channel, displayName: displayName, header: header, isPrivate: isPrivate)
            {
              dismiss()
            }
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!hasChanges || !isValid || session.isSaving || session.isLoading)
      }
    }
    .padding(20)
    .frame(width: 480, height: 460)
    .task(id: channel.id) { await session.load(channelID: channel.id) }
    .onDisappear { session.close() }
    .interactiveDismissDisabled(session.isSaving)
  }

  private var privacyNote: String {
    if session.isLoading { return "Checking your permissions…" }
    if !session.canManage { return "Only channel admins can change channel privacy." }
    return isPrivate
      ? "Only invited members can see and join this channel."
      : "Anyone on the team can find and join this channel."
  }

  private func counter(_ count: Int, limit: Int) -> some View {
    Text("\(count)/\(limit)")
      .font(.caption.monospacedDigit())
      .foregroundStyle(count > limit ? .red : .secondary)
  }
}
