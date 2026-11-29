import SwiftUI

// MARK: - CloudSyncView
//
// Distinct from BackupView on purpose (see Yomi/CLOUDKIT_SYNC_DESIGN.md) — this is live
// cross-device sync via CKSyncEngine, not the point-in-time iCloud Drive backup BackupView manages.
// S146 calm pass (RESEARCH §26): plain rows on the canvas, the explanation as a note, no separators.

struct CloudSyncView: View {

    @State private var settings = AppSettings.shared
    @State private var sync = CloudSyncManager.shared
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        CalmList {
            Section {
                #if PANELPUNK_SIDELOAD
                Label("Live iCloud sync is unavailable in this sideloaded build.", systemImage: "icloud.slash")
                #else
                Toggle(isOn: $settings.cloudSyncEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sync across devices")
                        Text("Library, reading progress and categories, on every device with your iCloud account.")
                            .font(.footnote)
                            .foregroundStyle(canvas.textSecondary)
                    }
                }

                if settings.cloudSyncEnabled {
                    statusRow
                    failedRow

                    if sync.status != .unavailable {
                        Button {
                            Task { await sync.syncNow(retryFailed: true) }
                        } label: {
                            Text("Sync Now")
                                .foregroundStyle(sync.status == .syncing ? canvas.textSecondary : Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(sync.status == .syncing)
                    }
                }
                #endif
            } footer: {
                Text("Downloads and custom covers stay on each device. This is live sync — a backup you restore by hand is in More → Backup.")
                    .font(.footnote)
                    .foregroundStyle(canvas.textSecondary)
                    .padding(.top, 8)
            }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle("Sync")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if settings.cloudSyncEnabled {
                await sync.syncNow()
            }
        }
    }

    /// Changes iCloud refused (#204) — "Last synced" alone would hide them.
    @ViewBuilder
    private var failedRow: some View {
        let count = sync.failedChanges.count
        if count > 0 {
            VStack(alignment: .leading, spacing: 2) {
                Label(count == 1 ? "1 item could not sync" : "\(count) items could not sync",
                      systemImage: "exclamationmark.icloud")
                Text("Yomi tries again when it next opens, or tap Sync Now.")
                    .font(.footnote)
                    .foregroundStyle(canvas.textSecondary)
                if let reason = sync.failedChanges.values.first?.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(canvas.textSecondary)
                        .lineLimit(3)
                }
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch sync.status {
        case .idle:
            EmptyView()
        case .syncing:
            HStack(spacing: 12) {
                ProgressView()
                Text("Syncing…")
                    .foregroundStyle(canvas.textSecondary)
            }
        case .success:
            if let date = sync.lastSyncDate {
                LabeledContent("Last synced") {
                    Text(date.formatted(.relative(presentation: .named)))
                        .foregroundStyle(canvas.textSecondary)
                }
            }
        case .unavailable:
            Label("iCloud account unavailable", systemImage: "icloud.slash")
                .foregroundStyle(canvas.textSecondary)
        case .error(let message):
            Text(message)
                .foregroundStyle(.red)
                .font(.footnote)
        }
    }
}

// MARK: - Preview

#Preview {
    NavigationStack {
        CloudSyncView()
    }
}
