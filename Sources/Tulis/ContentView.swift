#if canImport(UIKit)
import SwiftUI
import TulisCore
import UniformTypeIdentifiers

struct ContentView: View {
    private let repo: NotebookRepository
    @StateObject private var vaultSync: VaultSyncStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var notes: [NotebookMeta] = []
    @State private var folders: [Folder] = []
    @State private var folderID: String?
    @State private var trash = false
    @State private var query = ""
    @State private var mode: NoteMode?
    @State private var byTitle = false
    @State private var editing: NotebookMeta?
    @State private var editedNoteID: String?
    @State private var pendingNote: NotebookMeta?
    @State private var form: LibraryForm?
    @State private var message: String?
    @State private var transfer = NotebookTransfer()
    @State private var pendingPickVault = false
    @State private var deleteBothTarget: (note: NotebookMeta, permanent: Bool)?

    init() {
        let repo = NotebookRepository(rootURL: URL.applicationSupportDirectory.appending(path: "Tulis"))
        self.repo = repo
        _vaultSync = StateObject(wrappedValue: VaultSyncStore(repo: repo))
    }

    private enum SyncScope {
        case none, all, ids([String])
    }

    private var folder: Folder? { folders.first { $0.id == folderID } }
    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visibleNotes: [NotebookMeta] {
        let matches = notes.filter {
            (mode == nil || mode == $0.mode) &&
            (search.isEmpty ? (trash || $0.folderId == folderID) : $0.title.localizedCaseInsensitiveContains(search))
        }
        return byTitle ? matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } : matches
    }

    private var visibleFolders: [Folder] {
        trash ? [] : folders.filter {
            search.isEmpty ? $0.parentId == folderID : $0.name.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Jenis catatan", selection: $mode) {
                    Text("Semua").tag(nil as NoteMode?)
                    Text("Tak hingga").tag(NoteMode.infinite as NoteMode?)
                    Text("Halaman").tag(NoteMode.paged as NoteMode?)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 280), spacing: 16)], spacing: 24) {
                        ForEach(visibleFolders) { item in
                            folderCell(item)
                        }
                        ForEach(visibleNotes) { note in
                            noteCell(note)
                        }
                    }
                    .padding()
                    if visibleNotes.isEmpty && visibleFolders.isEmpty {
                        ContentUnavailableView(search.isEmpty ? (trash ? "Sampah kosong" : "Belum ada catatan") : "Tidak ada hasil",
                                               systemImage: trash ? "trash" : "book.closed")
                    }
                }
            }
            .background(Color(uiColor: TulisPalette.uiCanvas))
            .navigationTitle(trash ? "Sampah" : folder?.name ?? "Tulis")
            .searchable(text: $query, prompt: "Cari catatan dan folder")
            .fileImporter(isPresented: $vaultSync.pickingVault, allowedContentTypes: [.folder]) { result in
                vaultSync.handlePickedFolder(result)
            }
            .sheet(isPresented: $vaultSync.showingVaultSheet, onDismiss: {
                if pendingPickVault {
                    pendingPickVault = false
                    vaultSync.pickingVault = true
                }
            }) {
                VaultSettingsSheet(
                    store: vaultSync,
                    onLibraryChanged: { reload() },
                    onRequestPickVault: { pendingPickVault = true }
                )
            }
            .confirmationDialog(
                deleteBothTarget?.permanent == true ? "Hapus permanen dari perangkat dan vault?" : "Hapus dari perangkat dan vault?",
                isPresented: Binding(
                    get: { deleteBothTarget != nil },
                    set: { if !$0 { deleteBothTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = deleteBothTarget {
                    Button(
                        target.permanent ? "Hapus permanen dan dari vault" : "Hapus di perangkat dan vault",
                        role: .destructive
                    ) {
                        deleteFromDeviceAndVault(target.note, permanent: target.permanent)
                        deleteBothTarget = nil
                    }
                }
                Button("Batal", role: .cancel) { deleteBothTarget = nil }
            } message: {
                Text(
                    deleteBothTarget?.permanent == true
                    ? "Catatan .md, gambar, dan cadangan notebook ini di vault serta di sampah akan dihapus permanen."
                    : "Catatan .md, gambar, dan cadangan notebook ini di vault akan dihapus permanen. Notebook di perangkat masuk sampah."
                )
            }
            .alert("Vault", isPresented: Binding(
                get: { vaultSync.errorMessage != nil },
                set: { if !$0 { vaultSync.errorMessage = nil } }
            )) {
                Button("Tutup") { vaultSync.errorMessage = nil }
            } message: {
                Text(vaultSync.errorMessage ?? "")
            }
            .toolbar {
                if trash || folder != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Kembali", systemImage: "chevron.left") {
                            if trash { trash = false } else { folderID = folder?.parentId }
                            query = ""
                            reload()
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if vaultSync.status.phase != .notConfigured {
                        VaultStatusChip(status: vaultSync.status) {
                            vaultSync.showingVaultSheet = true
                        }
                    }
                    Menu {
                        Picker("Urutkan", selection: $byTitle) {
                            Text("Terbaru").tag(false)
                            Text("Judul").tag(true)
                        }
                        if !trash {
                            Button("Impor .tulis", systemImage: "square.and.arrow.down") { transfer.importing = true }
                            Button("Cadangan vault", systemImage: "icloud") { vaultSync.showingVaultSheet = true }
                            Button("Sampah", systemImage: "trash") {
                                trash = true
                                query = ""
                                mode = nil
                                reload()
                            }
                        } else {
                            Button("Cadangan vault", systemImage: "icloud") { vaultSync.showingVaultSheet = true }
                        }
                    } label: { Label("Pilihan", systemImage: "ellipsis.circle") }
                }
                if !trash {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("Folder", systemImage: "folder.badge.plus") { form = .folder(nil) }
                        Spacer()
                        Button("Baru", systemImage: "plus") { form = .new }
                            .labelStyle(.titleAndIcon)
                            .buttonStyle(.borderedProminent)
                            .tint(Color(red: 0.76, green: 0.23, blue: 0.12))
                    }
                }
            }
        }
        .preferredColorScheme(.light)
        .tint(Color(uiColor: TulisPalette.uiInk))
        .onAppear {
            reload()
            vaultSync.requestSync(ids: nil)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                vaultSync.requestSync(ids: nil)
            }
        }
        .onChange(of: editing?.id) { _, newID in
            if let newID {
                editedNoteID = newID
            }
        }
        .fullScreenCover(item: $editing, onDismiss: {
            reload()
            if let closedID = editedNoteID {
                editedNoteID = nil
                vaultSync.requestSync(ids: [closedID])
            } else {
                vaultSync.requestSync(ids: nil)
            }
        }) { note in
            EditorSession(repo: repo, note: note)
        }
        .sheet(item: $form, onDismiss: {
            editing = pendingNote
            pendingNote = nil
        }) { action in
            LibraryFormView(action: action, repo: repo, folderID: folderID, initialMode: mode ?? .infinite) { created in
                form = nil
                reload()
                if let created {
                    query = ""
                    mode = nil
                    pendingNote = created
                    vaultSync.requestSync(ids: [created.id])
                } else {
                    switch action {
                    case .note(let note):
                        vaultSync.requestSync(ids: [note.id])
                    case .folder(let item) where item != nil:
                        vaultSync.requestSync(ids: nil)
                    case .removeFolder:
                        vaultSync.requestSync(ids: nil)
                    default:
                        break
                    }
                }
            }
        }
        .modifier(TransferUI(transfer: $transfer, repo: repo, folderID: folderID, message: $message) {
            query = ""
            mode = nil
            reload()
            vaultSync.requestSync(ids: nil)
        })
        .alert("Tulis", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("Tutup") {}
        } message: { Text(message ?? "") }
    }

    private func reload() {
        folders = repo.listFolders()
        notes = trash ? repo.listTrash().map(\.meta) : repo.list()
    }

    private func update(_ operation: () throws -> Void, sync: SyncScope = .none) {
        do {
            try operation()
            switch sync {
            case .none:
                break
            case .all:
                vaultSync.requestSync(ids: nil)
            case .ids(let ids):
                vaultSync.requestSync(ids: ids)
            }
        } catch {
            message = "Perubahan gagal disimpan. \(error.localizedDescription)"
        }
        reload()
    }

    private func deleteFromDeviceAndVault(_ note: NotebookMeta, permanent: Bool) {
        do {
            if permanent {
                try repo.deleteForever(id: note.id)
            } else {
                try repo.softDelete(id: note.id)
            }
            reload()
        } catch {
            message = "Perubahan gagal disimpan. \(error.localizedDescription)"
            reload()
            return
        }
        Task {
            let result = await vaultSync.deleteFromVault(ids: [note.id])
            if case .failure(let error) = result {
                vaultSync.errorMessage = error.errorDescription ?? "Gagal menghapus di vault"
            }
        }
    }

    private func folderCell(_ item: Folder) -> some View {
        HStack {
            Button {
                folderID = item.id
                query = ""
            } label: {
                Label(item.name, systemImage: "folder.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Menu {
                Button("Ganti nama") { form = .folder(item) }
                moveMenu(excluding: repo.descendantFolderIds(id: item.id).union([item.id])) { destination in
                    if !repo.moveFolder(id: item.id, newParentId: destination) {
                        message = "Folder gagal dipindahkan. Periksa apakah namanya sudah dipakai."
                    } else {
                        vaultSync.requestSync(ids: nil)
                    }
                }
                Button("Hapus folder", role: .destructive) { form = .removeFolder(item) }
            } label: { Label("Pilihan folder", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
        }
        .padding(12)
        .background(Color(uiColor: TulisPalette.uiYellow).opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
    }

    private func moveMenu(
        excluding: Set<String> = [],
        sync: SyncScope = .none,
        move: @escaping (String?) throws -> Void
    ) -> some View {
        Menu("Pindahkan ke") {
            Button("Beranda") { update({ try move(nil) }, sync: sync) }
            ForEach(folders.filter { !excluding.contains($0.id) }) { destination in
                Button(repo.folderPath(folderId: destination.id).map(\.name).joined(separator: " / ")) {
                    update({ try move(destination.id) }, sync: sync)
                }
            }
        }
    }

    private func noteCell(_ note: NotebookMeta) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                if trash {
                    update({ try repo.restore(id: note.id) }, sync: .ids([note.id]))
                } else {
                    editing = note
                }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    NoteThumbnail(repo: repo, note: note, trash: trash)
                        .id("\(note.id)-\(note.updatedAt)-\(trash)")
                    Text(note.title).font(.headline).lineLimit(2)
                }
            }
            .accessibilityHint(trash ? "Pulihkan catatan" : "Buka catatan")
            HStack(spacing: 4) {
                Text(note.mode == .paged ? "\(note.pageCount) hal." : "Tak hingga")
                Text("·")
                Text(Date(timeIntervalSince1970: Double(note.updatedAt) / 1000), format: .dateTime.day().month())
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                if trash {
                    Button("Pulihkan") { update({ try repo.restore(id: note.id) }, sync: .ids([note.id])) }
                    Button("Hapus permanen", role: .destructive) { form = .erase(note) }
                    if vaultSync.isVaultActive {
                        Button("Hapus permanen dan dari vault", role: .destructive) {
                            deleteBothTarget = (note, true)
                        }
                    }
                } else {
                    Button("Ubah catatan") { form = .note(note) }
                    moveMenu(sync: .ids([note.id])) { destination in
                        guard try repo.moveNotebook(id: note.id, folderId: destination) else {
                            throw NotebookRepositoryError.notFound(note.id)
                        }
                    }
                    ForEach(ExportKind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { transfer.start(note, kind: kind) }
                    }
                    Button("Pindah ke sampah", role: .destructive) { update { try repo.softDelete(id: note.id) } }
                    if vaultSync.isVaultActive {
                        Button("Hapus dan hapus dari vault", role: .destructive) {
                            deleteBothTarget = (note, false)
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 36, height: 36).background(.regularMaterial, in: Circle())
            }
            .accessibilityLabel("Pilihan catatan")
            .padding(4)
        }
    }
}

private struct NoteThumbnail: View {
    let repo: NotebookRepository
    let note: NotebookMeta
    let trash: Bool
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(red: 0.92, green: 0.88, blue: 0.79)
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: trash ? "arrow.uturn.backward" : note.mode == .paged ? "doc" : "infinity")
                    .font(.title).foregroundStyle(.secondary)
            }
        }
        .frame(height: 116)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .task {
            let url = trash ? repo.trashThumbFile(id: note.id) : repo.thumbFile(id: note.id)
            let data = await Task.detached { try? Data(contentsOf: url) }.value
            if let data { image = UIImage(data: data) }
        }
    }
}

private struct EditorSession: View {
    @StateObject private var model: EditorViewModel

    init(repo: NotebookRepository, note: NotebookMeta) {
        _model = StateObject(wrappedValue: EditorViewModel(repository: repo, pageStore: BinaryPageStore(repository: repo), meta: note))
    }

    var body: some View { EditorInfiniteView(viewModel: model) }
}
#endif
