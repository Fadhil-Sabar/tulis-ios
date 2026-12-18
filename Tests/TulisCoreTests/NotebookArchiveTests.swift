import Foundation
import Testing
@testable import TulisCore

@Suite struct NotebookArchiveTests {
    @Test func packUnpackRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TulisArchive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let notebook = root.appendingPathComponent("notebook")
        try FileManager.default.createDirectory(at: notebook, withIntermediateDirectories: true)
        let meta = NotebookMeta(id: "nb", title: "Fisika", mode: .paged, pageCount: 1, updatedAt: 1)
        try meta.serialize().write(to: notebook.appendingPathComponent("meta.json"))
        try PageCodec.encode(PageContent(strokes: [], texts: [])).write(to: notebook.appendingPathComponent("page_0.bin"))
        let archive = root.appendingPathComponent("nb.tulis")
        try NotebookArchive.pack(directory: notebook, folderPath: [(id: "f", name: "Kuliah")], appVersion: "1.0", to: archive)
        let staging = root.appendingPathComponent("staging")
        let result = try NotebookArchive.unpack(from: archive, to: staging)
        #expect(result.id == "nb")
        #expect(result.pageCount == 1)
        #expect(result.folderPath.first?.id == "f")
        let expectedHash = try NotebookArchive.contentHash(directory: notebook)
        #expect(result.hash == expectedHash)
        let unpackedPage = try Data(contentsOf: staging.appendingPathComponent("page_0.bin"))
        let sourcePage = try Data(contentsOf: notebook.appendingPathComponent("page_0.bin"))
        #expect(unpackedPage == sourcePage)
    }

    @Test func contentHashUsesAndroidSemanticDefaults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TulisHash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let json = "{\"id\":\"nb\",\"title\":\"Fisika\",\"mode\":\"PAGED\",\"pageCount\":1,\"updatedAt\":1}"
        try Data(json.utf8).write(to: root.appendingPathComponent("meta.json"))
        let hash = try NotebookArchive.contentHash(directory: root)
        #expect(hash.hasPrefix("v2:"))
        #expect(hash.count == 67)
    }

    @Test func readsRawDeflateStream() throws {
        let compressed = Data([0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00])
        #expect(try Deflate.decode(compressed, maxOutput: 5) == Data("hello".utf8))
    }

    @Test func packUnpackKeepsReferencedPng() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TulisImageArchive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let notebook = root.appendingPathComponent("notebook")
        try FileManager.default.createDirectory(at: notebook, withIntermediateDirectories: true)
        let meta = NotebookMeta(id: "nb", title: "Gambar", mode: .infinite, pageCount: 1, updatedAt: 1)
        try meta.serialize().write(to: notebook.appendingPathComponent("meta.json"))
        let imageData = Data("hello".utf8)
        let imageName = "img_aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d.png"
        try imageData.write(to: notebook.appendingPathComponent(imageName))
        let image = try PageImage(name: imageName, cx: 10, cy: 20, width: 30, height: 40, rotationDeg: 5)
        try PageCodec.encode(PageContent(images: [image])).write(to: notebook.appendingPathComponent("page_0.bin"))
        let archive = root.appendingPathComponent("nb.tulis")
        try NotebookArchive.pack(directory: notebook, to: archive)
        let staging = root.appendingPathComponent("staging")
        _ = try NotebookArchive.unpack(from: archive, to: staging)
        #expect(try Data(contentsOf: staging.appendingPathComponent(imageName)) == imageData)
    }
}
