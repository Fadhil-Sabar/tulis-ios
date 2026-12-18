import Foundation
import Testing
@testable import TulisCore

@Suite struct ObjectEditorTests {
    @Test func sha1DanNamaAssetSesuaiAndroid() throws {
        let data = Data("hello".utf8)
        let hex = ObjectEditorAssetStore.sha1Hex(data)
        #expect(hex == "aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")

        let name = ObjectEditorAssetStore.assetName(for: data, format: .png)
        #expect(name == "img_aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d.png")
        #expect(ObjectEditorAssetStore.isValidAssetName(name))

        let pageImage = try PageImage(name: name, cx: 100, cy: 100, width: 200, height: 150, rotationDeg: 0)
        #expect(pageImage.name == name)
    }

    @Test func deteksiFormatGambarDariHeader() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let jpg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let webp = Data("RIFF".utf8) + Data([0x10, 0x00, 0x00, 0x00]) + Data("WEBP".utf8)
        let unknown = Data("not an image".utf8)

        #expect(ObjectEditorImageFormat.detect(data: png) == .png)
        #expect(ObjectEditorImageFormat.detect(data: jpg) == .jpg)
        #expect(ObjectEditorImageFormat.detect(data: webp) == .webp)
        #expect(ObjectEditorImageFormat.detect(data: unknown) == nil)
        #expect(ObjectEditorImageFormat.from(fileExtension: ".JPEG") == .jpg)
        #expect(ObjectEditorImageFormat.from(fileExtension: "png") == .png)
        #expect(ObjectEditorImageFormat.from(fileExtension: "webp") == .webp)
        #expect(ObjectEditorImageFormat.from(fileExtension: "bmp") == nil)
    }

    @Test func simpanAssetAtomikDanDeduplikasiDanValidasiArsip() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TulisObjAsset-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = NotebookRepository(rootURL: root)
        let meta = try repo.create(id: "nb-asset", title: "Aset", mode: .paged)
        let dir = repo.notebookDir(id: meta.id)

        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03])
        let name1 = try ObjectEditorAssetStore.storeAssetDetectingFormat(
            data: pngData,
            in: dir,
            repository: repo
        )
        let name2 = try ObjectEditorAssetStore.storeAsset(
            data: pngData,
            format: .png,
            in: dir,
            repository: repo
        )
        #expect(name1 == name2)
        #expect(try Data(contentsOf: dir.appendingPathComponent(name1)) == pngData)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(name1 + ".tmp").path))

        // Integrasi dengan PageCodec + NotebookArchive
        let img = try PageImage(name: name1, cx: 500, cy: 700, width: 300, height: 200, rotationDeg: 15)
        let encoded = PageCodec.encode(PageContent(images: [img]))
        try repo.writePage(id: meta.id, index: 0, data: encoded)

        let archiveURL = root.appendingPathComponent("out.tulis")
        try NotebookArchive.pack(directory: dir, to: archiveURL)

        let unpackDir = root.appendingPathComponent("unpacked")
        let unpacked = try NotebookArchive.unpack(from: archiveURL, to: unpackDir)
        #expect(unpacked.id == meta.id)
        #expect(try Data(contentsOf: unpackDir.appendingPathComponent(name1)) == pngData)
    }

    @Test func tolakAssetKosongAtauFormatTidakDidukung() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TulisObjBad-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(throws: ObjectEditorAssetError.emptyData) {
            try ObjectEditorAssetStore.storeAsset(data: Data(), format: .png, in: dir)
        }
        #expect(throws: ObjectEditorAssetError.unsupportedFormat) {
            try ObjectEditorAssetStore.storeAssetDetectingFormat(
                data: Data("raw text".utf8),
                fallbackExtension: "heic",
                in: dir
            )
        }
    }

    @Test func fitWithinDanUkuranAwalGambar() {
        let small = ObjectEditorMath.fitWithin(pixelWidth: 800, pixelHeight: 600)
        #expect(small.width == 800)
        #expect(small.height == 600)

        let wide = ObjectEditorMath.fitWithin(pixelWidth: 4096, pixelHeight: 2048)
        #expect(wide.width == 2048)
        #expect(wide.height == 1024)

        let pagedMeta = NotebookMeta(id: "p", title: "P", mode: .paged, pageCount: 1, updatedAt: 0)
        let worldPaged = ObjectEditorMath.initialImageWorldSize(pixelWidth: 1600, pixelHeight: 800, meta: pagedMeta)
        #expect(abs(worldPaged.width - 600) < 0.01)
        #expect(abs(worldPaged.height - 300) < 0.01)

        let infMeta = NotebookMeta(id: "i", title: "I", mode: .infinite, pageCount: 1, updatedAt: 0)
        let worldInf = ObjectEditorMath.initialImageWorldSize(pixelWidth: 800, pixelHeight: 1600, meta: infMeta)
        #expect(abs(worldInf.width - 240) < 0.01)
        #expect(abs(worldInf.height - 480) < 0.01)
    }

    @Test func tambahEditPindahResizeHapusTeksPagedDanInfinite() {
        // Paged mode clamps text inside 1000 x 1414
        var paged = ObjectEditorDocument(mode: .paged, orientation: .portrait, texts: [], images: [])
        let tid = paged.addText("Halo Dunia", at: (x: 500, y: 707))
        #expect(tid != nil)
        #expect(paged.texts.count == 1)
        #expect(paged.selection == tid.map { .text($0) })

        if let id = tid {
            let updated = paged.updateText(id: id, text: "Baris 1\nBaris 2", sizeWorld: 40, widthWorld: 300, colorArgb: -4048097)
            #expect(updated)
            #expect(paged.texts[0].text == "Baris 1\nBaris 2")
            #expect(paged.texts[0].sizeWorld == 40)
            #expect(paged.texts[0].widthWorld == 300)
            #expect(paged.texts[0].colorArgb == -4048097)

            // Move beyond bottom-right gets clamped
            let movedMax = paged.moveText(id: id, dx: 5000, dy: 5000)
            #expect(movedMax)
            #expect(paged.texts[0].x == 700)
            #expect(paged.texts[0].y <= 1414 - paged.texts[0].heightWorld + 0.01)

            // Move negative gets clamped to 0
            let movedMin = paged.moveText(id: id, dx: -5000, dy: -5000)
            #expect(movedMin)
            #expect(paged.texts[0].x == 0)
            #expect(paged.texts[0].y == 0)

            // Resize clamps to min
            let resized = paged.resizeText(id: id, widthWorld: 10, sizeWorld: 2)
            #expect(resized)
            #expect(paged.texts[0].widthWorld == ObjectEditorMath.minTextWidthWorld)
            #expect(paged.texts[0].sizeWorld == ObjectEditorMath.minTextSizeWorld)

            // Delete
            let deleted = paged.deleteText(id: id)
            #expect(deleted)
            #expect(paged.texts.isEmpty)
            #expect(paged.selection == nil)
        }

        // Empty text deletes item on updateText
        let tid2 = paged.addText("Sementara", at: (x: 200, y: 200))!
        let cleared = paged.updateText(id: tid2, text: "")
        #expect(cleared)
        #expect(paged.texts.isEmpty)

        // Infinite mode allows negative and large coordinates
        var infinite = ObjectEditorDocument(mode: .infinite, orientation: .portrait, texts: [], images: [])
        let infId = infinite.addText("Bebas", at: (x: -1200, y: -800))!
        #expect(infinite.texts[0].x < -1000)
        #expect(infinite.texts[0].y < -800)
        let movedInf = infinite.moveText(id: infId, dx: -500, dy: -400)
        #expect(movedInf)
        #expect(infinite.texts[0].x < -1500)
    }

    @Test func tambahPindahResizeRotasiHapusGambar() throws {
        let validName = "img_aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d.png"
        var doc = ObjectEditorDocument(mode: .paged, orientation: .portrait, texts: [], images: [])

        let id = try doc.addImage(name: validName, pixelWidth: 1000, pixelHeight: 500, at: (x: 500, y: 707))
        #expect(doc.images.count == 1)
        #expect(doc.selection == .image(id))
        #expect(abs(doc.images[0].width - 600) < 0.01)
        #expect(abs(doc.images[0].height - 300) < 0.01)

        // Move clamped inside page
        let moved = try doc.moveImage(id: id, dx: 2000, dy: 2000)
        #expect(moved)
        #expect(abs(doc.images[0].cx - 700) < 0.01)
        #expect(abs(doc.images[0].cy - 1264) < 0.01)

        // Resize preserving aspect ratio
        let resizedPreserve = try doc.resizeImage(id: id, width: 400, height: 300, preserveAspect: true)
        #expect(resizedPreserve)
        #expect(abs(doc.images[0].width - 400) < 0.01)
        #expect(abs(doc.images[0].height - 200) < 0.01)

        // Resize below minimum clamps to minImageWorldSide
        let resizedMin = try doc.resizeImage(id: id, width: 5, height: 5, preserveAspect: false)
        #expect(resizedMin)
        #expect(doc.images[0].width == ObjectEditorMath.minImageWorldSide)
        #expect(doc.images[0].height == ObjectEditorMath.minImageWorldSide)

        // Scale image
        let scaled = try doc.scaleImage(id: id, factor: 10)
        #expect(scaled)
        #expect(abs(doc.images[0].width - 240) < 0.01)
        #expect(abs(doc.images[0].height - 240) < 0.01)

        // Rotate with snap & normalization
        let rot1 = try doc.rotateImage(id: id, rotationDeg: 93, snap: true)
        #expect(rot1)
        #expect(doc.images[0].rotationDeg == 90)
        let rot2 = try doc.rotateImage(id: id, deltaDeg: 180, snap: false)
        #expect(rot2)
        #expect(doc.images[0].rotationDeg == -90)
        let rot3 = try doc.rotateImage(id: id, rotationDeg: 270, snap: false)
        #expect(rot3)
        #expect(doc.images[0].rotationDeg == -90)

        // Delete selected
        let deleted = doc.deleteSelected()
        #expect(deleted)
        #expect(doc.images.isEmpty)
        #expect(doc.selection == nil)
    }

    @Test func hitTestRotasiDanPrioritasLapisan() throws {
        let name = "img_aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d.png"
        // 400x100 horizontal rotated 90 deg at (500, 500) -> 100 wide x 400 tall
        let rotatedImg = try PageImage(name: name, cx: 500, cy: 500, width: 400, height: 100, rotationDeg: 90)
        let text = TextItem(x: 450, y: 480, sizeWorld: 28, colorArgb: -13949372, widthWorld: 100, text: "Atas")

        var doc = ObjectEditorDocument(mode: .infinite, orientation: .portrait, texts: [text], images: [rotatedImg])

        // Point along rotated vertical axis inside image, outside text
        let hitImg = doc.select(atWorldX: 500, worldY: 650)
        #expect(hitImg == doc.imageEntries.first.map { .image($0.id) })

        // Point outside rotated box (would be inside if unrotated)
        let miss = doc.select(atWorldX: 650, worldY: 500)
        #expect(miss == nil)

        // Overlap hits text first
        let hitTxt = doc.select(atWorldX: 500, worldY: 500)
        #expect(hitTxt == doc.textEntries.first.map { .text($0.id) })
    }

    @Test func urutanLapisanMajuMundur() throws {
        let n1 = "img_aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d.png"
        let n2 = "img_0000000000000000000000000000000000000000.jpg"
        let i1 = try PageImage(name: n1, cx: 100, cy: 100, width: 100, height: 100, rotationDeg: 0)
        let i2 = try PageImage(name: n2, cx: 120, cy: 120, width: 100, height: 100, rotationDeg: 0)

        var doc = ObjectEditorDocument(mode: .infinite, orientation: .portrait, texts: [], images: [i1, i2])
        let firstId = doc.imageEntries[0].id
        doc.selection = .image(firstId)

        let movedFwd = doc.bringSelectedForward()
        #expect(movedFwd)
        #expect(doc.images.map(\.name) == [n2, n1])
        let movedFwdAgain = doc.bringSelectedForward()
        #expect(!movedFwdAgain)

        let movedBack = doc.sendSelectedBackward()
        #expect(movedBack)
        #expect(doc.images.map(\.name) == [n1, n2])
        let movedBackAgain = doc.sendSelectedBackward()
        #expect(!movedBackAgain)
    }
}
