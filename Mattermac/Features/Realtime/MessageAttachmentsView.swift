import AppKit
import MattermacCore
import SwiftUI

/// Post files as compact cards that wrap side by side, like the Mattermost clients.
struct MessageAttachmentsView: View {
  let ids: [String]
  let session: AttachmentSession

  var body: some View {
    AttachmentFlowLayout(spacing: 8) {
      ForEach(Array(ids.prefix(10)), id: \.self) { id in
        AttachmentView(id: id, session: session)
      }
    }
  }
}

/// Places cards left to right and wraps to a new line when the width runs out.
struct AttachmentFlowLayout: Layout {
  var spacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(subviews, width: proposal.width ?? .infinity)
    let width = rows.map(\.width).max() ?? 0
    let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
    return CGSize(width: width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var y = bounds.minY
    for row in arrange(subviews, width: bounds.width) {
      var x = bounds.minX
      for (index, size) in row.items {
        subviews[index].place(
          at: CGPoint(x: x, y: y),
          proposal: ProposedViewSize(width: size.width, height: size.height))
        x += size.width + spacing
      }
      y += row.height + spacing
    }
  }

  private struct Row {
    var items: [(Int, CGSize)] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func arrange(_ subviews: Subviews, width maxWidth: CGFloat) -> [Row] {
    var rows: [Row] = []
    var row = Row()
    for index in subviews.indices {
      let ideal = subviews[index].sizeThatFits(.unspecified)
      let size = subviews[index].sizeThatFits(
        ProposedViewSize(width: min(ideal.width, maxWidth), height: nil))
      let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
      if !row.items.isEmpty, needed > maxWidth {
        rows.append(row)
        row = Row()
      }
      row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
      row.height = max(row.height, size.height)
      row.items.append((index, size))
    }
    if !row.items.isEmpty { rows.append(row) }
    return rows
  }
}

/// One file card: thumbnail or type icon, name, type and size, and a download button on hover.
/// Clicking an image card shows its preview; clicking any other file downloads it.
struct AttachmentView: View {
  let id: String
  let session: AttachmentSession
  @State private var info: FileAttachment?
  @State private var thumbnail: Data?
  @State private var preview: Data?
  @State private var previewing = false
  @State private var busy = false
  @State private var hovering = false
  @State private var notice: String?
  @State private var previewTask: Task<Void, Never>?

  private static let cardWidth: CGFloat = 320

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      card
      if let notice {
        Text(notice).font(.caption).foregroundStyle(.secondary)
          .frame(maxWidth: Self.cardWidth, alignment: .leading)
      }
    }
    .task(id: id) { await load() }
    .onDisappear {
      previewTask?.cancel()
      thumbnail = nil
      preview = nil
      previewing = false
    }
    .sheet(isPresented: $previewing) {
      VStack {
        if let preview, let image = NSImage(data: preview) {
          Image(nsImage: image).resizable().scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        HStack {
          if let info {
            Text(info.safeName).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
          }
          Spacer()
          if let info {
            Button("Download…") { save(info) }.disabled(busy)
          }
          Button("Close") { previewing = false }.keyboardShortcut(.cancelAction)
        }
      }.padding().frame(width: 760, height: 560)
    }
    .onChange(of: previewing) { _, showing in if !showing { preview = nil } }
  }

  private var card: some View {
    HStack(spacing: 12) {
      icon
      VStack(alignment: .leading, spacing: 2) {
        Text(info?.safeName ?? "Attachment")
          .fontWeight(.semibold)
          .lineLimit(1).truncationMode(.middle)
        Text(info.map(details) ?? "Loading…")
          .font(.callout).foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
      trailing
    }
    .padding(10)
    // Narrow panes, such as the thread panel, shrink the card instead of overflowing.
    .frame(minWidth: 0, idealWidth: Self.cardWidth, maxWidth: Self.cardWidth, alignment: .leading)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
    .contentShape(RoundedRectangle(cornerRadius: 8))
    .onHover { hovering = $0 }
    .onTapGesture { activate() }
    .contextMenu {
      if let info {
        if info.isImage { Button("Preview") { showPreview(info) }.disabled(busy) }
        Button("Download…") { save(info) }.disabled(busy)
      } else {
        Button("Retry Loading") { Task { await load() } }
      }
    }
    .help(info?.safeName ?? "Attachment")
    .accessibilityElement(children: .combine)
    .accessibilityLabel(info.map { "\($0.safeName), \(details($0))" } ?? "Attachment")
    .accessibilityHint(info?.isImage == true ? "Shows a preview" : "Downloads the file")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { activate() }
    .accessibilityAction(named: "Download") { if let info { save(info) } }
  }

  @ViewBuilder private var icon: some View {
    Group {
      if let thumbnail, let image = NSImage(data: thumbnail) {
        Image(nsImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: symbol)
          .font(.title2)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.quaternary.opacity(0.5))
      }
    }
    .frame(width: 44, height: 44)
    .clipShape(RoundedRectangle(cornerRadius: 4))
  }

  @ViewBuilder private var trailing: some View {
    if busy {
      ProgressView().controlSize(.small).frame(width: 32, height: 32)
    } else if let info {
      Button {
        save(info)
      } label: {
        Image(systemName: "arrow.down.to.line")
          .font(.body.weight(.semibold))
          .frame(width: 32, height: 32)
          .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
          .contentShape(RoundedRectangle(cornerRadius: 6))
      }
      .buttonStyle(.plain)
      .help("Download")
      .accessibilityLabel("Download \(info.safeName)")
      // Hidden, not removed, so the card keeps its size while the pointer moves.
      .opacity(hovering ? 1 : 0)
    } else if notice != nil {
      Button("Retry") { Task { await load() } }.buttonStyle(.link)
    }
  }

  private var symbol: String {
    guard let info else { return "doc" }
    let type = info.contentType
    if type.hasPrefix("image/") { return "photo" }
    if type.hasPrefix("video/") { return "film" }
    if type.hasPrefix("audio/") { return "waveform" }
    if type == "application/pdf" { return "doc.richtext" }
    if type.contains("zip") || type.contains("compressed") || type.contains("tar") {
      return "doc.zipper"
    }
    if type.hasPrefix("text/") { return "doc.text" }
    return "doc"
  }

  /// "PNG 36 KB": the file extension, or the media subtype when there is none.
  private func details(_ info: FileAttachment) -> String {
    let suffix = (info.safeName as NSString).pathExtension
    let kind =
      suffix.isEmpty
      ? info.contentType.split(separator: "/").last.map(String.init) ?? "File"
      : suffix
    let size = ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file)
    return "\(kind.uppercased()) \(size)"
  }

  private func activate() {
    guard let info, !busy else { return }
    if info.isImage { showPreview(info) } else { save(info) }
  }

  private func load() async {
    do {
      let value = try await session.info(id)
      info = value
      notice = nil
      if value.isImage { thumbnail = try? await session.image(value) }
    } catch {
      if !Task.isCancelled { notice = "Attachment unavailable." }
    }
  }

  private func showPreview(_ info: FileAttachment) {
    guard !busy else { return }
    busy = true
    previewTask = Task {
      defer { busy = false }
      do {
        preview = try await session.image(info, preview: true)
        previewing = true
        notice = nil
      } catch {
        if !Task.isCancelled {
          notice = "Image preview unavailable. Download to view the original."
        }
      }
    }
  }

  private func save(_ info: FileAttachment) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = info.safeName
    panel.canCreateDirectories = true
    panel.prompt = "Download"
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      busy = true
      Task { @MainActor in
        defer { busy = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          try await session.export(info, to: url)
          notice = nil
        } catch {
          notice = "Download failed or file validation rejected its contents. Retry download."
        }
      }
    }
  }
}
