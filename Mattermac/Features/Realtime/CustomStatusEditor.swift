import MattermacCore
import SwiftUI

/// Mattermost-style custom status editor: emoji, message, suggestions and "Clear after".
struct CustomStatusEditor: View {
  let status: StatusSession
  let reactions: ReactionSession
  let emoji: MessageEmojiStore
  @Environment(\.dismiss) private var dismiss
  @State private var emojiName = ""
  @State private var text = ""
  @State private var duration: CustomStatusDuration = .today
  @State private var customDate = Date().addingTimeInterval(60 * 60)
  @State private var picking = false
  @State private var loaded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Set a Custom Status").font(.title3.bold())
      HStack(spacing: 8) {
        Button {
          picking = true
        } label: {
          Group {
            if emojiName.isEmpty {
              Image(systemName: "face.smiling").font(.system(size: 18))
                .foregroundStyle(.secondary)
            } else {
              ReactionEmojiView(name: emojiName, store: emoji, size: 20)
            }
          }
          .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .help("Choose emoji")
        .accessibilityLabel("Choose emoji")
        .popover(isPresented: $picking) {
          ReactionPickerView(session: reactions, emoji: emoji) { name in
            emojiName = name
            picking = false
          }
        }
        TextField("What’s your status?", text: $text)
          .textFieldStyle(.roundedBorder)
          .onChange(of: text) { _, value in
            if value.count > CustomStatus.textLimit {
              text = String(value.prefix(CustomStatus.textLimit))
            }
          }
        if !text.isEmpty || !emojiName.isEmpty {
          Button("Clear", systemImage: "xmark.circle.fill") {
            text = ""
            emojiName = ""
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
        }
      }
      if text.isEmpty && emojiName.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          Text("Suggestions").font(.caption).foregroundStyle(.secondary)
          ForEach(CustomStatusSuggestion.defaults) { suggestion in
            Button {
              emojiName = suggestion.emoji
              text = suggestion.text
              duration = suggestion.duration
            } label: {
              HStack(spacing: 8) {
                ReactionEmojiView(name: suggestion.emoji, store: emoji, size: 16)
                  .frame(width: 22)
                Text(suggestion.text)
                Text("– \(suggestion.duration.title)").foregroundStyle(.secondary)
                Spacer()
              }
              .contentShape(Rectangle())
              .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
          }
        }
      }
      Form {
        Picker("Clear after", selection: $duration) {
          ForEach(CustomStatusDuration.allCases) { Text($0.title).tag($0) }
        }
        if duration == .dateAndTime {
          DatePicker(
            "Date and time", selection: $customDate, in: Date()...,
            displayedComponents: [.date, .hourAndMinute])
        } else if let ends = duration.expiry() {
          LabeledContent("Clears", value: StatusExpiryText.until(ends))
        }
      }
      .formStyle(.columns)
      if let notice = status.notice {
        Text(notice).foregroundStyle(.red).font(.callout)
      }
      HStack {
        if status.visibleCustomStatus != nil {
          Button("Clear Status", role: .destructive) {
            Task {
              await status.clearCustomStatus()
              if status.notice == nil { dismiss() }
            }
          }
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("Set Status") { save() }
          .keyboardShortcut(.defaultAction)
          .disabled(draft == nil || status.isSaving)
      }
    }
    .padding(20)
    .frame(width: 420)
    .disabled(status.isSaving)
    .onAppear(perform: load)
  }

  /// Nil while empty or when the chosen time is already past.
  private var draft: CustomStatus? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || !emojiName.isEmpty else { return nil }
    let ends = duration.expiry(custom: customDate)
    if duration != .dontClear, ends == nil { return nil }
    return CustomStatus(
      emoji: emojiName.isEmpty ? "speech_balloon" : emojiName, text: trimmed,
      duration: duration, expiresAt: ends)
  }

  private func load() {
    guard !loaded else { return }
    loaded = true
    guard let current = status.visibleCustomStatus else { return }
    emojiName = current.emoji
    text = current.text
    duration = current.duration
    if let ends = current.expiresAt, current.duration == .dateAndTime { customDate = ends }
  }

  private func save() {
    // Relative durations are measured from the moment the user confirms.
    guard let draft else { return }
    Task {
      await status.setCustomStatus(draft)
      if status.notice == nil { dismiss() }
    }
  }
}
