import Foundation
import Testing
@testable import TulisCore

@Suite struct PagedNotebookTests {
    private enum TestError: Error {
        case corruptPage
        case diskFull
    }

    private func makeTempRepository() throws -> (NotebookRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tulis_paged_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (NotebookRepository(rootURL: dir), dir)
    }

    private func sampleStroke(x: Float, y: Float) -> Stroke {
        Stroke(
            brushKind: .pen,
            colorArgb: -13949372,
            sizePx: 4.0,
            strokeToWorld: .identity,
            toolType: .stylus,
            strokeUnitLengthCm: 0,
            points: [
                StrokePoint(x: x, y: y, elapsedTimeMillis: 0, pressure: 0.5),
                StrokePoint(x: x + 40, y: y + 20, elapsedTimeMillis: 30, pressure: 0.6)
            ]
        )
    }

    private func sampleImage(name: String = "img_0123456789abcdef0123456789abcdef01234567.png") throws -> PageImage {
        try PageImage(name: name, cx: 200, cy: 300, width: 120, height: 80, rotationDeg: 15)
    }

    @Test func portraitDanLandscapePageStackGeometry() {
        let portrait = PageStack(pageCount: 4, orientation: .portrait)
        #expect(portrait.pageWidth == 1000)
        #expect(portrait.pageHeight == 1414)
        #expect(portrait.gap == 48)
        #expect(portrait.offsetY(for: 0) == 0)
        #expect(portrait.offsetY(for: 1) == 1462)
        #expect(portrait.offsetY(for: 2) == 2924)
        #expect(portrait.totalHeight() == 4 * 1414 + 3 * 48)

        #expect(portrait.pageAt(worldY: -1) == nil)
        #expect(portrait.pageAt(worldY: 0) == 0)
        #expect(portrait.pageAt(worldY: 1414) == 0)
        #expect(portrait.pageAt(worldY: 1415) == nil) // di dalam gap 48pt
        #expect(portrait.pageAt(worldY: 1461) == nil)
        #expect(portrait.pageAt(worldY: 1462) == 1)

        let hit = portrait.hitPage(worldX: 250, worldY: 1562)
        #expect(hit?.pageIndex == 1)
        #expect(hit?.localX == 250)
        #expect(hit?.localY == 100)
        #expect(portrait.hitPage(worldX: 1001, worldY: 1562) == nil)

        let landscape = PageStack(pageCount: 3, orientation: .landscape)
        #expect(landscape.pageWidth == 1414)
        #expect(landscape.pageHeight == 1000)
        #expect(landscape.offsetY(for: 2) == 2096)
        #expect(landscape.totalHeight() == 3 * 1000 + 2 * 48)
    }

    @Test func visibleRangeVisiblePageIndexDanWindowHysteresis() {
        let stack = PageStack(pageCount: 10, orientation: .portrait)

        // Sebagian besar halaman 2 terlihat (70% halaman 2, 20% halaman 1)
        let top = stack.offsetY(for: 1) + 1200
        let bottom = stack.offsetY(for: 2) + 900
        #expect(stack.visibleRange(top: top, bottom: bottom) == 1...2)
        #expect(stack.visiblePageIndex(top: top, bottom: bottom) == 2)

        let window = stack.loadWindow(top: top, bottom: bottom)
        #expect(window == 0...3)
        #expect(!stack.shouldEvict(pageIndex: 0, window: window))
        #expect(!stack.shouldEvict(pageIndex: 4, window: window)) // buffer +1 di luar window
        #expect(stack.shouldEvict(pageIndex: 5, window: window))

        // Saat zoom out sehingga halaman 0 dan 1 sama-sama 100% terlihat, preferredIndex dipertahankan
        #expect(stack.visiblePageIndex(top: -100, bottom: 3500, preferredIndex: 1) == 1)
    }

    @Test func reopenViewportDanScrollToPageDanClamping() {
        let stack = PageStack(pageCount: 8, orientation: .portrait)

        // Kasus 1: viewport default (1, 0, 0) dari notebook baru/Android membuka ke lastPage = 4
        let androidReopen = stack.reopenViewport(
            savedScale: 1.0,
            savedTx: 0.0,
            savedTy: 0.0,
            lastPage: 4,
            viewWidth: 800,
            viewHeight: 1200,
            topInset: 44,
            bottomInset: 34
        )
        let visTop = Float(ViewportMapping.screenToWorld(screenX: 0, screenY: 0, scale: androidReopen.scale, tx: androidReopen.tx, ty: androidReopen.ty).worldY)
        let visBottom = Float(ViewportMapping.screenToWorld(screenX: 800, screenY: 1200, scale: androidReopen.scale, tx: androidReopen.tx, ty: androidReopen.ty).worldY)
        #expect(stack.visiblePageIndex(top: visTop, bottom: visBottom) == 4)

        // Kasus 2: viewport tersimpan iOS yang masih menampilkan lastPage = 5 dipertahankan persis
        let customScale: Float = 0.75
        let scrolled = stack.scrollToPageViewport(
            pageIndex: 5,
            scale: customScale,
            currentTx: 25,
            viewWidth: 800,
            viewHeight: 1200,
            topMargin: 150
        )
        let iosReopen = stack.reopenViewport(
            savedScale: customScale,
            savedTx: scrolled.tx,
            savedTy: scrolled.ty,
            lastPage: 5,
            viewWidth: 800,
            viewHeight: 1200,
            topInset: 44,
            bottomInset: 34
        )
        #expect(abs(iosReopen.scale - customScale) < 0.001)
        #expect(abs(iosReopen.tx - scrolled.tx) < 0.001)
        #expect(abs(iosReopen.ty - scrolled.ty) < 0.001)

        // Kasus 3: viewport legacy single-page (ty dekat halaman 0 padahal lastPage = 6) fallback ke halaman 6
        let legacyReopen = stack.reopenViewport(
            savedScale: 0.7,
            savedTx: 50,
            savedTy: 160,
            lastPage: 6,
            viewWidth: 800,
            viewHeight: 1200,
            topInset: 44,
            bottomInset: 34
        )
        let legTop = Float(ViewportMapping.screenToWorld(screenX: 0, screenY: 0, scale: legacyReopen.scale, tx: legacyReopen.tx, ty: legacyReopen.ty).worldY)
        let legBottom = Float(ViewportMapping.screenToWorld(screenX: 800, screenY: 1200, scale: legacyReopen.scale, tx: legacyReopen.tx, ty: legacyReopen.ty).worldY)
        #expect(stack.visiblePageIndex(top: legTop, bottom: legBottom) == 6)
    }

    @Test func koordinatLokalStrokeRoundTripAntarHalaman() {
        let stack = PageStack(pageCount: 5, orientation: .landscape)
        let localStroke = sampleStroke(x: 120, y: 80)

        let worldStroke = stack.localToWorld(stroke: localStroke, pageIndex: 3)
        let expectedOffset = stack.offsetY(for: 3)
        let worldBounds = worldStroke.worldBounds(includingStrokeWidth: false)
        #expect(worldBounds != nil)
        #expect(abs((worldBounds?.top ?? 0) - (80 + expectedOffset)) < 0.01)

        let recovered = stack.worldToLocal(stroke: worldStroke, pageIndex: 3)
        let localBounds = recovered.worldBounds(includingStrokeWidth: false)
        #expect(abs((localBounds?.left ?? 0) - 120) < 0.01)
        #expect(abs((localBounds?.top ?? 0) - 80) < 0.01)
    }

    @Test func lazyLoadingDanEvictionMenungguSaveHalamanDirty() throws {
        var pages: [Int: PageContent] = [
            0: PageContent(strokes: [sampleStroke(x: 10, y: 10)]),
            1: PageContent(strokes: [sampleStroke(x: 20, y: 20)]),
            7: PageContent(strokes: [sampleStroke(x: 30, y: 30)])
        ]
        var coordinator = PagedNotebookCoordinator(pageCount: 10, orientation: .portrait, initialPageIndex: 0)

        let firstLoad = coordinator.updateWindow(0...1) { idx in pages[idx] }
        #expect(firstLoad.loadedIndices == [0, 1])
        #expect(coordinator.residentPages.count == 2)

        // Tandai halaman 0 dirty, halaman 1 bersih
        coordinator.updatePageContent(0, content: PageContent(strokes: [sampleStroke(x: 55, y: 55)]), markDirty: true)

        // Scroll jauh ke window 6...8: halaman 1 bersih langsung evict, halaman 0 dirty masuk dirtyEvictionCandidates
        let secondLoad = coordinator.updateWindow(6...8) { idx in pages[idx] }
        #expect(secondLoad.loadedIndices == [6, 7, 8])
        #expect(secondLoad.evictedIndices == [1])
        #expect(secondLoad.dirtyEvictionCandidates == [0])
        #expect(coordinator.residentPages[0] != nil)
        #expect(coordinator.pendingEvictions.contains(0))

        // Simpan dirty page, baru evict halaman 0
        let saveRes = coordinator.saveDirtyPages { idx, content in
            pages[idx] = content
        }
        #expect(saveRes.saved == [0])
        #expect(saveRes.failed.isEmpty)
        _ = coordinator.markEvictedWithHistory(0, hasHistory: true)
        #expect(coordinator.residentPages[0] == nil)
        #expect(coordinator.evictedHistoryPages == [0])
        #expect(pages[0]?.strokes.first?.points.first?.x == 55)
    }

    @Test func crossPageUndoRedoDanReplaceObjectsMenjagaGambarDanTeks() throws {
        var coordinator = PagedNotebookCoordinator(pageCount: 4, orientation: .portrait, initialPageIndex: 0)
        _ = coordinator.updateWindow(0...2) { _ in PageContent() }

        let text = TextItem(x: 50, y: 60, sizeWorld: 24, colorArgb: -13949372, widthWorld: 300, text: "Catatan")
        let img = try sampleImage()

        // Edit objek di halaman 0
        let changed = coordinator.replaceObjects(texts: [text], images: [img], onPage: 0)
        #expect(changed)
        coordinator.recordUndoAction(onPage: 0)

        // Gambar stroke di halaman 0 (texts & images tetap terjaga)
        let existing0 = coordinator.residentPages[0]!
        let withStroke0 = PageContent(strokes: [sampleStroke(x: 100, y: 100)], texts: existing0.texts, images: existing0.images)
        coordinator.updatePageContent(0, content: withStroke0, markDirty: true)
        coordinator.recordUndoAction(onPage: 0)

        // Gambar stroke di halaman 2
        let withStroke2 = PageContent(strokes: [sampleStroke(x: 200, y: 200)])
        coordinator.updatePageContent(2, content: withStroke2, markDirty: true)
        coordinator.recordUndoAction(onPage: 2)

        // Urutan undo lintas halaman: halaman 2 -> halaman 0 -> halaman 0
        #expect(coordinator.popUndoPage { _ in true } == 2)
        #expect(coordinator.popUndoPage { _ in true } == 0)
        #expect(coordinator.popRedoPage { _ in true } == 0)
        #expect(coordinator.residentPages[0]?.texts == [text])
        #expect(coordinator.residentPages[0]?.images == [img])
    }

    @Test func sisipDanHapusHalamanMenggeserStateDanHistory() throws {
        var coordinator = PagedNotebookCoordinator(pageCount: 3, orientation: .portrait, initialPageIndex: 1)
        let p0 = PageContent(strokes: [sampleStroke(x: 10, y: 10)])
        let p2 = PageContent(strokes: [sampleStroke(x: 30, y: 30)])
        _ = coordinator.updateWindow(0...2) { idx in
            idx == 0 ? p0 : (idx == 2 ? p2 : PageContent())
        }
        coordinator.updatePageContent(2, content: p2, markDirty: true)
        coordinator.recordUndoAction(onPage: 2)

        // Sisip halaman baru di index 1 -> halaman 2 lama bergeser ke index 3
        coordinator.applyInsertPage(at: 1, content: PageContent())
        #expect(coordinator.stack.pageCount == 4)
        #expect(coordinator.currentPageIndex == 1)
        #expect(coordinator.residentPages[3] == p2)
        #expect(coordinator.dirtyPages.contains(3))
        #expect(coordinator.undoOrder == [3])

        // Hapus halaman di index 1 -> halaman 3 kembali ke index 2
        let next = coordinator.applyDeletePage(at: 1)
        #expect(coordinator.stack.pageCount == 3)
        #expect(next == 1)
        #expect(coordinator.residentPages[2] == p2)
        #expect(coordinator.dirtyPages.contains(2))
        #expect(coordinator.undoOrder == [2])
    }

    @Test func errorBacaDanSimpanTidakMenimpaFileAsli() throws {
        let (repo, tempDir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let meta = try repo.create(title: "Uji Paged Error", mode: .paged, orientation: .portrait)
        let store = BinaryPageStore(repository: repo)

        let page0 = PageContent(strokes: [sampleStroke(x: 40, y: 50)])
        try store.save(notebookId: meta.id, pageIndex: 0, content: page0)

        // Tulis byte korup/versi masa depan di page_1.bin
        let corruptBytes = Data([0x54, 0x4C, 0x50, 0x31, 99, 0, 0, 0])
        try repo.writePage(id: meta.id, index: 1, data: corruptBytes)

        var coordinator = PagedNotebookCoordinator(pageCount: 2, orientation: .portrait, initialPageIndex: 0)
        let update = coordinator.updateWindow(0...1) { idx in
            try store.load(notebookId: meta.id, pageIndex: idx)
        }
        #expect(update.loadedIndices == [0])
        #expect(update.failedIndices == [1])
        #expect(coordinator.failedPages[1] != nil)

        // Upaya replaceObjects / save pada halaman 1 yang gagal ditolak; halaman 0 tetap bisa diubah & disimpan
        let text0 = TextItem(x: 20, y: 30, sizeWorld: 20, colorArgb: -13949372, widthWorld: 200, text: "Aman")
        let failedEdit = coordinator.replaceObjects(texts: [text0], images: [], onPage: 1)
        let okEdit = coordinator.replaceObjects(texts: [text0], images: [], onPage: 0)
        #expect(!failedEdit)
        #expect(okEdit)

        let saveRes = coordinator.saveDirtyPages { idx, content in
            try store.save(notebookId: meta.id, pageIndex: idx, content: content)
        }
        #expect(saveRes.saved == [0])
        #expect(saveRes.failed.isEmpty)

        // Verifikasi byte korup di page_1.bin tidak tertimpa
        let diskPage1 = try repo.loadPageData(id: meta.id, index: 1)
        #expect(diskPage1 == corruptBytes)
        let diskPage0 = try store.load(notebookId: meta.id, pageIndex: 0)
        #expect(diskPage0?.texts == [text0])

        // Simulasi gagal simpan halaman 0: dirtyPages harus tetap ada dan eviction tertahan
        coordinator.updatePageContent(0, content: PageContent(strokes: [sampleStroke(x: 90, y: 90)]), markDirty: true)
        let failedSave = coordinator.saveDirtyPages { _, _ in
            throw TestError.diskFull
        }
        #expect(failedSave.failed == [0])
        #expect(coordinator.dirtyPages.contains(0))
    }
}
