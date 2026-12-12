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
        Section("Writing privacy") {
            if let issue = store.storageIssue {
                Label(issue, systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.callout)
                Button("Retry Secure Storage") { store.retrySecureStorage() }
            } else {
                Label("Writing key protected by macOS Keychain", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("Keep learned writing", selection: Binding(get: { settings.historyRetentionDays }, set: { days in
                if store.expiringCount(days: days) > 0 { pendingDays = days }
                else { applyRetention(days) }
            })) {
                Text("Until I erase it").tag(0)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
                Text("90 days").tag(90)
                Text("1 year").tag(365)
            }
            .disabled(store.storageIssue != nil)
            Text("Expiry uses the last time a piece of writing changed. Existing installations keep their writing until you select a limit. Deletion records help updated Macs keep erased writing out of sync; old copies and backups must be handled separately.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(store.appScopes) { scope in
                scopeRow(scope)
            }
            ForEach(store.scopes.filter { $0.host != nil }) { scope in
                scopeRow(scope)
            }
        }
    }

    private func scopeRow(_ scope: WritingStore.Scope) -> some View {
        let label = (scope.host.map { $0 + " · " } ?? "") + appName(scope.bundleId) + ": " + String(scope.count)
        return HStack {
            Text(label).font(.callout)
            Spacer()
            Button(scope.host == nil ? "Erase App History…" : "Erase Website History…", role: .destructive) {
                eraseScope = scope
            }
        }
    }

    var body: some View {
        Group { historySection; websiteSection }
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
                        catch { self.error = "Could not erase writing. Existing data was preserved; check secure storage and try again." }
                    }
                    eraseScope = nil
                }
                Button("Cancel", role: .cancel) { eraseScope = nil }
            } message: {
                Text("Website deletion includes subdomains and older unlabelled writing from that browser. Updated Macs sync the deletion. Offline copies and backups may remain. This cannot be undone in TabType.")
            }
        .alert("Writing Privacy", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }

    }

    private var websiteSection: some View {
        Section("Never learn from these websites") {
            HStack {
                TextField("example.com", text: $site).onSubmit(addSite)
                Button("Add", action: addSite).disabled(site.isEmpty)
            }
            Text("Stops collection and reuse for the site and its subdomains in supported browsers. When its address is unavailable, learning pauses in that browser. Existing history stays until you erase it above.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(settings.disabledLearningDomains.sorted(), id: \.self) { host in
                HStack {
                    Text(host)
                    Spacer()
                    Button("Remove") { settings.disabledLearningDomains.remove(host) }
                }
            }
        }
    }
}
