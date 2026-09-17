import SwiftUI

/// Privileged activity credential stays separate from the inference key and is never revealed.
struct OpenRouterManagementKeySection: View {
    let provider: OpenRouterProvider
    @Environment(WidgetDataStore.self) private var dataStore
    @State private var key = ""
    @State private var configured = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Management Key (History)").font(.headline)
            Text(configured ? "Configured — Used Only to Read Account Activity" : "Needed for Yesterday, 30-Day History, Models, Tokens and Requests")
                .font(.caption).foregroundStyle(.secondary)
            Link("Create a Management Key", destination: URL(string: "https://openrouter.ai/settings/management-keys")!)
            SecureField("Paste Management Key", text: $key)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Save") { update(remove: false) }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Remove Saved Key") { update(remove: true) }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(12)
        .cardSurface()
        .onAppear { configured = provider.authStore.loadManagementKey() != nil }
    }

    private func update(remove: Bool) {
        do {
            if remove { try provider.authStore.deleteManagementKey() }
            else { try provider.authStore.saveManagementKey(key.trimmingCharacters(in: .whitespacesAndNewlines)) }
            key = ""
            error = nil
            configured = provider.authStore.loadManagementKey() != nil
            dataStore.clearFailureBackoff(for: provider.provider.id)
            Task { await dataStore.refresh(providerID: provider.provider.id, force: true) }
        } catch { self.error = error.localizedDescription }
    }
}
