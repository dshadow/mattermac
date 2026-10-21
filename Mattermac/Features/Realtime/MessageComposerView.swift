import AppKit
import MattermacCore
import SwiftUI
import UniformTypeIdentifiers

struct MessageComposerView: View {
  let composition: MessageComposition
  let channelID: String
  var rootID: String = ""
  @AppStorage("sendWithEnter") private var sendWithEnter = false
  @State private var retryID: UUID?
  @State private var choosingFiles = false

  private var available: Bool {
    composition.channelID == channelID && composition.rootID == rootID
      && !composition.isLoading && !composition.isBusy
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
      ComposerTextView(
        text: Binding(get: { composition.text }, set: { composition.updateText($0) }),
        sendWithEnter: sendWithEnter,
        submit: { Task { await composition.send() } }, pasteImage: { composition.pasteImage($0) },
        uploadFiles: { composition.upload($0) },
        accessibilityName: rootID.isEmpty ? "Channel message text" : "Thread reply text"
      )
      .frame(height: 80)
      .disabled(!available)
      .accessibilityLabel(rootID.isEmpty ? "Channel message text" : "Thread reply text")
      HStack {
        Button("Attach files…", systemImage: "paperclip") { choosingFiles = true }
          .disabled(!available || composition.isUploading)
        Text(
          composition.isSaving
            ? "Saving draft…"
            : (sendWithEnter ? "Return sends messages" : "Command+Return sends messages")
        )
        .font(.caption).foregroundStyle(.secondary)
        if let limit = composition.maximumLength {
          Text("\(composition.text.unicodeScalars.count)/\(limit)")
            .font(.caption).foregroundStyle(
              composition.text.unicodeScalars.count > limit ? Color.red : Color.secondary)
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
  @Environment(\.isEnabled) private var isEnabled

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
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
    if editor.string != text { editor.string = text }
    editor.isEditable = isEnabled
    editor.setAccessibilityLabel(accessibilityName)
    (editor as? AttachmentTextView)?.pasteImage = pasteImage
    (editor as? AttachmentTextView)?.uploadFiles = uploadFiles
    (editor as? AttachmentTextView)?.submit = submit
    (editor as? AttachmentTextView)?.sendWithEnter = sendWithEnter
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ComposerTextView
    init(_ parent: ComposerTextView) { self.parent = parent }
    func textDidChange(_ notification: Notification) {
      guard let editor = notification.object as? NSTextView else { return }
      parent.text = editor.string
    }
  }
}

/// Keep ordinary text paste/IME behavior; intercept only native image representations.
final class AttachmentTextView: NSTextView {
  var submit: () -> Void = {}
  var sendWithEnter = false
  var pasteImage: (Data) -> Void = { _ in }
  var uploadFiles: ([URL]) -> Void = { _ in }
  var imagePasteboard = NSPasteboard.general

  // Route send shortcuts to the first responder, never another visible composer.
  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad, .function])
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
