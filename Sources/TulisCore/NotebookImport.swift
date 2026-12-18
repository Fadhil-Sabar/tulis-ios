import Foundation

extension NotebookRepository {
    @discardableResult
    public func importArchive(from url: URL, folderID: String?) throws -> NotebookMeta {
        let fm = FileManager.default
        let staging = rootURL.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        let summary = try NotebookArchive.unpack(from: url, to: staging)
        let file = staging.appendingPathComponent("meta.json")
        guard var meta = NotebookMeta.parse(data: try Data(contentsOf: file)),
              (1...NotebookArchive.maxEntries).contains(meta.pageCount),
              meta.pageCount == summary.pageCount, meta.mode == .paged || meta.pageCount == 1 else {
            throw NotebookArchiveError.metadataMismatch
        }
        guard meta.vpTx.isFinite, meta.vpTy.isFinite else { throw NotebookArchiveError.metadataMismatch }
        meta.id = UUID().uuidString.lowercased()
        meta.folderId = folderID
        meta.lastPage = min(max(meta.lastPage, 0), meta.pageCount - 1)
        if !(0.01...100).contains(meta.vpScale) { meta.vpScale = 1 }
        try meta.serialize().write(to: file, options: .atomic)
        let preview = staging.appendingPathComponent("thumb.webp")
        if fm.fileExists(atPath: preview.path) {
            try fm.moveItem(at: preview, to: staging.appendingPathComponent("thumb.png"))
        }
        let manifest = staging.appendingPathComponent("manifest.json")
        if fm.fileExists(atPath: manifest.path) { try fm.removeItem(at: manifest) }
        try fm.createDirectory(at: notebooksDir, withIntermediateDirectories: true)
        try fm.moveItem(at: staging, to: notebookDir(id: meta.id))
        return meta
    }
}
