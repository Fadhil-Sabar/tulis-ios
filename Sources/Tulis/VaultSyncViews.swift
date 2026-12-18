#if canImport(UIKit)
import SwiftUI
import TulisCore

struct VaultStatusChip: View {
    let status: VaultSyncStatus
    let action: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isCompact: Bool { sizeClass == .compact }

    private var attentionCount: Int { status.attention.count }

    private var isWarning: Bool {
        attentionCount > 0 || status.phase == .needRepick || status.lastError != nil
    }

    private var labelText: String {
        if attentionCount > 0 {
            return isCompact ? "! \(attentionCount)" : "! \(attentionCount) perlu perhatian"
        }
        switch status.phase {
        case .notConfigured:
            return ""
        case .running:
            return isCompact ? "Sinkron…" : "Menyinkron…"
        case .needRepick:
            return isCompact ? "Pilih ulang" : "Pilih ulang vault"
        case .idle:
            if isCompact {
                return status.lastError != nil ? "Galat" : "Vault"
            }
            let name = status.vaultName ?? "vault"
            let timeText: String
            if status.lastSuccessAt > 0 {
                let date = Date(timeIntervalSince1970: Double(status.lastSuccessAt) / 1000.0)
                timeText = Self.timeFormatter.string(from: date)
            } else {
                timeText = "belum"
            }
            return "\(name) · \(timeText)"
        }
    }

    private var iconName: String {
        if attentionCount > 0 || status.phase == .needRepick || status.lastError != nil {
            return "exclamationmark.icloud"
        }
        if status.phase == .running {
            return "arrow.triangle.2.circlepath.icloud"
        }
        return "icloud"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                Text(labelText)
                    .lineLimit(1)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(isWarning ? Color(red: 0.76, green: 0.23, blue: 0.12) : Color(uiColor: TulisPalette.uiInk))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(uiColor: TulisPalette.uiCard), in: Capsule())
            .overlay(Capsule().stroke(isWarning ? Color(red: 0.76, green: 0.23, blue: 0.12) : Color(uiColor: TulisPalette.uiInkSoft).opacity(0.4), lineWidth: 1))
        }
        .accessibilityLabel("Cadangan vault")
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = "HH:mm"
        return f
    }()
}

struct VaultSettingsSheet: View {
    @ObservedObject var store: VaultSyncStore
    let onLibraryChanged: () -> Void
    let onRequestPickVault: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var activeConflict: VaultAttentionItem?
    @State private var showingRestore = false

    private var needsPick: Bool {
        store.status.phase == .notConfigured || store.status.phase == .needRepick
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Status") {
                    switch store.status.phase {
                    case .notConfigured:
                        Text("Belum ada vault. Pilih folder vault Obsidian Anda.")
                    case .needRepick:
                        Text("Izin ke vault hilang. Pilih folder vault lagi.")
                            .foregroundStyle(Color(red: 0.76, green: 0.23, blue: 0.12))
                    case .idle, .running:
                        LabeledContent("Vault", value: store.status.vaultName ?? "-")
                        LabeledContent("Terakhir berhasil", value: formattedLastSuccess)
                        if store.status.phase == .running || store.status.pending > 0 {
                            HStack {
                                Text("Menunggu: \(store.status.pending)")
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    if let error = store.status.lastError, !error.isEmpty {
                        Text("Galat: \(error)")
                            .font(.callout)
                            .foregroundStyle(Color(red: 0.76, green: 0.23, blue: 0.12))
                    }
                }

                if !store.status.attention.isEmpty {
                    Section("Perlu perhatian") {
                        ForEach(store.status.attention) { item in
                            Button {
                                activeConflict = item
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(Color(uiColor: TulisPalette.uiInk))
                                        Text(item.reason)
                                            .font(.caption)
                                            .foregroundStyle(Color(red: 0.76, green: 0.23, blue: 0.12))
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("Tindakan") {
                    Button(store.status.phase == .notConfigured ? "Pilih folder vault" : "Ganti vault") {
                        onRequestPickVault()
                        dismiss()
                    }
                    .fontWeight(needsPick ? .semibold : .regular)

                    if store.isVaultActive {
                        Button("Cadangkan sekarang") {
                            store.requestSync(ids: nil, now: true)
                        }
                        .fontWeight(store.status.phase == .idle ? .semibold : .regular)

                        Button("Pulihkan dari vault") {
                            showingRestore = true
                        }
                    }

                    if store.status.phase != .notConfigured {
                        Button("Putuskan vault", role: .destructive) {
                            store.clearVault()
                        }
                    }
                }

                Section {
                    Text("Pilih folder vault Obsidian dari Files. Jika memakai Obsidian Sync, nyalakan 'Sync all other types' agar berkas .tulis ikut tersinkron.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Cadangan ke Vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Tutup") { dismiss() }
                }
            }
            .sheet(item: $activeConflict) { item in
                VaultConflictSheet(store: store, item: item, onLibraryChanged: onLibraryChanged)
            }
            .sheet(isPresented: $showingRestore) {
                VaultRestoreSheet(store: store, onRestored: onLibraryChanged)
            }
        }
    }

    private var formattedLastSuccess: String {
        guard store.status.lastSuccessAt > 0 else { return "belum" }
        let date = Date(timeIntervalSince1970: Double(store.status.lastSuccessAt) / 1000.0)
        return Self.dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = "dd MMM yyyy, HH:mm"
        return f
    }()
}

struct VaultConflictSheet: View {
    @ObservedObject var store: VaultSyncStore
    let item: VaultAttentionItem
    let onLibraryChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var errorText: String?

    private var hasResolutionChoices: Bool {
        item.kind == .conflict || item.kind == .vaultNewer
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title)
                            .font(.headline)
                        Text(item.reason)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    if busy {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Memproses…")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let errorText {
                        Text("Galat: \(errorText)")
                            .font(.callout)
                            .foregroundStyle(Color(red: 0.76, green: 0.23, blue: 0.12))
                    }
                }

                if hasResolutionChoices {
                    Section("Pilih tindakan") {
                        choiceRow(
                            title: "Pakai versi perangkat",
                            caption: "Versi vault lama disimpan sebagai cadangan bertanda waktu.",
                            choice: .useLocal
                        )
                        choiceRow(
                            title: "Pakai versi vault",
                            caption: "Yang di perangkat dipindah ke sampah.",
                            choice: .useVault
                        )
                        choiceRow(
                            title: "Simpan keduanya",
                            caption: "Versi vault jadi notebook baru, lalu versi perangkat menimpa vault.",
                            choice: .keepBoth
                        )
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("Perhatian Vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(hasResolutionChoices ? "Batal" : "Tutup") { dismiss() }
                        .disabled(busy)
                }
            }
        }
    }

    private func choiceRow(title: String, caption: String, choice: VaultConflictChoice) -> some View {
        Button {
            resolve(choice)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color(uiColor: TulisPalette.uiInk))
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func resolve(_ choice: VaultConflictChoice) {
        guard !busy else { return }
        busy = true
        errorText = nil
        Task {
            let result = await store.resolveConflict(id: item.id, choice: choice)
            busy = false
            switch result {
            case .success:
                onLibraryChanged()
                dismiss()
            case .failure(let error):
                errorText = error.errorDescription ?? "Gagal menyelesaikan konflik"
            }
        }
    }
}

struct VaultRestoreSheet: View {
    @ObservedObject var store: VaultSyncStore
    let onRestored: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items: [VaultRestoreItem] = []
    @State private var selected = Set<String>()
    @State private var loading = true
    @State private var busy = false
    @State private var statusText: String?
    @State private var errorText: String?
    @State private var summaryMessage: String?

    private var selectableIds: [String] {
        items.filter { $0.state != .same }.map(\.id)
    }

    private var allSelected: Bool {
        !selectableIds.isEmpty && selected.count == selectableIds.count
    }

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Memuat…")
                            .foregroundStyle(.secondary)
                    }
                } else if let errorText {
                    Text("Galat: \(errorText)")
                        .foregroundStyle(Color(red: 0.76, green: 0.23, blue: 0.12))
                } else if items.isEmpty {
                    Text("Tidak ada cadangan di vault.")
                        .foregroundStyle(.secondary)
                } else {
                    if let statusText {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(statusText)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(items) { item in
                        restoreRow(item)
                    }
                }
            }
            .navigationTitle("Pulihkan dari Vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Tutup") { dismiss() }
                        .disabled(busy)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button(allSelected ? "Kosongkan" : "Pilih semua") {
                        toggleAll()
                    }
                    .disabled(busy || selectableIds.isEmpty)
                    Spacer()
                    Button("Pulihkan (\(selected.count))") {
                        runRestore()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || selected.isEmpty)
                }
            }
            .task {
                await load()
            }
            .alert("Hasil Pemulihan", isPresented: Binding(
                get: { summaryMessage != nil },
                set: { if !$0 { summaryMessage = nil } }
            )) {
                Button("Selesai") {
                    summaryMessage = nil
                }
            } message: {
                Text(summaryMessage ?? "")
            }
        }
    }

    private func restoreRow(_ item: VaultRestoreItem) -> some View {
        let selectable = item.state != .same
        let checked = selected.contains(item.id)
        return Button {
            guard !busy else { return }
            if selectable {
                if checked {
                    selected.remove(item.id)
                } else {
                    selected.insert(item.id)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(checked ? Color(uiColor: TulisPalette.uiInk) : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color(uiColor: TulisPalette.uiInk))
                    Text(subtitle(for: item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .opacity(selectable ? 1.0 : 0.5)
        }
        .disabled(busy || !selectable)
    }

    private func subtitle(for item: VaultRestoreItem) -> String {
        var parts = ["\(item.pageCount) halaman"]
        if !item.folderPath.isEmpty {
            parts.append(item.folderPath)
        }
        switch item.state {
        case .new:
            parts.append("Belum ada di perangkat")
        case .different:
            parts.append("Berbeda dari perangkat")
            parts.append("akan disimpan sebagai salinan")
        case .same:
            parts.append("Sudah sama")
        }
        return parts.joined(separator: " · ")
    }

    private func toggleAll() {
        guard !busy else { return }
        if allSelected {
            selected.removeAll()
        } else {
            selected = Set(selectableIds)
        }
    }

    private func load() async {
        loading = true
        errorText = nil
        let result = await store.listRestorable()
        loading = false
        switch result {
        case .success(let list):
            items = list
            let allowed = Set(list.filter { $0.state != .same }.map(\.id))
            selected = selected.intersection(allowed)
        case .failure(let error):
            errorText = error.errorDescription ?? "gagal memuat daftar"
        }
    }

    private func runRestore() {
        guard !busy else { return }
        let queue = items.filter { selected.contains($0.id) && $0.state != .same }
        guard !queue.isEmpty else { return }
        busy = true
        Task {
            var restored: [VaultRestoreItem] = []
            var failed: [(VaultRestoreItem, String)] = []
            for (index, item) in queue.enumerated() {
                statusText = "Memulihkan \(index + 1) dari \(queue.count)…"
                let mode: VaultRestoreMode = item.state == .different ? .copy : .replace
                let result = await store.restore(id: item.id, mode: mode)
                switch result {
                case .success:
                    restored.append(item)
                case .failure(let err):
                    failed.append((item, err.errorDescription ?? "Gagal memulihkan"))
                }
            }
            busy = false
            statusText = nil
            selected.removeAll()
            if !restored.isEmpty {
                onRestored()
            }
            summaryMessage = buildSummary(restored: restored, failed: failed)
            await load()
        }
    }

    private func buildSummary(restored: [VaultRestoreItem], failed: [(VaultRestoreItem, String)]) -> String {
        var lines = ["\(restored.count) notebook dipulihkan."]
        let copies = restored.filter { $0.state == .different }
        if !copies.isEmpty {
            lines.append("")
            lines.append("Disimpan sebagai salinan karena versi di perangkat berbeda:")
            for item in copies {
                lines.append("• \(item.title) (dari vault)")
            }
        }
        if !failed.isEmpty {
            lines.append("")
            lines.append("Gagal:")
            for (item, err) in failed {
                lines.append("• \(item.title): \(err)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
#endif
