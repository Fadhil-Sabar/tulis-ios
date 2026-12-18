#if canImport(UIKit)
import PDFKit
import PencilKit
import Tulis
import TulisCore
import UIKit
import XCTest

final class EditorTests: XCTestCase {
    private var stroke: Stroke {
        Stroke(brushKind: .pen, colorArgb: -16777216, sizePx: 4, points: [
            StrokePoint(x: 100, y: 150, elapsedTimeMillis: 0),
            StrokePoint(x: 140, y: 175, elapsedTimeMillis: 20),
            StrokePoint(x: 200, y: 220, elapsedTimeMillis: 40)
        ])
    }

    @MainActor
    func testPencilKitAndPageNavigation() async throws {
        let repo = NotebookRepository(rootURL: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let note = try repo.create(mode: .paged)
        let store = BinaryPageStore(repository: repo)
        let page = PageContent(strokes: [stroke])
        try store.save(notebookId: note.id, pageIndex: 0, content: page)
        let model = EditorViewModel(repository: repo, pageStore: store, meta: note)
        let canvas = InfiniteCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        canvas.configure(mode: .paged, orientation: .portrait)
        canvas.layoutIfNeeded()
        model.canvasContainerView = canvas
        model.loadInitialContent(into: canvas)
        XCTAssertNil(model.loadError)
        XCTAssertEqual(canvas.inkCanvas.drawing.strokes.count, 1)
        model.addPage()
        XCTAssertEqual(model.currentPageIndex, 1)
        XCTAssertEqual(model.notebookMeta.pageCount, 2)
        model.previousPage()
        XCTAssertEqual(model.currentPageIndex, 0)
        XCTAssertTrue(model.saveNow())
        XCTAssertEqual(try store.load(notebookId: note.id, pageIndex: 0), page)
        XCTAssertEqual(try store.load(notebookId: note.id, pageIndex: 1), PageContent())
    }

    @MainActor
    func testDrawingUndoRedoAndSave() async throws {
        let repo = NotebookRepository(rootURL: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let note = try repo.create(mode: .infinite)
        let store = BinaryPageStore(repository: repo)
        let model = EditorViewModel(repository: repo, pageStore: store, meta: note)
        let canvas = InfiniteCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 360, height: 780))
        canvas.layoutIfNeeded()
        model.canvasContainerView = canvas
        model.loadInitialContent(into: canvas)
        canvas.loadStrokes([stroke], vpScale: 1, vpTx: 0, vpTy: 0)
        model.handleDrawingChanged(from: canvas)
        XCTAssertTrue(model.canUndo)
        model.performUndo()
        XCTAssertTrue(canvas.inkCanvas.drawing.strokes.isEmpty)
        model.performRedo()
        XCTAssertEqual(canvas.inkCanvas.drawing.strokes.count, 1)
        XCTAssertTrue(model.saveNow())
        let reloaded = try store.load(notebookId: note.id, pageIndex: 0)
        XCTAssertEqual(reloaded?.strokes, [stroke])
    }

    @MainActor
    func testUnreadablePageCannotBeOverwritten() async throws {
        let repo = NotebookRepository(rootURL: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let note = try repo.create(mode: .infinite)
        let damaged = Data([1, 2, 3])
        try repo.writePage(id: note.id, index: 0, data: damaged)
        let model = EditorViewModel(repository: repo, pageStore: BinaryPageStore(repository: repo), meta: note)
        let canvas = InfiniteCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 1366))
        model.canvasContainerView = canvas
        model.loadInitialContent(into: canvas)
        XCTAssertNotNil(model.loadError)
        XCTAssertFalse(model.saveNow())
        XCTAssertEqual(try repo.loadPageData(id: note.id, index: 0), damaged)
    }

    @MainActor
    func testObjectsStayOnTheirPageAfterUndoAndRedo() async throws {
        let repo = NotebookRepository(rootURL: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let note = try repo.create(mode: .paged, orientation: .landscape)
        let store = BinaryPageStore(repository: repo)
        let model = EditorViewModel(repository: repo, pageStore: store, meta: note)
        let canvas = InfiniteCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 1366))
        canvas.layoutIfNeeded()
        model.canvasContainerView = canvas
        model.loadInitialContent(into: canvas)
        model.addPage()
        let text = TextItem(x: 50, y: 100, sizeWorld: 24, colorArgb: -1, widthWorld: 320, text: "Halaman dua")
        model.replaceObjects(texts: [text], images: [])
        model.previousPage()
        model.performUndo()
        XCTAssertTrue(model.saveNow())
        XCTAssertEqual(try store.load(notebookId: note.id, pageIndex: 1)?.texts, [])
        model.performRedo()
        XCTAssertTrue(model.saveBeforeExit())
        XCTAssertEqual(try store.load(notebookId: note.id, pageIndex: 1)?.texts, [text])
        XCTAssertTrue(try store.load(notebookId: note.id, pageIndex: 0)?.texts.isEmpty ?? true)
    }

    @MainActor
    func testExportAndReadBack() async throws {
        let repo = NotebookRepository(rootURL: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: repo.rootURL) }
        let note = try repo.create(mode: .paged, orientation: .landscape)
        let store = BinaryPageStore(repository: repo)
        try store.save(notebookId: note.id, pageIndex: 0, content: PageContent(strokes: [stroke]))
        try repo.insertPage(id: note.id, index: 1, pageCount: 2, data: PageCodec.encode(PageContent()))
        let meta = try XCTUnwrap(repo.readMeta(id: note.id))
        let pdf = try NotebookExport.render(meta, repository: repo, pdf: true)
        let document = try XCTUnwrap(PDFDocument(data: pdf))
        XCTAssertEqual(document.pageCount, 2)
        let bounds = try XCTUnwrap(document.page(at: 0)).bounds(for: .mediaBox)
        XCTAssertGreaterThan(bounds.width, bounds.height)
        let first = try NotebookExport.render(meta, repository: repo, pdf: false, page: 0)
        let second = try NotebookExport.render(meta, repository: repo, pdf: false, page: 1)
        let image = try XCTUnwrap(UIImage(data: first))
        XCTAssertGreaterThan(image.size.width, image.size.height)
        XCTAssertNotEqual(first, second)
        XCTAssertThrowsError(try NotebookExport.render(meta, repository: repo, pdf: false, page: 2))
    }
}
#endif
