import ImageIO
import MattermacCore
import SwiftUI

/// The signed-in user's profile picture, loaded through the same authenticated author cache.
struct AccountAvatarView: View {
  let realtime: RealtimeSession
  let userID: String?
  var size: CGFloat = 40

  var body: some View {
    Group {
      if let userID, let data = realtime.avatars[userID], let image = thumbnail(data) {
        Image(nsImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: "person.crop.square.fill")
          .resizable()
          .scaledToFit()
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: 4))
    .task(
      id:
        "\(userID ?? "")-\(realtime.state == .connected)-\(realtime.authors[userID ?? ""] == nil)"
    ) {
      if let userID { await realtime.loadAuthor(userID) }
    }
  }

  private func thumbnail(_ data: Data) -> NSImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: Int(size * 2),
          kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    else { return nil }
    return NSImage(cgImage: image, size: NSSize(width: size, height: size))
  }
}
