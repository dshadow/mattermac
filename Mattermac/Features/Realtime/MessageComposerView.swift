import AppKit
import MattermacCore
import SwiftUI

struct MessageComposerView: View {
  let composition: MessageComposition
  let channelID: String
  var rootID: String = ""
  @AppStorage("sendWithEnter") private var sendWithEnter = true
  @State private var retryID: UUID?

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
        submit: { Task { await composition.send() } }
      )
      .frame(height: 80)
      .disabled(!available)
      .accessibilityLabel("Message text")
      HStack {
        Text(composition.isSaving ? "Saving draft…" : "Shift+Return inserts a new line")
          .font(.caption).foregroundStyle(.secondary)
        if let limit = composition.maximumLength {
          Text("\(composition.text.unicodeScalars.count)/\(limit)")
            .font(.caption).foregroundStyle(
              composition.text.unicodeScalars.count > limit ? Color.red : Color.secondary)
        }
        Spacer()
        Button("Send") { Task { await composition.send() } }
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(
            !available
              || MessageComposition.validation(
                composition.text, maximum: composition.maximumLength) != nil
          )
      }
    }
    .padding()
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
  @Environment(\.isEnabled) private var isEnabled

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    guard let editor = scroll.documentView as? NSTextView else { return scroll }
    editor.isRichText = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.font = .preferredFont(forTextStyle: .body)
    editor.textContainerInset = NSSize(width: 6, height: 6)
    editor.delegate = context.coordinator
    editor.setAccessibilityLabel("Message text")
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let editor = scroll.documentView as? NSTextView else { return }
    if editor.string != text { editor.string = text }
    editor.isEditable = isEnabled
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ComposerTextView
    init(_ parent: ComposerTextView) { self.parent = parent }
    func textDidChange(_ notification: Notification) {
      guard let editor = notification.object as? NSTextView else { return }
      parent.text = editor.string
    }
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      guard commandSelector == #selector(NSResponder.insertNewline(_:)),
        !textView.hasMarkedText(), let event = NSApp.currentEvent
      else { return false }
      let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      if modifiers.contains(.shift) { return false }
      if modifiers.contains(.command) || (parent.sendWithEnter && modifiers.isEmpty) {
        parent.submit()
        return true
      }
      return false
    }
  }
}
