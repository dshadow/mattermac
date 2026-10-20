import MattermacCore
import SwiftUI

struct MessageEditView: View {
  let composition: MessageComposition
  let post: MattermostPost
  @AppStorage("sendWithEnter") private var sendWithEnter = false
  @State private var text: String

  private var canSave: Bool {
    !composition.isBusy
      && MessageComposition.validation(text, maximum: composition.maximumLength) == nil
  }

  init(composition: MessageComposition, post: MattermostPost) {
    self.composition = composition
    self.post = post
    _text = State(initialValue: post.message)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Edit message").font(.headline)
      ComposerTextView(
        text: $text, sendWithEnter: sendWithEnter, submit: save,
        accessibilityName: "Edit message text"
      )
      .frame(minHeight: 160)
      .disabled(composition.isBusy)
      if let notice = composition.notice { Text(notice).foregroundStyle(.secondary) }
      if let error = MessageComposition.validation(text, maximum: composition.maximumLength) {
        Text(error).font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        Button("Cancel", role: .cancel) { composition.cancelEditing() }
          .disabled(composition.isBusy)
        Spacer()
        Button("Save", action: save)
          .help(sendWithEnter ? "Save message (Return)" : "Save message (Command+Return)")
          .disabled(!canSave)
      }
    }
    .padding().frame(width: 500)
    .interactiveDismissDisabled(composition.isBusy)
  }

  private func save() {
    guard canSave else { return }
    Task { _ = await composition.edit(post, message: text) }
  }
}
