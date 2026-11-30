import MattermacCore
import SwiftUI

/// Sign Out with a confirmation that names unsent work when there is some.
struct SignOutButton: View {
  let session: AuthenticationSession
  @State private var confirming = false
  @State private var discardsUnsent = false

  var body: some View {
    Button("Sign Out…", role: .destructive) {
      discardsUnsent = session.logoutNeedsConfirmation
      confirming = true
    }
    .disabled(session.isBusy)
    .confirmationDialog(
      discardsUnsent ? "Discard unsent content and sign out?" : "Sign out?",
      isPresented: $confirming, titleVisibility: .visible
    ) {
      Button(discardsUnsent ? "Discard and Sign Out" : "Sign Out", role: .destructive) {
        // Unsent work saved while the dialog was open needs its own explicit discard.
        if !discardsUnsent, session.logoutNeedsConfirmation {
          discardsUnsent = true
          Task { confirming = true }
        } else {
          Task { await session.logout(discardUnsent: discardsUnsent) }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        discardsUnsent
          ? "This removes this account’s cache, drafts, pending messages and saved session. Downloaded files are kept."
          : "This removes this account’s cache and saved session. Downloaded files are kept."
      )
    }
  }
}
