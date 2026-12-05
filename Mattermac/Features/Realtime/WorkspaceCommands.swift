import SwiftUI

struct WorkspaceActions {
  var focusTeams: () -> Void
  var focusChannels: () -> Void
  var nextChannel: () -> Void
  var previousChannel: () -> Void
  var reconnect: () -> Void
  var searchMessages: () -> Void
  var newConversation: () -> Void
  var searchChannels: () -> Void
}

/// Opens message search scoped to the focused thread window's thread.
struct ThreadSearchAction {
  var searchMessages: () -> Void
}

private struct ThreadSearchActionKey: FocusedValueKey {
  typealias Value = ThreadSearchAction
}

private struct WorkspaceActionsKey: FocusedValueKey {
  typealias Value = WorkspaceActions
}

extension FocusedValues {
  var workspaceActions: WorkspaceActions? {
    get { self[WorkspaceActionsKey.self] }
    set { self[WorkspaceActionsKey.self] = newValue }
  }

  var threadSearch: ThreadSearchAction? {
    get { self[ThreadSearchActionKey.self] }
    set { self[ThreadSearchActionKey.self] = newValue }
  }
}

enum AppStorageKey {
  /// Whether the connection status bar shows at the bottom of the workspace window.
  static let showStatusBar = "showStatusBar"
  /// Hide thread replies from channels and move unread threads to the bottom.
  static let groupMessagesByThread = "groupMessagesByThread"
  /// Sort sidebar channels alphabetically instead of in server order.
  static let sortChannelsByName = "sortChannelsByName"
  /// Open threads in their own window instead of the side panel.
  static let openThreadsInNewWindow = "openThreadsInNewWindow"
  /// App appearance: `AppAppearance` raw value (system, light, or dark).
  static let appearance = "appearance"
  /// Conversation background in Light mode, as `#RRGGBB`.
  static let chatBackgroundLight = "chatBackgroundLight"
  /// Conversation background in Dark mode, as `#RRGGBB`.
  static let chatBackgroundDark = "chatBackgroundDark"
  /// Team and channel list background per appearance, as `#RRGGBB`.
  static let sidebarBackgroundLight = "sidebarBackgroundLight"
  static let sidebarBackgroundDark = "sidebarBackgroundDark"
  /// Other people's bubble color per appearance, as `#RRGGBB`.
  static let bubbleColorLight = "bubbleColorLight"
  static let bubbleColorDark = "bubbleColorDark"
  /// Your own bubble color per appearance, as `#RRGGBB`.
  static let ownBubbleColorLight = "ownBubbleColorLight"
  static let ownBubbleColorDark = "ownBubbleColorDark"
  /// Draw each message in a bubble instead of the plain Mattermost layout.
  static let messageBubbles = "messageBubbles"
  /// In bubble mode, align your own messages to the right.
  static let ownMessagesOnRight = "ownMessagesOnRight"

  /// Values used until the user changes a setting. `@AppStorage` declarations must match.
  static var defaults: [String: Any] {
    ChatColorRole.registeredDefaults.merging(
      [
        groupMessagesByThread: true,
        sortChannelsByName: true,
        openThreadsInNewWindow: true,
        appearance: AppAppearance.system.rawValue,
        messageBubbles: true,
        ownMessagesOnRight: true,
      ],
      uniquingKeysWith: { _, new in new })
  }
}

struct WorkspaceCommands: Commands {
  @FocusedValue(\.workspaceActions) private var actions
  @FocusedValue(\.threadSearch) private var threadSearch
  @AppStorage(AppStorageKey.showStatusBar) private var showStatusBar = false

  var body: some Commands {
    SidebarCommands()
    CommandGroup(after: .sidebar) {
      Button(showStatusBar ? "Hide Status Bar" : "Show Status Bar") {
        showStatusBar.toggle()
      }
      .keyboardShortcut("/", modifiers: .command)
    }
    CommandMenu("Conversation") {
      Group {
        Button("New Conversation…") { actions?.newConversation() }
          .keyboardShortcut("n", modifiers: [.command, .shift])
      }
      .disabled(actions == nil)
      Divider()
      // A focused thread window searches its thread; the main window its open conversation.
      Button("Search Messages…") {
        if let threadSearch { threadSearch.searchMessages() } else { actions?.searchMessages() }
      }
      .keyboardShortcut("f", modifiers: .command)
      .disabled(threadSearch == nil && actions == nil)
      Group {
        Button("Find Channel…") { actions?.searchChannels() }
          .keyboardShortcut("f", modifiers: [.command, .shift])
        Divider()
        Button("Focus Teams") { actions?.focusTeams() }
          .keyboardShortcut("1", modifiers: [.command, .option])
        Button("Focus Channels") { actions?.focusChannels() }
          .keyboardShortcut("2", modifiers: [.command, .option])
        Divider()
        Button("Next Conversation") { actions?.nextChannel() }
          .keyboardShortcut(.downArrow, modifiers: [.command, .option])
        Button("Previous Conversation") { actions?.previousChannel() }
          .keyboardShortcut(.upArrow, modifiers: [.command, .option])
        Divider()
        Button("Reconnect") { actions?.reconnect() }
          .keyboardShortcut("r", modifiers: [.command, .option])
      }
      .disabled(actions == nil)
    }
  }
}
