import AppKit
import MattermacCore
import SwiftUI

struct MessageAttachmentsView: View {
  let ids: [String]
  let session: AttachmentSession

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(ids.prefix(10)), id: \.self) { id in
        AttachmentView(id: id, session: session)
      }
    }
  }
}

struct AttachmentView: View {
  let id: String
  let session: AttachmentSession
  @State private var info: FileAttachment?
  @State private var thumbnail: Data?
  @State private var preview: Data?
  @State private var previewing = false
  @State private var busy = false
  @State private var notice: String?
  @State private var previewTask: Task<Void, Never>?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let info {
        if let thumbnail, let image = NSImage(data: thumbnail) {
          Button {
            showPreview(info)
          } label: {
            Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 160)
          }.buttonStyle(.plain).accessibilityLabel("Preview \(info.safeName)")
        }
        HStack {
          Label(info.safeName, systemImage: info.isImage ? "photo" : "doc")
            .lineLimit(1).help(info.safeName)
          Text(ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file))
            .foregroundStyle(.secondary)
          Button("Download…") { save(info, open: false) }.disabled(busy)
          if AttachmentValidation.canOpen(info) {
            Button("Open…") { save(info, open: true) }.disabled(busy)
          }
          if info.isImage {
            Button("Preview") { showPreview(info) }.disabled(busy)
          }
          if busy { ProgressView().controlSize(.small) }
        }.font(.caption)
      } else {
        Button("Load attachment") { Task { await load() } }
      }
      if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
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
        Button("Close") { previewing = false }.keyboardShortcut(.cancelAction)
      }.padding().frame(width: 760, height: 560)
    }
    .onChange(of: previewing) { _, showing in if !showing { preview = nil } }
  }

  private func load() async {
    do {
      let value = try await session.info(id)
      info = value
      notice = nil
      if value.isImage { thumbnail = try? await session.image(value) }
    } catch {
      if !Task.isCancelled { notice = "Attachment unavailable. Retry loading." }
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

  private func save(_ info: FileAttachment, open: Bool) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = info.safeName
    panel.canCreateDirectories = true
    panel.prompt = open ? "Download and Open" : "Download"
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
          if open { NSWorkspace.shared.open(url) }
        } catch {
          notice = "Download failed or file validation rejected its contents. Retry download."
        }
      }
    }
  }
}
