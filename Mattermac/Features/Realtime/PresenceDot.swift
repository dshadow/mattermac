import SwiftUI

/// Mattermost presence badge for an avatar corner, ringed so it reads on any picture.
struct PresenceDot: View {
  let presence: String
  var size: CGFloat = 7

  var body: some View {
    Circle()
      .fill(color)
      .frame(width: size, height: size)
      .overlay { Circle().stroke(.background, lineWidth: max(1.5, size / 5)) }
      .help(label)
      .accessibilityLabel("Presence: \(label)")
  }

  private var color: Color {
    switch presence {
    case "online": .green
    case "away": .yellow
    case "dnd": .red
    default: .gray
    }
  }

  private var label: String {
    switch presence {
    case "online": "Online"
    case "away": "Away"
    case "dnd": "Do Not Disturb"
    case "offline": "Offline"
    default: presence
    }
  }
}
