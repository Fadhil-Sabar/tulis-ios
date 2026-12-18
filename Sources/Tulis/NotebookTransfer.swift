#if canImport(UIKit)
import SwiftUI
import TulisCore
import UniformTypeIdentifiers

enum ExportKind: String, CaseIterable {
    case archive = "Ekspor .tulis"
    case pdf = "Ekspor PDF"
    case png = "Ekspor PNG halaman terakhir dibuka"
    case vault = "Terbitkan ke vault Obsidian"
}

struct NotebookTransfer {
    var importing = false
    var pickingFolder = false
    var exporting = false
    var busy = false
    var note: NotebookMeta?
    var kind: ExportKind = .archive
    var document: ExportDocument?
    var filename = ""
    var type: UTType = .data

    mutating func start(_ note: NotebookMeta, kind: ExportKind) {
        self.note = note
        self.kind = kind
        if kind == .vault { pickingFolder = true } else { busy = true }
    }
}

struct ExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let content = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = content
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct TransferUI: ViewModifier {
    @Binding var transfer: NotebookTransfer
    let repo: NotebookRepository
    let folderID: String?
    @Binding var message: String?
    let refresh: () -> Void
    @State private var selectedURL: URL?
    @State private var overwrite = false
    @State private var confirm = false

    func body(content: Content) -> some View {
        content
            .disabled(transfer.busy)
            .overlay {
                if transfer.busy { ProgressView("Memproses…").padding().background(.regularMaterial) }
            }
            .fileImporter(isPresented: $transfer.importing, allowedContentTypes: [.data]) { result in
                select(result, importing: true)
            }
            .fileImporter(isPresented: $transfer.pickingFolder, allowedContentTypes: [.folder]) { result in
                select(result, importing: false)
            }
            .fileExporter(isPresented: $transfer.exporting, document: transfer.document,
                          contentType: transfer.type, defaultFilename: transfer.filename) { result in
                transfer.document = nil
                if case .failure(let error) = result { message = error.localizedDescription }
            }
            .confirmationDialog("Cadangan di vault berbeda. Ganti dengan versi lokal?",
                                isPresented: $confirm, titleVisibility: .visible) {
                Button("Ganti cadangan", role: .destructive) {
                    overwrite = true
                    transfer.busy = true
                }
                Button("Impor versi vault sebagai salinan") {
                    transfer.note = nil
                    transfer.busy = true
                }
                Button("Batal", role: .cancel) { selectedURL = nil }
            }
            .task(id: transfer.busy) {
                guard transfer.busy else { return }
                await process()
            }
    }

    private func select(_ result: Result<URL, Error>, importing: Bool) {
        switch result {
        case .success(let url):
            if importing { transfer.note = nil }
            selectedURL = url
            overwrite = false
            transfer.busy = true
        case .failure(let error): message = error.localizedDescription
        }
    }

    private func process() async {
        let url = selectedURL
        let access = url?.startAccessingSecurityScopedResource() == true
        defer {
            if access { url?.stopAccessingSecurityScopedResource() }
            if !confirm { selectedURL = nil }
            overwrite = false
            transfer.busy = false
        }
        do {
            guard let note = transfer.note else {
                guard var source = url else { return }
                if source.hasDirectoryPath, let id = conflictID {
                    source = source.appending(path: "Tulis/_data/\(id).tulis")
                }
                guard source.pathExtension.lowercased() == "tulis" else {
                    message = "Pilih arsip dengan ekstensi .tulis."
                    return
                }
                let imported = try await Task.detached { [repo, folderID, source] in
                    try repo.importArchive(from: source, folderID: folderID)
                }.value
                refresh()
                message = "“\(imported.title)” diimpor sebagai salinan."
                return
            }
            let stem = VaultMarkdown.fileStem(note.title)
            let data: Data
            switch transfer.kind {
            case .vault, .archive:
                let archive = try await Task.detached { [repo] in
                    let tmp = URL.temporaryDirectory.appending(path: UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    let directory = repo.notebookDir(id: note.id)
                    try NotebookArchive.pack(directory: directory, folderPath: repo.folderPath(folderId: note.folderId), to: tmp)
                    return try Data(contentsOf: tmp)
                }.value
                if transfer.kind == .vault {
                    guard let url else { return }
                    try await publish(note, archive: archive, root: url)
                    return
                }
                data = archive
                transfer.type = .data
                transfer.filename = stem + ".tulis"
            case .pdf, .png:
                let pdf = transfer.kind == .pdf
                data = try NotebookExport.render(note, repository: repo, pdf: pdf, page: pdf ? nil : note.lastPage)
                transfer.type = pdf ? .pdf : .png
                transfer.filename = stem
            }
            transfer.document = ExportDocument(data: data)
            transfer.exporting = true
        } catch NotebookExportError.emptyInfiniteNotebook {
            message = "Kanvas masih kosong."
        } catch is PageCodecError {
            message = "Halaman rusak atau versinya belum didukung di iOS."
        } catch is NotebookArchiveError {
            message = "Arsip .tulis rusak atau versinya belum didukung."
        } catch {
            message = "Operasi gagal. \(error.localizedDescription)"
        }
    }

    @State private var conflictID: String?

    private func publish(_ note: NotebookMeta, archive: Data, root: URL) async throws {
        let fm = FileManager.default
        let vault = root.appending(path: "Tulis")
        let backup = vault.appending(path: "_data/\(note.id).tulis")
        let assets = vault.appending(path: "_assets/\(note.id)")
        let hash = try await Task.detached { [repo] in
            try NotebookArchive.contentHash(directory: repo.notebookDir(id: note.id))
        }.value
        if !overwrite, fm.fileExists(atPath: backup.path), NotebookArchive.readManifest(from: backup)?.hash != hash {
            conflictID = note.id
            confirm = true
            return
        }
        let stem = VaultMarkdown.fileStem(note.title)
        var markdown = vault.appending(path: stem + ".md")
        let folder = repo.folderPath(folderId: note.folderId).map(\.name).joined(separator: "/")
        func merged(_ file: URL) throws -> String {
            let existing = fm.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : nil
            return try VaultMarkdown.render(note, folder: folder, hash: hash, existing: existing)
        }
        let text: String
        do { text = try merged(markdown) }
        catch CocoaError.fileWriteFileExists {
            markdown = vault.appending(path: "\(stem) ~\(note.id.prefix(6)).md")
            text = try merged(markdown)
        }
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        for index in 0..<note.pageCount {
            try autoreleasepool {
                let png = try NotebookExport.render(note, repository: repo, pdf: false, page: index)
                try png.write(to: assets.appending(path: VaultMarkdown.imageName(index)), options: .atomic)
            }
            await Task.yield()
        }
        try archive.write(to: backup, options: .atomic)
        try text.write(to: markdown, atomically: true, encoding: .utf8)
        message = "Tersimpan di Tulis/\(markdown.lastPathComponent)."
    }
}
#endif
