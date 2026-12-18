import Foundation
import Testing
@testable import TulisCore

@Suite struct LibraryTests {
    private let repo = NotebookRepository(rootURL: URL.temporaryDirectory.appending(path: UUID().uuidString))

    @Test func restoreTidakMenimpaCatatan() throws {
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let original = try repo.create(mode: .infinite)
        try repo.softDelete(id: original.id)
        let copy = try repo.create(id: original.id, title: "Salinan", mode: .paged)
        #expect(throws: CocoaError.self) { try repo.restore(id: original.id) }
        #expect(throws: CocoaError.self) { try repo.softDelete(id: original.id) }
        #expect(repo.list() == [copy])
        #expect(repo.listTrash().first?.meta == original)
    }

    @Test func gagalBacaTidakDianggapKosong() throws {
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let note = try repo.create(mode: .infinite)
        try FileManager.default.createDirectory(at: repo.pageFile(id: note.id, index: 0), withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) { try BinaryPageStore(repository: repo).load(notebookId: note.id, pageIndex: 0) }
    }

    @Test func hapusHalamanMenggeserIsiDanThumbnail() throws {
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        var note = try repo.create(mode: .paged)
        note.pageCount = 3
        try repo.writeMeta(meta: note)
        for index in 0..<3 {
            try repo.writePage(id: note.id, index: index, data: Data([UInt8(index)]))
            try repo.writePageThumb(id: note.id, index: index, data: Data([UInt8(index)]))
        }
        try repo.deletePage(id: note.id, index: 0, pageCount: 3)
        #expect(repo.readPage(id: note.id, index: 0) == Data([1]))
        #expect(repo.readThumb(id: note.id) == Data([1]))
        #expect(repo.readPage(id: note.id, index: 1) == Data([2]))
        #expect(repo.readPage(id: note.id, index: 2) == nil)
        #expect(repo.readMeta(id: note.id)?.pageCount == 2)
        #expect(throws: NotebookRepositoryError.self) { try repo.deletePage(id: note.id, index: 1, pageCount: 3) }
    }

    @Test func vaultMenjagaTulisanPengguna() throws {
        let note = NotebookMeta(id: "abc", title: "Tes", mode: .paged, pageCount: 2, updatedAt: 1)
        let md = try VaultMarkdown.render(note, folder: "Kuliah", hash: "v2:aa")
        let custom = md.replacingOccurrences(of: "tulis-id:", with: "tags: [tes]\ntulis-id:") + "Kesimpulan\n"
        let updated = try VaultMarkdown.render(note, folder: "", hash: "v2:bb", existing: custom)
        #expect(updated.contains("tags: [tes]"))
        #expect(updated.contains("![](_assets/abc/p002.png)"))
        #expect(updated.hasSuffix("Kesimpulan\n"))
        #expect(!updated.contains("tulis-folder:"))
        #expect(throws: CocoaError.self) { try VaultMarkdown.render(note, folder: "", hash: "", existing: "Catatan lain") }
        #expect(VaultMarkdown.fileStem("../A:#B") == "AB")
    }

    @Test func imporZIPJavaMenjagaHalamanAndroid() throws {
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let dir = try #require(Bundle.module.resourceURL).appending(path: "Fixtures")
        let url = dir.appending(path: "android_java_v2.tulis")
        let first = try repo.importArchive(from: url, folderID: nil)
        let second = try repo.importArchive(from: url, folderID: nil)
        #expect(first.id != second.id)
        #expect(first.mode == .paged)
        #expect(first.paperStyle == .lines)
        #expect(repo.readPage(id: first.id, index: 0) == (try Data(contentsOf: dir.appending(path: "paged_v2_page_0.bin"))))
    }

    @Test func halamanGambarV3() throws {
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let meta = try repo.create(mode: .paged)
        let image = try PageImage(name: "img_a9993e364706816aba3e25717850c26c9cd0d89d.png", cx: 10, cy: 15,
                                  width: 25, height: 100, rotationDeg: 45)
        let page = PageContent(images: [image])
        let data = PageCodec.encode(page)
        #expect(PageCodec.pageVersion(data) == 3)
        #expect(try PageCodec.decode(data) == page)
        #expect(throws: PageCodecError.self) { try PageCodec.decode(data.dropLast()) }
        try repo.writePage(id: meta.id, index: 0, data: data)
        let dir = repo.notebookDir(id: meta.id)
        try Data("abc".utf8).write(to: dir.appending(path: image.name))
        let url = repo.rootURL.appending(path: "gambar.tulis")
        try NotebookArchive.pack(directory: dir, to: url)
        let copy = try repo.importArchive(from: url, folderID: nil)
        let imported = repo.notebookDir(id: copy.id).appending(path: image.name)
        #expect(try Data(contentsOf: imported) == Data("abc".utf8))
    }

    @Test func sisipHalamanTidakMenimpaIsi() throws {
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let note = try repo.create(mode: .paged)
        try repo.writePage(id: note.id, index: 0, data: Data([1]))
        try repo.insertPage(id: note.id, index: 0, pageCount: 2, data: Data([2]))
        #expect(repo.readPage(id: note.id, index: 0) == Data([2]))
        #expect(repo.readPage(id: note.id, index: 1) == Data([1]))
        #expect(repo.readMeta(id: note.id)?.pageCount == 2)
    }

    @Test func zipRusakTidakMengubahCatatan() throws {
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let note = try repo.create(mode: .infinite)
        let archive = repo.rootURL.appending(path: "rusak.tulis")
        let directory = repo.notebookDir(id: note.id)
        try NotebookArchive.pack(directory: directory, to: archive)
        var bytes = try Data(contentsOf: archive)
        bytes[50] ^= 1
        try bytes.write(to: archive)
        #expect(throws: NotebookArchiveError.self) { try repo.importArchive(from: archive, folderID: nil) }
        #expect(throws: CocoaError.self) { try NotebookArchive.unpack(from: archive, to: directory) }
        try (Data(repeating: 0, count: 64) + Data([0x50, 0x4b, 5, 6])).write(to: archive)
        #expect(throws: NotebookArchiveError.self) { try repo.importArchive(from: archive, folderID: nil) }
        #expect(repo.list() == [note])
    }
}
