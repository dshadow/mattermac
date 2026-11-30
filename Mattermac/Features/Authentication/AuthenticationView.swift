import MattermacCore
import SwiftUI

struct AuthenticationView: View {
  let session: AuthenticationSession
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    Group {
      switch session.phase {
      case .starting:
        ProgressView("Restoring session…")
      case .signedOut, .reauthenticationRequired:
        LoginView(session: session)
      case .verificationRequired, .cleanupRequired:
        VStack(spacing: 16) {
          Label(
            session.phase == .cleanupRequired ? "Finish signing out" : "Verify saved session",
            systemImage: "lock.shield"
          )
          .font(.title2)
          Text(session.message ?? "Checking your saved session…")
          if session.phase == .verificationRequired {
            Button("Retry") { Task { await session.restore() } }
              .disabled(session.isBusy)
          }
        }
      case .authenticated:
        if let realtime = session.realtime {
          WorkspaceView(
            realtime: realtime, user: session.user, serverAddress: session.serverAddress
          )
          .safeAreaInset(edge: .bottom) {
            if let message = session.message {
              Text(message).foregroundStyle(.secondary).padding(8)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .toolbar {
      // Signed-in accounts sign out from Settings; recovery screens keep it at hand.
      if ![.starting, .signedOut, .authenticated].contains(session.phase) {
        SignOutButton(session: session)
      }
      if session.isBusy { ProgressView().controlSize(.small) }
    }
    .task { await session.start() }
    .task(id: session.phase) {
      guard session.phase == .authenticated else { return }
      while !Task.isCancelled {
        await session.realtime?.storage?.maintain(
          activeChannelID: session.realtime?.synchronization.selectedChannelID)
        do { try await Task.sleep(for: .seconds(3_600)) } catch { return }
      }
    }
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      // Check periodically while active; returning from sleep also checks immediately.
      while !Task.isCancelled {
        await session.verify()
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
      }
    }
  }
}
