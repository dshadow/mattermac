import SwiftUI

/// Cancel and confirm buttons shared by the team sheets.
struct SheetButtons: View {
  let confirm: String
  let busy: Bool
  let disabled: Bool
  let action: () async -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    HStack {
      if busy { ProgressView().controlSize(.small) }
      Spacer()
      Button("Cancel", role: .cancel) { dismiss() }
        .keyboardShortcut(.cancelAction)
      Button(confirm) { Task { await action() } }
        .keyboardShortcut(.defaultAction)
        .disabled(disabled || busy)
    }
    .padding()
  }
}
