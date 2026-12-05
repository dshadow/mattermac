import MattermacCore
import SwiftUI

struct MessageEditView: View {
  let composition: MessageComposition
  let post: MattermostPost
  /// Emoji picker sources; the emoji button is hidden without them.
  var reactions: ReactionSession? = nil
  var emoji: MessageEmojiStore? = nil
  @AppStorage("sendWithEnter") private var sendWithEnter = false
  @State private var text: String
  @State private var selection: Range<Int>?
  @State private var pendingCaret: Int?

  private var canSave: Bool {
    !composition.isBusy
      && MessageComposition.validation(text, maximum: composition.maximumLength) == nil
  }

  init(
    composition: MessageComposition, post: MattermostPost, reactions: ReactionSession? = nil,
    emoji: MessageEmojiStore? = nil
  ) {
    self.composition = composition
    self.post = post
    self.reactions = reactions
    self.emoji = emoji
    _text = State(initialValue: post.message)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Edit message").font(.headline)
      ComposerTextView(
        text: $text, sendWithEnter: sendWithEnter, submit: save,
        accessibilityName: "Edit message text",
        placeCaret: pendingCaret,
        caretChanged: { _, _ in pendingCaret = nil },
        selectionChanged: { selection = $0 }
      )
      .frame(minHeight: 160)
      .disabled(composition.isBusy)
      if let notice = composition.notice { Text(notice).foregroundStyle(.secondary) }
      if let error = MessageComposition.validation(text, maximum: composition.maximumLength) {
        Text(error).font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        if let reactions {
          EmojiInsertButton(session: reactions, emoji: emoji) { name in
            let length = (text as NSString).length
            let result = EmojiInsertion.insert(
              name, into: text, selection: selection ?? length..<length)
            pendingCaret = result.caret
            text = result.text
          }
          .disabled(composition.isBusy)
        }
        Spacer()
        Button("Cancel", role: .cancel) { composition.cancelEditing() }
          .disabled(composition.isBusy)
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
