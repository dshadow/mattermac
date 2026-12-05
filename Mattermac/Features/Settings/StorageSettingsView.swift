import MattermacCore
import SwiftUI

struct StorageSettingsView: View {
  @AppStorage("trustedIconDomains") private var trustedIconDomainsText = ""
  let persistence: AccountPersistence
  let activeChannelID: String?
  let realtime: RealtimeSession?
  @State private var confirmingClear = false
  @State private var clearing = false
  @State private var clearError: String?
  @State private var newDomain = ""
  @State private var domainError: String?

  var body: some View {
    Form {
      Section {
        Picker(
          "Keep cached messages",
          selection: Binding(
            get: { persistence.retentionDays },
            set: { days in
              Task {
                await persistence.updateRetention(days: days, activeChannelID: activeChannelID)
              }
            }
          )
        ) {
          Text("1 day").tag(1)
          Text("7 days").tag(7)
          Text("30 days").tag(30)
          Text("90 days").tag(90)
          Text("365 days").tag(365)
        }
        if let usage = persistence.usage {
          LabeledContent(
            "Cache size",
            value:
              "\(usage.records) records · \(ByteCountFormatter.string(fromByteCount: usage.physicalBytes, countStyle: .file))"
          )
        }
        HStack {
          Button("Clear Cache…", role: .destructive) { confirmingClear = true }
            .disabled(realtime == nil || clearing)
          if clearing { ProgressView().controlSize(.small) }
        }
        if let clearError { Text(clearError).foregroundStyle(.red) }
        if let notice = persistence.notice { Text(notice).foregroundStyle(.secondary) }
      } footer: {
        Text(
          "Inactive channel caches expire after their last access. Clearing removes cached messages and attachments, then reloads them from the server. Drafts and pending messages are kept until you sign out. Local databases rely on macOS permissions and your FileVault settings. They are not independently encrypted."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Section {
        ForEach(TrustedIconDomains.parse(trustedIconDomainsText), id: \.self) { domain in
          HStack {
            Text(domain)
            Spacer()
            Button("Remove \(domain)", systemImage: "minus.circle.fill") {
              trustedIconDomainsText = TrustedIconDomains.removing(
                domain, from: trustedIconDomainsText)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .foregroundStyle(.red)
            .help("Remove \(domain)")
          }
        }
        HStack {
          TextField("Add domain", text: $newDomain, prompt: Text("example.com"))
            .labelsHidden()
            .onSubmit { addDomain() }
            .onChange(of: newDomain) { _, _ in domainError = nil }
          Button("Add") { addDomain() }
            .disabled(newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if let domainError { Text(domainError).font(.caption).foregroundStyle(.red) }
        if let suggestion, !TrustedIconDomains.parse(trustedIconDomainsText).contains(suggestion) {
          Button("Add \(suggestion)") {
            if let text = TrustedIconDomains.adding(suggestion, to: trustedIconDomainsText) {
              trustedIconDomainsText = text
            }
          }
        }
      } header: {
        Text("Also load integration icons from")
      } footer: {
        Text(
          "Icons from your Mattermost server always load. Listed domains and their subdomains also load over HTTPS without your sign-in, so those hosts can see your IP address."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .task { await persistence.maintain(activeChannelID: activeChannelID) }
    .confirmationDialog(
      "Clear the local cache?", isPresented: $confirmingClear, titleVisibility: .visible
    ) {
      Button("Clear Cache", role: .destructive) { clearCache() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Cached messages and attachments are deleted and downloaded again as needed.")
    }
  }

  /// The signed-in server's parent domain, offered but never added automatically.
  private var suggestion: String? {
    realtime?.serverAddress.flatMap(TrustedIconDomains.suggestion(forServer:))
  }

  private func addDomain() {
    guard let text = TrustedIconDomains.adding(newDomain, to: trustedIconDomainsText) else {
      domainError = "Enter a domain such as example.com. IP addresses are not allowed."
      return
    }
    trustedIconDomainsText = text
    newDomain = ""
  }

  private func clearCache() {
    guard let realtime, !clearing else { return }
    clearing = true
    clearError = nil
    Task {
      defer { clearing = false }
      do {
        try await realtime.clearCache()
      } catch {
        clearError = "The cache could not be cleared. Try again after the connection settles."
      }
    }
  }
}
