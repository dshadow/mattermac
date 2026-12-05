import AppKit
import MattermacCore
import SwiftUI
import UniformTypeIdentifiers

struct MessageComposerView: View {
  let composition: MessageComposition
  let channelID: String
  var rootID: String = ""
  /// Conversation posts searched when Up arrow in an empty composer edits the latest own message.
  var editablePosts: () -> [MattermostPost] = { [] }
  /// Emoji picker sources; the emoji button is hidden without them.
  var reactions: ReactionSession? = nil
  var emoji: MessageEmojiStore? = nil
  @AppStorage("sendWithEnter") private var sendWithEnter = false
  @State private var retryID: UUID?
  @State private var choosingFiles = false
  /// True only when a draft save outlasts a short grace period, so fast saves never flash.
  @State private var showsSaving = false

  @State private var selectedSuggestion = 0
  /// Caret for the next programmatic text change, such as an accepted mention.
  @State private var pendingCaret: Int?
  /// Last editor selection; the picker popover takes focus, so inserts reuse it.
  @State private var selection: Range<Int>?

  private var endSelection: Range<Int> {
    let length = (composition.text as NSString).length
    return length..<length
  }

  private var available: Bool {
    composition.channelID == channelID && composition.rootID == rootID
      && !composition.isLoading && !composition.isBusy
  }

  /// Suggestions answering the current text only; stale lists never flash under new input.
  /// Commands own the first line, so they win over mentions.
  private var suggestions: [SuggestionItem] {
    guard available else { return [] }
    if composition.commands.input == composition.text, !composition.commands.suggestions.isEmpty {
      return composition.commands.suggestions.map {
        SuggestionItem(
          id: "c:" + $0.id, title: $0.suggestion.isEmpty ? $0.complete : $0.suggestion,
          hint: $0.hint, detail: $0.description)
      }
    }
    guard composition.mentions.input == composition.text else { return [] }
    return composition.mentions.suggestions.map {
      SuggestionItem(id: "m:" + $0.id, title: "@" + $0.username, hint: $0.name, detail: $0.detail)
    }
  }

  private var showsCommands: Bool {
    composition.commands.input == composition.text && !composition.commands.suggestions.isEmpty
  }

  private var suggestionIndex: Int {
    min(max(selectedSuggestion, 0), max(suggestions.count - 1, 0))
  }

  private func moveSuggestion(_ offset: Int) {
    let count = suggestions.count
    guard count > 0 else { return }
    selectedSuggestion = (suggestionIndex + offset + count) % count
  }

  private func accept(_ index: Int) {
    if showsCommands {
      guard composition.commands.suggestions.indices.contains(index) else { return }
      let suggestion = composition.commands.suggestions[index]
      // Re-accepting a finished command closes the list so Return can run it.
      if suggestion.insertion == composition.text {
        composition.commands.dismiss()
      } else {
        composition.updateText(suggestion.insertion)
      }
    } else {
      guard composition.mentions.suggestions.indices.contains(index) else { return }
      pendingCaret = composition.acceptMention(composition.mentions.suggestions[index])
    }
  }

  private func dismissSuggestions() {
    if showsCommands { composition.commands.dismiss() } else { composition.mentions.dismiss() }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let notice = composition.notice {
        HStack {
          Text(notice).font(.caption).foregroundStyle(.secondary)
          Button("Retry saving") { composition.updateText(composition.text) }
        }
      }
      if !composition.fileIDs.isEmpty {
        ForEach(composition.fileIDs, id: \.self) { id in
          HStack {
            AttachmentView(id: id, session: composition.attachments)
            Button("Remove", systemImage: "xmark") { composition.removeAttachment(id) }
              .labelStyle(.iconOnly).disabled(!available)
          }
        }
      }
      if composition.isUploading {
        HStack {
          ProgressView("Uploading…", value: composition.uploadProgress ?? 0)
          Button("Cancel upload") { composition.cancelUpload() }
        }
      }
      if let notice = composition.uploadNotice {
        Text(notice).font(.caption).foregroundStyle(.secondary)
      }
      if !composition.pending.isEmpty {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(composition.pending) { message in
              HStack(alignment: .top) {
                Text(message.message).lineLimit(3).textSelection(.enabled)
                Spacer()
                if message.state == .sending {
                  ProgressView("Sending…").controlSize(.small)
                } else {
                  Text(message.state == .failed ? "Not sent" : "Delivery unconfirmed")
                    .font(.caption).foregroundStyle(.secondary)
                  Button(message.state == .failed ? "Retry" : "Check before retry") {
                    Task {
                      await composition.retry(message.id)
                      if composition.pending.contains(where: {
                        $0.id == message.id && $0.state == .outcomeUnknown
                      }) {
                        retryID = message.id
                      }
                    }
                  }
                  .disabled(!available)
                }
              }
            }
          }
        }
        .frame(maxHeight: 120)
        Button("Check delivery") { Task { await composition.reconcile() } }
          .disabled(!available)
      }
      if let response = composition.commandResponse {
        CommandResponseBanner(response: response) { composition.dismissCommandResponse() }
      }
      ComposerTextView(
        text: Binding(get: { composition.text }, set: { composition.updateText($0) }),
        sendWithEnter: sendWithEnter,
        submit: { Task { await composition.send() } }, pasteImage: { composition.pasteImage($0) },
        uploadFiles: { composition.upload($0) },
        accessibilityName: rootID.isEmpty ? "Channel message text" : "Thread reply text",
        completion: suggestions.isEmpty
          ? nil
          : ComposerCompletion(
            move: { moveSuggestion($0) }, accept: { accept(suggestionIndex) },
            cancel: dismissSuggestions),
        editLatest: { available && composition.beginEditingLatest(in: editablePosts()) },
        placeCaret: pendingCaret,
        caretChanged: { text, caret in
          pendingCaret = nil
          composition.updateMentions(text, caret: caret)
        },
        selectionChanged: { selection = $0 }
      )
      .frame(height: 80)
      .background { ChatColorFill(.bubble, in: RoundedRectangle(cornerRadius: 10)) }
      .overlay(alignment: .topLeading) {
        if !suggestions.isEmpty {
          SuggestionList(
            items: suggestions, selection: suggestionIndex,
            label: showsCommands ? "Slash command suggestions" : "Mention suggestions",
            choose: { selectedSuggestion = $0 },
            accept: { accept($0) }
          )
          .alignmentGuide(.top) { $0[.bottom] + 4 }
        }
      }
      .zIndex(1)
      .onChange(of: suggestions) { selectedSuggestion = 0 }
      .disabled(!available)
      .accessibilityLabel(rootID.isEmpty ? "Channel message text" : "Thread reply text")
      HStack {
        Button("Attach files…", systemImage: "paperclip") { choosingFiles = true }
          .labelStyle(.iconOnly).help("Attach files")
          .disabled(!available || composition.isUploading)
        if let reactions {
          EmojiInsertButton(session: reactions, emoji: emoji) { name in
            let result = EmojiInsertion.insert(
              name, into: composition.text, selection: selection ?? endSelection)
            pendingCaret = result.caret
            composition.updateText(result.text)
          }
          .disabled(!available)
        }
        Text(
          showsSaving
            ? "Saving draft…"
            : (sendWithEnter ? "Return sends messages" : "Command+Return sends messages")
        )
        .font(.caption).foregroundStyle(.secondary)
        .task(id: composition.isSaving) {
          guard composition.isSaving else {
            showsSaving = false
            return
          }
          do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
          showsSaving = composition.isSaving
        }
        Spacer()
        Button("Send") { Task { await composition.send() } }
          .help("Send message (Command+Return while editing)")
          .disabled(
            !available
              || MessageComposition.validation(
                composition.text, maximum: composition.maximumLength,
                fileIDs: composition.fileIDs) != nil
              || composition.isUploading
          )
      }
    }
    .padding()
    .fileImporter(
      isPresented: $choosingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true
    ) {
      if case .success(let urls) = $0 { composition.upload(urls) }
    }
    .dropDestination(for: URL.self) { urls, _ in
      guard available, !composition.isUploading else { return false }
      composition.upload(urls)
      return true
    }
    .task(id: "\(channelID)/\(rootID)") {
      await composition.selectChannel(channelID, rootID: rootID)
    }
    .alert(
      "Delivery is unconfirmed",
      isPresented: Binding(
        get: { retryID != nil }, set: { if !$0 { retryID = nil } }
      )
    ) {
      Button("Cancel", role: .cancel) { retryID = nil }
      Button("Retry anyway") {
        guard let id = retryID else { return }
        retryID = nil
        Task { await composition.retry(id, acknowledgeDuplicateRisk: true) }
      }
    } message: {
      Text(
        "The server may already have accepted this message. Recent history did not confirm it. Retrying can create a duplicate. Check the conversation before continuing."
      )
    }
  }
}

/// NSTextView supplies multiline editing, IME composition and native clipboard/menu behavior.
struct ComposerTextView: NSViewRepresentable {
  @Binding var text: String
  let sendWithEnter: Bool
  let submit: () -> Void
  var pasteImage: (Data) -> Void = { _ in }
  var uploadFiles: ([URL]) -> Void = { _ in }
  var accessibilityName = "Message text"
  var completion: ComposerCompletion? = nil
  /// Up arrow in an empty editor; returns true when it opened a message for editing.
  var editLatest: () -> Bool = { false }
  /// Caret applied when `text` is replaced from outside; nil puts it at the end.
  var placeCaret: Int? = nil
  /// Editor text and UTF-16 caret after every edit or selection change.
  var caretChanged: (String, Int) -> Void = { _, _ in }
  /// UTF-16 selection after every edit or selection change, for inserts from outside the editor.
  var selectionChanged: (Range<Int>) -> Void = { _ in }
  @Environment(\.isEnabled) private var isEnabled

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    // SwiftUI draws the rounded field so the conversation background shows around it.
    scroll.drawsBackground = false
    let editor = AttachmentTextView()
    editor.isVerticallyResizable = true
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    scroll.documentView = editor
    editor.pasteImage = pasteImage
    editor.uploadFiles = uploadFiles
    editor.registerForDraggedTypes([.fileURL])
    editor.isRichText = false
    editor.drawsBackground = false
    editor.textColor = .textColor
    editor.insertionPointColor = .textColor
    editor.submit = submit
    editor.completion = completion
    editor.editLatest = editLatest
    editor.sendWithEnter = sendWithEnter
    editor.isContinuousSpellCheckingEnabled = true
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.font = .preferredFont(forTextStyle: .body)
    editor.textContainerInset = NSSize(width: 6, height: 6)
    editor.delegate = context.coordinator
    editor.setAccessibilityLabel(accessibilityName)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let editor = scroll.documentView as? NSTextView else { return }
    if editor.string != text {
      editor.string = text
      let length = (text as NSString).length
      editor.setSelectedRange(NSRange(location: min(placeCaret ?? length, length), length: 0))
    }
    editor.isEditable = isEnabled
    editor.setAccessibilityLabel(accessibilityName)
    (editor as? AttachmentTextView)?.pasteImage = pasteImage
    (editor as? AttachmentTextView)?.uploadFiles = uploadFiles
    (editor as? AttachmentTextView)?.submit = submit
    (editor as? AttachmentTextView)?.completion = completion
    (editor as? AttachmentTextView)?.editLatest = editLatest
    (editor as? AttachmentTextView)?.sendWithEnter = sendWithEnter
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ComposerTextView
    init(_ parent: ComposerTextView) { self.parent = parent }
    func textDidChange(_ notification: Notification) {
      guard let editor = notification.object as? NSTextView else { return }
      parent.text = editor.string
      reportCaret(editor)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let editor = notification.object as? NSTextView else { return }
      reportCaret(editor)
    }

    /// Deferred: selection also changes while SwiftUI updates the view, where state is read-only.
    private func reportCaret(_ editor: NSTextView) {
      guard !editor.hasMarkedText() else { return }
      let range = editor.selectedRange()
      let text = editor.string
      let caret = range.length == 0 ? range.location : -1
      let report = parent.caretChanged
      let select = parent.selectionChanged
      Task {
        report(text, caret)
        select(range.location..<(range.location + range.length))
      }
    }
  }
}

/// Keep ordinary text paste/IME behavior; intercept only native image representations.
final class AttachmentTextView: NSTextView {
  var submit: () -> Void = {}
  var completion: ComposerCompletion?
  var editLatest: () -> Bool = { false }
  var sendWithEnter = false
  var pasteImage: (Data) -> Void = { _ in }
  var uploadFiles: ([URL]) -> Void = { _ in }
  var imagePasteboard = NSPasteboard.general

  // Route send shortcuts to the first responder, never another visible composer.
  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad, .function])
    if let completion, isEditable, !hasMarkedText(), modifiers.isEmpty,
      completion.handle(keyCode: event.keyCode)
    {
      return
    }
    // Up arrow in an empty composer edits the latest own message, like Mattermost.
    if event.keyCode == 126, modifiers.isEmpty, isEditable, !hasMarkedText(), string.isEmpty,
      editLatest()
    {
      return
    }
    if event.charactersIgnoringModifiers == "\r",
      modifiers == .command || (sendWithEnter && modifiers.isEmpty && !hasMarkedText())
    {
      if isEditable, !hasMarkedText() { submit() }
      return
    }
    super.keyDown(with: event)
  }
  override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
    [.png, .tiff] + super.readablePasteboardTypes
  }
  override func paste(_ sender: Any?) {
    guard isEditable else { return }
    let board = imagePasteboard
    if let type = board.availableType(from: [.png, .tiff]), let data = board.data(forType: type) {
      pasteImage(data)
    } else {
      super.paste(sender)
    }
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    if isEditable, sender.draggingPasteboard.availableType(from: [.fileURL]) != nil { return .copy }
    return super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    if isEditable, sender.draggingPasteboard.availableType(from: [.fileURL]) != nil { return .copy }
    return super.draggingUpdated(sender)
  }

  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    if sender.draggingPasteboard.availableType(from: [.fileURL]) != nil { return isEditable }
    return super.prepareForDragOperation(sender)
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard isEditable else { return false }
    if let urls = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
    {
      uploadFiles(urls)
      return true
    }
    return super.performDragOperation(sender)
  }
}

/// Opens the emoji picker for message text; the editor inserts the chosen `:name:` shortcode.
struct EmojiInsertButton: View {
  let session: ReactionSession
  let emoji: MessageEmojiStore?
  let insert: (String) -> Void
  @State private var picking = false

  var body: some View {
    Button("Insert emoji", systemImage: "face.smiling") { picking = true }
      .labelStyle(.iconOnly).help("Insert emoji")
      .popover(isPresented: $picking) {
        ReactionPickerView(session: session, emoji: emoji, title: "Insert emoji") { name in
          picking = false
          insert(name)
        }
      }
  }
}

/// Keyboard routing for a visible suggestion list. Only plain keys are taken; shortcuts still send.
struct ComposerCompletion {
  let move: (Int) -> Void
  let accept: () -> Void
  let cancel: () -> Void

  func handle(keyCode: UInt16) -> Bool {
    switch keyCode {
    case 125: move(1)  // Down arrow
    case 126: move(-1)  // Up arrow
    case 36, 48, 76: accept()  // Return, Tab, keypad Enter
    case 53: cancel()  // Escape
    default: return false
    }
    return true
  }
}
