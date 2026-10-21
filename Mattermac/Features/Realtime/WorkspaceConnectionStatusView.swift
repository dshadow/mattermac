import MattermacCore
import SwiftUI

/// Keep loading/error observation out of the sidebar's view body.
struct WorkspaceConnectionStatusView: View {
  let realtime: RealtimeSession
  let serverAddress: String

  var body: some View {
    HStack {
      if realtime.isLoadingNavigation { ProgressView().controlSize(.mini) }
      Text(realtime.state.rawValue)
      Spacer()
      if let message = realtime.connectionMessage ?? realtime.readStateMessage ?? realtime
        .navigationMessage ?? realtime
        .cacheMessage
        ?? realtime.storage?.notice
      {
        Text(message).lineLimit(2)
      }
      Spacer()
      Text(serverAddress).lineLimit(1)
    }
    .font(.caption).foregroundStyle(.secondary).padding(8)
  }
}
