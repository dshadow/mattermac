import MattermacCore
import SwiftUI

struct MessageEditView: View {
  let composition: MessageComposition
  let post: MattermostPost
  @State private var text: String

  init(composition: MessageComposition, post: MattermostPost) {
    self.composition = composition
    self.post = post
    _text = State(initialValue: post.message)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Edit message").font(.headline)
      TextEditor(text: $text).frame(minHeight: 160)
        .disabled(composition.isBusy)
      if let notice = composition.notice { Text(notice).foregroundStyle(.secondary) }
      if let error = MessageComposition.validation(text, maximum: composition.maximumLength) {
        Text(error).font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        Button("Cancel", role: .cancel) { composition.cancelEditing() }
          .disabled(composition.isBusy)
        Spacer()
        Button("Save") { Task { _ = await composition.edit(post, message: text) } }
          .keyboardShortcut(.defaultAction)
          .disabled(
            composition.isBusy
              || MessageComposition.validation(
                text, maximum: composition.maximumLength) != nil
          )
      }
    }
    .padding().frame(width: 500)
    .interactiveDismissDisabled(composition.isBusy)
  }
}
