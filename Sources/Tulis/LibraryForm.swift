#if canImport(UIKit)
import SwiftUI
import TulisCore

enum LibraryForm: Identifiable {
    case new, note(NotebookMeta), folder(Folder?), erase(NotebookMeta), removeFolder(Folder)

    var id: String {
        switch self {
        case .new: "Catatan baru"
        case .note: "Ubah catatan"
        case .folder(let item): item == nil ? "Folder baru" : "Ganti nama folder"
        case .erase: "Hapus permanen"
        case .removeFolder: "Hapus folder"
        }
    }
}

struct LibraryFormView: View {
    let action: LibraryForm
    let repo: NotebookRepository
    let folderID: String?
    let initialMode: NoteMode
    let finish: (NotebookMeta?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var mode = NoteMode.infinite
    @State private var orientation = PageOrientation.portrait
    @State private var paper = PaperStyle.dots
    @State private var spacing: Float = 28
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                switch action {
                case .new, .note:
                    TextField("Judul catatan", text: $name)
                    if case .new = action {
                        Picker("Jenis", selection: $mode) {
                            Text("Tak hingga").tag(NoteMode.infinite)
                            Text("Halaman").tag(NoteMode.paged)
                        }
                        .onChange(of: mode) { _, value in paper = value == .paged ? .plain : .dots }
                        if mode == .paged {
                            Picker("Orientasi", selection: $orientation) {
                                Text("Potret").tag(PageOrientation.portrait)
                                Text("Lanskap").tag(PageOrientation.landscape)
                            }
                        }
                    }
                    Picker("Kertas", selection: $paper) {
                        Text("Polos").tag(PaperStyle.plain)
                        Text("Titik").tag(PaperStyle.dots)
                        Text("Kotak-kotak").tag(PaperStyle.grid)
                        Text("Bergaris").tag(PaperStyle.lines)
                    }
                    if paper != .plain {
                        Stepper("Jarak pola \(Int(spacing))", value: $spacing, in: 12...120)
                    }
                    Button("Simpan", action: save)
                case .folder:
                    TextField("Nama folder", text: $name)
                    Button("Simpan", action: save)
                case .erase(let note):
                    Text("“\(note.title)” akan dihapus permanen. Tindakan ini tidak bisa dibatalkan.")
                    Button("Hapus permanen", role: .destructive, action: save)
                case .removeFolder(let item):
                    Text("Hapus folder “\(item.name)”? Isinya akan dipindah ke folder induk.")
                    Button("Hapus folder", role: .destructive, action: save)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            }
            .navigationTitle(action.id)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Batal") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            mode = initialMode
            paper = mode == .paged ? .plain : .dots
            switch action {
            case .folder(let item): name = item?.name ?? ""
            case .note(let note):
                name = note.title
                paper = note.paperStyle
                spacing = note.paperSpacing
            default: break
            }
        }
    }

    private func save() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch action {
            case .new:
                finish(try repo.create(title: title, mode: mode, orientation: orientation, folderId: folderID,
                                       paperStyle: paper, paperSpacing: spacing))
                return
            case .folder(let item):
                let saved = item.map { repo.renameFolder(id: $0.id, name: title) }
                    ?? (repo.createFolder(name: title, parentId: folderID) != nil)
                guard saved else {
                    errorMessage = "Folder gagal disimpan. Pastikan nama terisi dan belum dipakai."
                    return
                }
            case .note(var note):
                guard !title.isEmpty else { errorMessage = "Isi judul catatan."; return }
                note.title = title
                note.paperStyle = paper
                note.paperSpacing = spacing
                note.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
                try repo.writeMeta(meta: note)
            case .erase(let note): try repo.deleteForever(id: note.id)
            case .removeFolder(let item): try repo.deleteFolder(id: item.id)
            }
            finish(nil)
        } catch {
            errorMessage = "Perubahan gagal disimpan. \(error.localizedDescription)"
        }
    }
}
#endif
