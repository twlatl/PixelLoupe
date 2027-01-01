import SwiftUI

/// Settings ▸ AI: connect an AI provider so the Develop and Library AI panels appear (RAW-340).
///
/// Each provider takes an API key from its developer console, which is checked with the provider and
/// stored in the Keychain. There is no browser sign-in: claude.ai, chatgpt.com and grok.com don't
/// issue tokens an app can call their APIs with.
struct AISettingsView: View {
    @State private var connections = AIConnections.shared
    @State private var keys: [AIProvider: String] = [:]
    @State private var errors: [AIProvider: String] = [:]
    @State private var checking: Set<AIProvider> = []

    var body: some View {
        Form {
            if connections.connected.count > 1 {
                Picker("Use:", selection: Binding(
                    get: { connections.activeProvider },
                    set: { if let provider = $0 { connections.select(provider) } }
                )) {
                    ForEach(connections.connected) { Text($0.displayName).tag(Optional($0)) }
                }
                .fixedSize()
                .accessibilityIdentifier("aiProviderPicker")
                Divider().padding(.vertical, 4)
            }
            ForEach(AIProvider.allCases) { provider in
                LabeledContent("\(provider.displayName):") { row(provider) }
                    .padding(.bottom, 8)
            }
            Text("Connecting needs an API key from the provider’s developer console, billed by the provider separately from any chat subscription. Keys are kept in your Keychain. When you use an AI panel, your request and small copies of the photos it’s about are sent to the provider you chose.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .padding(20)
        .frame(width: SettingsTabViewController.paneWidth)
    }

    @ViewBuilder private func row(_ provider: AIProvider) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if connections.isConnected(provider) {
                HStack {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.multicolor)
                    Spacer()
                    Button("Disconnect") { connections.disconnect(provider) }
                        .accessibilityIdentifier("aiDisconnect-\(provider.rawValue)")
                }
            } else {
                HStack {
                    SecureField("API key", text: Binding(
                        get: { keys[provider, default: ""] },
                        set: { keys[provider] = $0 }
                    ), prompt: Text("Paste API key"))
                    .labelsHidden()
                    .onSubmit { connect(provider) }
                    .accessibilityLabel("\(provider.displayName) API key")
                    .accessibilityIdentifier("aiKeyField-\(provider.rawValue)")
                    if checking.contains(provider) {
                        ProgressView().controlSize(.small)
                    }
                    Button("Connect") { connect(provider) }
                        .disabled(keys[provider, default: ""].isEmpty || checking.contains(provider))
                        .accessibilityIdentifier("aiConnect-\(provider.rawValue)")
                }
                Link("Get a key from \(provider.companyName)…", destination: provider.apiKeysURL)
                    .font(.callout)
                    .accessibilityIdentifier("aiGetKey-\(provider.rawValue)")
                if let error = errors[provider] {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("aiError-\(provider.rawValue)")
                }
            }
        }
        .frame(width: 340, alignment: .leading)
    }

    private func connect(_ provider: AIProvider) {
        let key = keys[provider, default: ""]
        guard !key.isEmpty, !checking.contains(provider) else { return }
        checking.insert(provider)
        errors[provider] = nil
        Task {
            defer { checking.remove(provider) }
            do {
                try await AIClient().verify(apiKey: key, provider: provider)
                try connections.connect(provider, apiKey: key)
                keys[provider] = nil
            } catch {
                errors[provider] = error.localizedDescription
            }
        }
    }
}
