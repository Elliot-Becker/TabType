import SwiftUI
import AppKit

struct WritingPrivacyControls: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var store = WritingStore.shared
    @State private var site = ""
    @State private var error: String?
    @State private var eraseScope: WritingStore.Scope?
    @State private var pendingDays: Int?

    private func appName(_ bundleId: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return bundleId }
        return FileManager.default.displayName(atPath: url.path)
    }

    private func addSite() {
        guard let host = WebsiteRule.host(from: site) else { error = "Enter a website address or host name."; return }
        settings.disabledLearningDomains.insert(host)
        site = ""
    }

    private func applyRetention(_ days: Int) {
        settings.historyRetentionDays = days
        store.setRetention(days: days)
    }

    private var historySection: some View {
        SettingsSection("Writing privacy") {
            if let issue = store.storageIssue {
                HStack(spacing: 12) {
                    Label(issue, systemImage: "lock.trianglebadge.exclamationmark")
                        .font(InterfaceFont.secondary)
                    Spacer(minLength: 0)
                    Button("Retry Secure Storage") { store.retrySecureStorage() }
                }
            } else {
                Label("macOS Keychain protects the key to your saved writing.", systemImage: "lock.shield")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            SettingsRow("Keep learned writing", detail: "The time limit starts at the last edit. Updated Macs sync deletions. Erase old copies and backups separately.") {
                SettingsChoice("Keep learned writing", selection: Binding(get: { settings.historyRetentionDays }, set: { days in
                    if store.expiringCount(days: days) > 0 { pendingDays = days }
                    else { applyRetention(days) }
                }), options: [
                    (0, "Until I erase it"),
                    (7, "7 days"),
                    (30, "30 days"),
                    (90, "90 days"),
                    (365, "1 year")
                ])
                .disabled(store.storageIssue != nil)
            }
            ForEach(store.appScopes) { scope in
                scopeRow(scope)
            }
            ForEach(store.scopes.filter { $0.host != nil }) { scope in
                scopeRow(scope)
            }
        }
    }

    private func scopeRow(_ scope: WritingStore.Scope) -> some View {
        let app = appName(scope.bundleId)
        let detail = (scope.host == nil ? "" : app + " · ") + scope.count.formatted() + " saved"
        return HStack(spacing: 12) {
            SettingDescription(title: scope.host ?? app, detail: detail)
            Spacer(minLength: 0)
            Button(scope.host == nil ? "Erase App History…" : "Erase Website History…", role: .destructive) {
                eraseScope = scope
            }
            .accessibilityLabel("Erase writing for " + (scope.host ?? app))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            historySection
            websiteSection
        }
        .confirmationDialog("Apply the writing retention limit?", isPresented: Binding(
            get: { pendingDays != nil }, set: { if !$0 { pendingDays = nil } })) {
                Button("Erase Expired Writing", role: .destructive) {
                    if let days = pendingDays { applyRetention(days) }
                    pendingDays = nil
                }
                Button("Cancel", role: .cancel) { pendingDays = nil }
            } message: { Text("Writing older than the selected limit will be erased. This cannot be undone in TabType.") }
        .confirmationDialog("Erase this learned writing?", isPresented: Binding(
            get: { eraseScope != nil }, set: { if !$0 { eraseScope = nil } })) {
                Button("Erase", role: .destructive) {
                    if let scope = eraseScope {
                        do { try store.erase(bundleId: scope.bundleId, host: scope.host) }
                        catch { self.error = "Could not erase writing. Existing data was preserved. Check secure storage and try again." }
                    }
                    eraseScope = nil
                }
                Button("Cancel", role: .cancel) { eraseScope = nil }
            } message: {
                if let scope = eraseScope {
                    let target = scope.host ?? appName(scope.bundleId)
                    let scopeWarning = scope.host == nil ? "This removes all saved writing for " + target + "."
                        : "This removes writing for " + target + ", its subdomains and older unlabelled writing from that browser."
                    Text(scopeWarning + " Updated Macs sync the deletion. Offline copies and backups may remain. This cannot be undone in TabType.")
                }
            }
        .alert("Writing Privacy", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private var websiteSection: some View {
        SettingsSection("Never learn from these websites") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Stop collection and reuse on a site and its subdomains. In supported browsers, learning pauses when the address is unavailable. Existing writing stays until it expires or you erase it.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("example.com", text: $site)
                        .accessibilityLabel("Website to exclude from learning")
                        .onSubmit(addSite)
                    Button("Add", action: addSite)
                        .disabled(site.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            ForEach(settings.disabledLearningDomains.sorted(), id: \.self) { host in
                HStack {
                    Text(host)
                    Spacer()
                    Button("Remove") { settings.disabledLearningDomains.remove(host) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove learning exclusion for " + host)
                }
            }
        }
    }
}
