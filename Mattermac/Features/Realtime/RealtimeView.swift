import MattermacCore
import SwiftUI

struct RealtimeView: View {
  let realtime: RealtimeSession

  var body: some View {
    HSplitView {
      conversation
        .frame(minWidth: 280)
      if showsPinned {
        PinnedMessagesView(realtime: realtime)
          .frame(minWidth: 300, idealWidth: 380, maxWidth: 600)
      } else if realtime.thread.channelID == realtime.synchronization.selectedChannelID,
        realtime.thread.rootID != nil
      {
        ThreadView(realtime: realtime, thread: realtime.thread)
          .frame(minWidth: 300, idealWidth: 380, maxWidth: 600)
      }
    }
    // The side panel holds one view: a newly opened thread replaces the pinned list.
    .onChange(of: realtime.thread.rootID) { _, rootID in
      if rootID != nil { realtime.pinned.hide() }
    }
  }

  private var showsPinned: Bool {
    realtime.pinned.isPresented
      && realtime.pinned.channelID == realtime.synchronization.selectedChannelID
  }

  private var conversation: some View {
    VStack(spacing: 0) {
      if realtime.search.contextChannelID == realtime.synchronization.selectedChannelID,
        realtime.search.focusedPostID != nil
      {
        SearchContextView(realtime: realtime)
      } else {
        MessageTimelineView(realtime: realtime)
          .id(realtime.synchronization.selectedChannelID)
      }
      if let channelID = realtime.synchronization.selectedChannelID {
        Divider()
        MessageComposerView(
          composition: realtime.composition, channelID: channelID,
          editablePosts: { realtime.synchronization.posts },
          reactions: realtime.reactions, emoji: realtime.messageEmoji)
      }
    }
    .chatBackground()
  }
}
