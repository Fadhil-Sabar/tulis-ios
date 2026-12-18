#if canImport(UIKit)
import Combine
import CoreGraphics
import Foundation
import os.log
import PencilKit
import SwiftUI
import TulisCore
import UIKit

private let logger = Logger(subsystem: "io.github.fadhil-sabar.tulis", category: "Editor")

@MainActor
public final class EditorViewModel: ObservableObject {
    public let repository: NotebookRepository
    public let pageStore: PageStore

    @Published public var notebookMeta: NotebookMeta
    @Published public var activeTool: Tool = .pen
    @Published public var currentWidth: Float = 4.0
    @Published public var currentColor: Int32 = TulisPalette.ink
    @Published public var fingerDraws: Bool = true
    @Published public var showToolOptions: Bool = false
    @Published public var canUndo: Bool = false
    @Published public var canRedo: Bool = false
    @Published public var zoomPercentage: Int = 100
    @Published public private(set) var currentPageIndex: Int
    @Published public private(set) var isSaving: Bool = false
    @Published public private(set) var saveError: String?
    @Published public private(set) var loadError: String?

    internal var loadedTexts: [TextItem] {
        if notebookMeta.mode == .paged {
            return pagedCoordinator.residentPages[currentPageIndex]?.texts ?? []
        }
        return infiniteTexts
    }

    internal var loadedImages: [PageImage] {
        if notebookMeta.mode == .paged {
            return pagedCoordinator.residentPages[currentPageIndex]?.images ?? []
        }
        return infiniteImages
    }

    public weak var canvasContainerView: InfiniteCanvasContainerView?
    public private(set) var undoManager = UnifiedUndoManager()

    // Infinite mode state
    private var infiniteTexts: [TextItem] = []
    private var infiniteImages: [PageImage] = []
    private var lastSavedStrokes: [Stroke] = []
    private var lastSavedTexts: [TextItem] = []
    private var lastSavedImages: [PageImage] = []
    private var infiniteHistory = PagedPageHistory()

    // Paged mode state
    private var pagedCoordinator: PagedNotebookCoordinator
    private var pagedHistories: [Int: PagedPageHistory] = [:]

    // Serial queue untuk operasi simpan ke disk (save berurutan, tidak paralel)
    private let saveQueue = DispatchQueue(label: "io.github.fadhil-sabar.tulis.saveQueue", qos: .utility)

    private var autoSaveTask: Task<Void, Never>?
    private var isContentDirty: Bool = false
    private var isMetaDirty: Bool = false
    private var isInitialLoaded: Bool = false
    private var isSyncingInitialPagedViewport: Bool = false

    public init(repository: NotebookRepository, pageStore: PageStore, meta: NotebookMeta) {
        self.repository = repository
        self.pageStore = pageStore
        self.notebookMeta = meta
        let lastPage = max(0, meta.pageCount - 1)
        let initialPage = meta.mode == .paged ? min(max(0, meta.lastPage), lastPage) : 0
        self.currentPageIndex = initialPage
        self.pagedCoordinator = PagedNotebookCoordinator(
            pageCount: max(1, meta.pageCount),
            orientation: meta.orientation,
            initialPageIndex: initialPage
        )

        self.currentWidth = ToolPreferences.width(for: .pen)
        self.currentColor = ToolPreferences.color(for: .pen)
        self.zoomPercentage = Int((min(max(meta.vpScale, 0.08), 16) * 100.0).rounded())
    }

    private func refreshUndoRedoFlags() {
        if notebookMeta.mode == .paged {
            canUndo = pagedCoordinator.canUndo { idx in pagedHistories[idx]?.canUndo ?? false }
            canRedo = pagedCoordinator.canRedo { idx in pagedHistories[idx]?.canRedo ?? false }
        } else {
            canUndo = infiniteHistory.canUndo
            canRedo = infiniteHistory.canRedo
        }
    }

    private func ensurePagedHistory(for index: Int, view: InfiniteCanvasContainerView) -> PagedPageHistory {
        if let existing = pagedHistories[index] {
            return existing
        }
        let history = PagedPageHistory()
        let local = view.extractLocalDrawings(forPage: index)
        let page = pagedCoordinator.residentPages[index] ?? PageContent()
        history.setInitialSnapshot(
            ink: local.ink,
            highlighter: local.highlighter,
            texts: page.texts,
            images: page.images
        )
        pagedHistories[index] = history
        return history
    }

    public func selectTool(_ tool: Tool) {
        if activeTool == tool && (tool == .pen || tool == .marker || tool == .highlighter) {
            showToolOptions.toggle()
        } else {
            activeTool = tool
            showToolOptions = false
            currentWidth = ToolPreferences.width(for: tool)
            currentColor = ToolPreferences.color(for: tool)
        }
    }

    public func setColor(_ color: Int32) {
        currentColor = color
        ToolPreferences.setColor(color, for: activeTool)
    }

    public func setWidth(_ width: Float) {
        currentWidth = width
        ToolPreferences.setWidth(width, for: activeTool)
    }

    public func loadInitialContent(into view: InfiniteCanvasContainerView) {
        guard !isInitialLoaded else { return }
        isInitialLoaded = true

        if notebookMeta.mode == .paged {
            loadInitialPagedContent(into: view)
        } else {
            loadPage(currentPageIndex, into: view, shouldSaveCurrent: false)
        }
    }

    private func loadInitialPagedContent(into view: InfiniteCanvasContainerView) {
        isSyncingInitialPagedViewport = true
        defer { isSyncingInitialPagedViewport = false }

        view.patternView.directory = repository.notebookDir(id: notebookMeta.id)
        view.configure(
            mode: .paged,
            orientation: notebookMeta.orientation,
            pageCount: max(1, notebookMeta.pageCount)
        )

        let total = max(1, notebookMeta.pageCount)
        let start = max(0, currentPageIndex - 1)
        let end = min(total - 1, currentPageIndex + 1)
        loadPagedWindow(start...end, into: view)

        view.configureInitialPagedViewport(
            savedScale: notebookMeta.vpScale,
            savedTx: notebookMeta.vpTx,
            savedTy: notebookMeta.vpTy,
            lastPage: currentPageIndex
        )
        view.applyTool(
            tool: activeTool,
            color: currentColor,
            width: currentWidth,
            fingerDraws: fingerDraws
        )
        updatePagedLoadError(in: view)
        refreshUndoRedoFlags()
    }

    public func loadPage(_ index: Int, into view: InfiniteCanvasContainerView, shouldSaveCurrent: Bool = true) {
        guard index >= 0, index < max(1, notebookMeta.pageCount) else { return }
        if notebookMeta.mode == .paged {
            goToPage(index)
            return
        }
        if shouldSaveCurrent && loadError == nil {
            guard saveNow() else { return }
            saveThumbnail()
        }
        currentPageIndex = index
        notebookMeta.lastPage = index
        isContentDirty = false
        isMetaDirty = false
        loadError = nil

        let pageContent: PageContent?
        do {
            pageContent = try pageStore.load(notebookId: notebookMeta.id, pageIndex: index)
        } catch {
            pageContent = nil
            loadError = "Halaman ini tidak bisa dibuka di versi iOS. Catatan dibuka hanya baca supaya isinya tidak tertimpa."
            logger.error("Gagal membuka halaman \(self.notebookMeta.id, privacy: .public) [\(index, privacy: .public)]: \(String(describing: error), privacy: .public)")
        }
        let strokes = pageContent?.strokes ?? []
        infiniteTexts = pageContent?.texts ?? []
        infiniteImages = pageContent?.images ?? []
        view.patternView.images = infiniteImages
        view.patternView.directory = repository.notebookDir(id: notebookMeta.id)
        view.patternView.texts = infiniteTexts
        lastSavedStrokes = strokes
        lastSavedTexts = infiniteTexts
        lastSavedImages = infiniteImages

        view.loadStrokes(
            strokes,
            vpScale: notebookMeta.vpScale,
            vpTx: notebookMeta.vpTx,
            vpTy: notebookMeta.vpTy
        )

        view.applyTool(
            tool: activeTool,
            color: currentColor,
            width: currentWidth,
            fingerDraws: fingerDraws
        )

        infiniteHistory = PagedPageHistory()
        infiniteHistory.setInitialSnapshot(
            ink: view.inkCanvas.drawing,
            highlighter: view.highlighterCanvas.drawing,
            texts: infiniteTexts,
            images: infiniteImages
        )
        undoManager.setInitialSnapshot(ink: view.inkCanvas.drawing, highlighter: view.highlighterCanvas.drawing)
        refreshUndoRedoFlags()
    }

    public func goToPage(_ index: Int) {
        guard notebookMeta.mode == .paged else {
            if let view = canvasContainerView {
                loadPage(index, into: view)
            }
            return
        }
        let total = max(1, notebookMeta.pageCount)
        let clamped = min(max(0, index), total - 1)
        currentPageIndex = clamped
        pagedCoordinator.setCurrentPageIndex(clamped)
        notebookMeta.lastPage = clamped
        isMetaDirty = true

        guard let view = canvasContainerView else { return }
        let windowStart = max(0, clamped - 1)
        let windowEnd = min(total - 1, clamped + 1)
        loadPagedWindow(windowStart...windowEnd, into: view)
        view.scrollToPage(clamped)
        updatePagedLoadError(in: view)
        scheduleAutosave()
    }

    public func handleDrawingChanged(from view: InfiniteCanvasContainerView) {
        guard notebookMeta.mode == .infinite else { return }
        isContentDirty = true
        isMetaDirty = true
        _ = infiniteHistory.recordChange(
            ink: view.inkCanvas.drawing,
            highlighter: view.highlighterCanvas.drawing,
            texts: infiniteTexts,
            images: infiniteImages
        )
        undoManager.recordDrawingChange(currentInk: view.inkCanvas.drawing, currentHighlighter: view.highlighterCanvas.drawing)
        refreshUndoRedoFlags()
        scheduleAutosave()
    }

    public func handlePagedDrawingChanged(pages: Set<Int>, from view: InfiniteCanvasContainerView) {
        guard notebookMeta.mode == .paged else { return }
        var anyRecorded = false
        for idx in pages.sorted() {
            guard pagedCoordinator.failedPages[idx] == nil else { continue }
            let strokes = view.extractStrokes(forPage: idx)
            let existing = pagedCoordinator.residentPages[idx] ?? PageContent()
            let updated = PageContent(strokes: strokes, texts: existing.texts, images: existing.images)
            pagedCoordinator.updatePageContent(idx, content: updated, markDirty: true)

            let history = ensurePagedHistory(for: idx, view: view)
            let local = view.extractLocalDrawings(forPage: idx)
            if history.recordChange(
                ink: local.ink,
                highlighter: local.highlighter,
                texts: updated.texts,
                images: updated.images
            ) {
                pagedCoordinator.recordUndoAction(onPage: idx)
            }
            anyRecorded = true
        }
        guard anyRecorded else { return }
        notebookMeta.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
        isMetaDirty = true
        refreshUndoRedoFlags()
        scheduleAutosave()
    }

    public func replaceObjects(texts: [TextItem], images: [PageImage]) {
        guard let view = canvasContainerView else { return }
        if notebookMeta.mode == .paged {
            guard pagedCoordinator.failedPages[currentPageIndex] == nil else { return }
            if pagedCoordinator.residentPages[currentPageIndex] == nil {
                loadPagedWindow(currentPageIndex...currentPageIndex, into: view)
            }
            guard pagedCoordinator.replaceObjects(texts: texts, images: images, onPage: currentPageIndex) else { return }
            view.setPagedPageObjects(currentPageIndex, texts: texts, images: images)
            let history = ensurePagedHistory(for: currentPageIndex, view: view)
            let local = view.extractLocalDrawings(forPage: currentPageIndex)
            if history.recordChange(
                ink: local.ink,
                highlighter: local.highlighter,
                texts: texts,
                images: images
            ) {
                pagedCoordinator.recordUndoAction(onPage: currentPageIndex)
            }
            notebookMeta.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            isMetaDirty = true
            refreshUndoRedoFlags()
            scheduleAutosave()
            return
        }

        guard loadError == nil else { return }
        guard texts != infiniteTexts || images != infiniteImages else { return }
        infiniteTexts = texts
        infiniteImages = images
        view.patternView.texts = texts
        view.patternView.images = images
        view.patternView.setNeedsDisplay()
        _ = infiniteHistory.recordChange(
            ink: view.inkCanvas.drawing,
            highlighter: view.highlighterCanvas.drawing,
            texts: texts,
            images: images
        )
        notebookMeta.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
        isContentDirty = true
        isMetaDirty = true
        refreshUndoRedoFlags()
        scheduleAutosave()
    }

    public func handleViewportChanged(scale: Float, tx: Float, ty: Float) {
        let percentage = Int((scale * 100.0).rounded())
        if percentage != zoomPercentage {
            zoomPercentage = percentage
        }

        if notebookMeta.mode == .paged, let view = canvasContainerView, !view.bounds.isEmpty {
            let visibleIndex = view.visiblePageIndex(preferredIndex: currentPageIndex)
            if visibleIndex != currentPageIndex {
                currentPageIndex = visibleIndex
                pagedCoordinator.setCurrentPageIndex(visibleIndex)
            }
            notebookMeta.lastPage = currentPageIndex
            if let range = view.visibleWorldVerticalRange() {
                let window = pagedCoordinator.stack.loadWindow(top: range.top, bottom: range.bottom)
                loadPagedWindow(window, into: view)
            }
            updatePagedLoadError(in: view)
        }

        if !isSyncingInitialPagedViewport {
            isMetaDirty = true
            scheduleAutosave()
        }
    }

    private func loadPagedWindow(_ window: ClosedRange<Int>, into view: InfiniteCanvasContainerView) {
        let notebookId = notebookMeta.id
        let update = pagedCoordinator.updateWindow(window) { idx in
            try pageStore.load(notebookId: notebookId, pageIndex: idx)
        }

        for idx in update.loadedIndices {
            let content = pagedCoordinator.residentPages[idx] ?? PageContent()
            view.setPagedPage(idx, content: content, isFailed: false)
            _ = ensurePagedHistory(for: idx, view: view)
        }

        for idx in update.failedIndices {
            let message = pagedCoordinator.failedPages[idx] ?? "unknown error"
            logger.error("Gagal membuka halaman \(notebookId, privacy: .public) [\(idx, privacy: .public)]: \(message, privacy: .public)")
            view.setPagedPage(idx, content: PageContent(), isFailed: true)
        }

        for idx in update.evictedIndices {
            evictPageFromView(idx, view: view)
        }

        for idx in update.dirtyEvictionCandidates {
            if saveSinglePagedPage(idx, view: view) {
                evictPageFromView(idx, view: view)
            }
        }

        refreshUndoRedoFlags()
    }

    private func evictPageFromView(_ idx: Int, view: InfiniteCanvasContainerView) {
        view.evictPagedPage(idx)
        let hasHistory = pagedHistories[idx].map { $0.canUndo || $0.canRedo } ?? false
        let dropped = pagedCoordinator.markEvictedWithHistory(idx, hasHistory: hasHistory)
        if !hasHistory {
            pagedHistories.removeValue(forKey: idx)
        }
        for droppedIdx in dropped {
            pagedHistories.removeValue(forKey: droppedIdx)
        }
    }

    private func updatePagedLoadError(in view: InfiniteCanvasContainerView) {
        if pagedCoordinator.failedPages[currentPageIndex] != nil {
            loadError = "Halaman ini tidak bisa dibuka di versi iOS. Catatan dibuka hanya baca supaya isinya tidak tertimpa."
            return
        }
        if let range = view.visibleWorldVerticalRange(),
           let visible = pagedCoordinator.stack.visibleRange(top: range.top, bottom: range.bottom),
           visible.contains(where: { pagedCoordinator.failedPages[$0] != nil }) {
            loadError = "Sebagian halaman tidak bisa dibuka di versi iOS dan dikunci hanya baca."
            return
        }
        loadError = nil
    }

    public func scheduleAutosave() {
        autoSaveTask?.cancel()
        autoSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000) // 1 detik debounce
            guard !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    @discardableResult
    public func saveNow() -> Bool {
        if notebookMeta.mode == .paged {
            return savePagedNow()
        }
        guard let view = canvasContainerView, loadError == nil else { return false }

        let vp = view.currentViewport()
        notebookMeta.vpScale = vp.scale
        notebookMeta.vpTx = vp.tx
        notebookMeta.vpTy = vp.ty

        let shouldSaveContent = isContentDirty
        var contentToSave: PageContent? = nil
        let pageIndex = currentPageIndex

        if shouldSaveContent {
            let currentStrokes = view.extractStrokes()
            if currentStrokes != lastSavedStrokes || infiniteTexts != lastSavedTexts || infiniteImages != lastSavedImages {
                contentToSave = PageContent(strokes: currentStrokes, texts: infiniteTexts, images: infiniteImages)
                notebookMeta.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            }
            isContentDirty = false
        }

        notebookMeta.lastPage = currentPageIndex
        let meta = self.notebookMeta
        let finalContentToSave = contentToSave
        let shouldSaveMeta = isMetaDirty || finalContentToSave != nil
        guard shouldSaveMeta else { return true }

        isSaving = true
        saveError = nil
        let saveFailure = saveQueue.sync { [pageStore = self.pageStore, repository = self.repository] () -> String? in
            do {
                if let content = finalContentToSave {
                    try pageStore.save(notebookId: meta.id, pageIndex: pageIndex, content: content)
                }
                try repository.writeMeta(meta: meta)
                return nil
            } catch {
                logger.error("Gagal menyimpan notebook \(meta.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return error.localizedDescription
            }
        }
        isSaving = false
        if saveFailure == nil {
            if let content = finalContentToSave {
                lastSavedStrokes = content.strokes
                lastSavedTexts = content.texts
                lastSavedImages = content.images
            }
            isContentDirty = false
            isMetaDirty = false
        } else {
            saveError = "Perubahan belum tersimpan. Coba lagi."
            isContentDirty = isContentDirty || finalContentToSave != nil
            isMetaDirty = true
        }
        return saveFailure == nil
    }

    public func saveBeforeExit() -> Bool {
        if notebookMeta.mode == .infinite && loadError != nil {
            return true
        }
        return saveNow()
    }

    private func saveSinglePagedPage(_ index: Int, view: InfiniteCanvasContainerView) -> Bool {
        guard pagedCoordinator.failedPages[index] == nil,
              let existing = pagedCoordinator.residentPages[index] else {
            return false
        }
        let latest = PageContent(
            strokes: view.extractStrokes(forPage: index),
            texts: existing.texts,
            images: existing.images
        )
        pagedCoordinator.updatePageContent(index, content: latest, markDirty: true)
        let notebookId = notebookMeta.id
        var savedIndices: [Int] = []
        var failedIndices: [Int] = []
        isSaving = true
        saveQueue.sync {
            let result = pagedCoordinator.saveDirtyPages(
                contentProvider: { idx, content in
                    idx == index ? latest : content
                },
                saver: { idx, content in
                    guard idx == index else { throw CancellationError() }
                    try pageStore.save(notebookId: notebookId, pageIndex: idx, content: content)
                }
            )
            savedIndices = result.saved
            failedIndices = result.failed.filter { $0 == index }
        }
        isSaving = false
        if failedIndices.isEmpty && (savedIndices.contains(index) || !pagedCoordinator.dirtyPages.contains(index)) {
            return true
        }
        saveError = "Perubahan belum tersimpan. Coba lagi."
        return false
    }

    private func savePagedNow() -> Bool {
        guard let view = canvasContainerView else { return false }

        let vp = view.currentViewport()
        notebookMeta.vpScale = vp.scale
        notebookMeta.vpTx = vp.tx
        notebookMeta.vpTy = vp.ty
        if !view.bounds.isEmpty {
            currentPageIndex = view.visiblePageIndex(preferredIndex: currentPageIndex)
            pagedCoordinator.setCurrentPageIndex(currentPageIndex)
        }
        notebookMeta.lastPage = currentPageIndex

        var extractedSnapshots: [Int: PageContent] = [:]
        for idx in pagedCoordinator.dirtyPages.sorted() {
            guard pagedCoordinator.failedPages[idx] == nil,
                  let existing = pagedCoordinator.residentPages[idx] else { continue }
            extractedSnapshots[idx] = PageContent(
                strokes: view.extractStrokes(forPage: idx),
                texts: existing.texts,
                images: existing.images
            )
        }

        let hasDirtyContent = !extractedSnapshots.isEmpty
        if hasDirtyContent {
            notebookMeta.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
        }

        let shouldSave = isMetaDirty || hasDirtyContent
        guard shouldSave else { return true }

        let metaSnapshot = notebookMeta
        var updatedCoordinator = pagedCoordinator
        isSaving = true
        saveError = nil

        let (failedPages, metaFailure) = saveQueue.sync { [pageStore = self.pageStore, repository = self.repository] () -> ([Int], String?) in
            let pageResult = updatedCoordinator.saveDirtyPages(
                contentProvider: { idx, existing in
                    extractedSnapshots[idx] ?? existing
                },
                saver: { idx, content in
                    try pageStore.save(notebookId: metaSnapshot.id, pageIndex: idx, content: content)
                }
            )
            var metaError: String? = nil
            do {
                try repository.writeMeta(meta: metaSnapshot)
            } catch {
                metaError = error.localizedDescription
            }
            return (pageResult.failed, metaError)
        }

        pagedCoordinator = updatedCoordinator
        isSaving = false

        for idx in pagedCoordinator.pendingEvictions.sorted() where !pagedCoordinator.dirtyPages.contains(idx) {
            if let range = view.visibleWorldVerticalRange() {
                let window = pagedCoordinator.stack.loadWindow(top: range.top, bottom: range.bottom)
                if pagedCoordinator.stack.shouldEvict(pageIndex: idx, window: window) {
                    evictPageFromView(idx, view: view)
                }
            }
        }

        if failedPages.isEmpty && metaFailure == nil {
            isMetaDirty = false
            return true
        }

        saveError = "Perubahan belum tersimpan. Coba lagi."
        isMetaDirty = true
        logger.error("Gagal menyimpan notebook paged \(metaSnapshot.id, privacy: .public): pages=\(failedPages, privacy: .public) meta=\(metaFailure ?? "ok", privacy: .public)")
        return false
    }

    func preview(forPage pageIndex: Int? = nil) -> (image: UIImage, world: CGRect)? {
        guard let view = canvasContainerView else { return nil }
        if notebookMeta.mode == .paged {
            let idx = pageIndex ?? currentPageIndex
            guard pagedCoordinator.failedPages[idx] == nil,
                  let resident = pagedCoordinator.residentPages[idx] else { return nil }
            let page = PageContent(
                strokes: view.extractStrokes(forPage: idx),
                texts: resident.texts,
                images: resident.images
            )
            return NotebookExport.preview(notebookMeta, content: page, directory: repository.notebookDir(id: notebookMeta.id))
        }
        guard loadError == nil else { return nil }
        let page = PageContent(strokes: view.extractStrokes(), texts: infiniteTexts, images: infiniteImages)
        return NotebookExport.preview(notebookMeta, content: page, directory: repository.notebookDir(id: notebookMeta.id))
    }

    func navigate(to point: CGPoint) {
        guard let view = canvasContainerView else { return }
        let scale = view.currentViewport().scale
        let tx = Float(view.bounds.midX) - Float(point.x) * scale
        let ty = Float(view.bounds.midY) - Float(point.y) * scale
        view.applyViewport(scale: scale, tx: tx, ty: ty)
        handleViewportChanged(scale: scale, tx: tx, ty: ty)
    }

    public func saveThumbnail() {
        let metaId = notebookMeta.id
        if notebookMeta.mode == .paged {
            var targets = Set([currentPageIndex, 0])
            for idx in pagedCoordinator.residentPages.keys {
                targets.insert(idx)
            }
            var payloads: [(Int, Data)] = []
            for idx in targets.sorted() {
                if let data = preview(forPage: idx)?.image.pngData() {
                    payloads.append((idx, data))
                }
            }
            guard !payloads.isEmpty else { return }
            saveQueue.sync { [repository = self.repository] in
                for (idx, data) in payloads {
                    do {
                        try repository.writePageThumb(id: metaId, index: idx, data: data)
                    } catch {
                        logger.error("Gagal menyimpan thumbnail \(metaId, privacy: .public) [\(idx, privacy: .public)]: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
            return
        }

        guard let thumbData = preview()?.image.pngData() else { return }
        let pageIndex = currentPageIndex
        saveQueue.sync { [repository = self.repository] in
            do {
                try repository.writePageThumb(id: metaId, index: pageIndex, data: thumbData)
            } catch {
                logger.error("Gagal menyimpan thumbnail \(metaId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                print("Gagal menyimpan thumbnail \(metaId): \(error)")
            }
        }
    }

    public func nextPage() {
        guard currentPageIndex + 1 < max(1, notebookMeta.pageCount) else { return }
        goToPage(currentPageIndex + 1)
    }

    public func previousPage() {
        guard currentPageIndex > 0 else { return }
        goToPage(currentPageIndex - 1)
    }

    public func addPage() {
        guard notebookMeta.mode == .paged else { return }
        guard saveNow() else { return }
        saveThumbnail()
        let newIndex = currentPageIndex + 1
        let empty = PageContent()
        do {
            let newCount = notebookMeta.pageCount + 1
            try repository.insertPage(
                id: notebookMeta.id,
                index: newIndex,
                pageCount: newCount,
                data: PageCodec.encode(empty)
            )
            notebookMeta.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            for key in pagedHistories.keys.sorted(by: >) where key >= newIndex {
                pagedHistories[key + 1] = pagedHistories.removeValue(forKey: key)
            }
            pagedCoordinator.applyInsertPage(at: newIndex, content: empty)
            notebookMeta.pageCount = newCount
            notebookMeta.lastPage = newIndex
            currentPageIndex = newIndex
            isMetaDirty = true

            if let view = canvasContainerView {
                resyncPagedCanvasAfterStructuralChange(pageCount: newCount, focusPage: newIndex, view: view)
            }
            saveNow()
        } catch {
            saveError = "Halaman baru tidak bisa dibuat."
        }
    }

    public func deleteCurrentPage() {
        guard notebookMeta.mode == .paged, notebookMeta.pageCount > 1 else { return }
        guard saveNow() else { return }
        let oldCount = notebookMeta.pageCount
        let deleteIdx = currentPageIndex
        do {
            try repository.deletePage(id: notebookMeta.id, index: deleteIdx, pageCount: oldCount)
            notebookMeta.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            pagedHistories.removeValue(forKey: deleteIdx)
            for key in pagedHistories.keys.sorted() where key > deleteIdx {
                pagedHistories[key - 1] = pagedHistories.removeValue(forKey: key)
            }
            let nextIdx = pagedCoordinator.applyDeletePage(at: deleteIdx)
            notebookMeta.pageCount = oldCount - 1
            currentPageIndex = nextIdx
            notebookMeta.lastPage = nextIdx
            isMetaDirty = true

            if let view = canvasContainerView {
                resyncPagedCanvasAfterStructuralChange(pageCount: oldCount - 1, focusPage: nextIdx, view: view)
            }
            saveNow()
        } catch {
            saveError = "Halaman tidak bisa dihapus."
        }
    }

    private func resyncPagedCanvasAfterStructuralChange(
        pageCount: Int,
        focusPage: Int,
        view: InfiniteCanvasContainerView
    ) {
        view.clearPagedPages(pageCount: pageCount)
        for idx in pagedCoordinator.residentPages.keys.sorted() {
            if let page = pagedCoordinator.residentPages[idx] {
                view.setPagedPage(idx, content: page, isFailed: false)
                _ = ensurePagedHistory(for: idx, view: view)
            }
        }
        for idx in pagedCoordinator.failedPages.keys.sorted() {
            view.setPagedPage(idx, content: PageContent(), isFailed: true)
        }
        let windowStart = max(0, focusPage - 1)
        let windowEnd = min(max(0, pageCount - 1), focusPage + 1)
        loadPagedWindow(windowStart...windowEnd, into: view)
        view.scrollToPage(focusPage)
        updatePagedLoadError(in: view)
        refreshUndoRedoFlags()
    }

    public func performUndo() {
        guard let view = canvasContainerView else { return }
        if notebookMeta.mode == .paged {
            performPagedUndo(in: view)
            return
        }
        if let target = infiniteHistory.undo(
            currentInk: view.inkCanvas.drawing,
            currentHighlighter: view.highlighterCanvas.drawing,
            currentTexts: infiniteTexts,
            currentImages: infiniteImages
        ) {
            view.isUpdatingInternally = true
            view.inkCanvas.drawing = target.inkDrawing
            view.highlighterCanvas.drawing = target.highlighterDrawing
            view.isUpdatingInternally = false
            infiniteTexts = target.texts
            infiniteImages = target.images
            view.patternView.texts = target.texts
            view.patternView.images = target.images
            view.patternView.setNeedsDisplay()

            isContentDirty = true
            isMetaDirty = true
            refreshUndoRedoFlags()
            scheduleAutosave()
        }
    }

    public func performRedo() {
        guard let view = canvasContainerView else { return }
        if notebookMeta.mode == .paged {
            performPagedRedo(in: view)
            return
        }
        if let target = infiniteHistory.redo(
            currentInk: view.inkCanvas.drawing,
            currentHighlighter: view.highlighterCanvas.drawing,
            currentTexts: infiniteTexts,
            currentImages: infiniteImages
        ) {
            view.isUpdatingInternally = true
            view.inkCanvas.drawing = target.inkDrawing
            view.highlighterCanvas.drawing = target.highlighterDrawing
            view.isUpdatingInternally = false
            infiniteTexts = target.texts
            infiniteImages = target.images
            view.patternView.texts = target.texts
            view.patternView.images = target.images
            view.patternView.setNeedsDisplay()

            isContentDirty = true
            isMetaDirty = true
            refreshUndoRedoFlags()
            scheduleAutosave()
        }
    }

    private func performPagedUndo(in view: InfiniteCanvasContainerView) {
        guard let pageIdx = pagedCoordinator.popUndoPage(canUndo: { idx in
            pagedHistories[idx]?.canUndo ?? false
        }), let history = pagedHistories[pageIdx] else {
            refreshUndoRedoFlags()
            return
        }

        let wasResident = pagedCoordinator.residentPages[pageIdx] != nil
        let currentLocal = wasResident
            ? view.extractLocalDrawings(forPage: pageIdx)
            : (history.lastSnapshot?.inkDrawing ?? PKDrawing(), history.lastSnapshot?.highlighterDrawing ?? PKDrawing())
        let currentTexts = pagedCoordinator.residentPages[pageIdx]?.texts ?? history.lastSnapshot?.texts ?? []
        let currentImages = pagedCoordinator.residentPages[pageIdx]?.images ?? history.lastSnapshot?.images ?? []

        guard let target = history.undo(
            currentInk: currentLocal.0,
            currentHighlighter: currentLocal.1,
            currentTexts: currentTexts,
            currentImages: currentImages
        ) else {
            refreshUndoRedoFlags()
            return
        }

        applyPagedHistorySnapshot(target, pageIndex: pageIdx, wasResident: wasResident, in: view)
    }

    private func performPagedRedo(in view: InfiniteCanvasContainerView) {
        guard let pageIdx = pagedCoordinator.popRedoPage(canRedo: { idx in
            pagedHistories[idx]?.canRedo ?? false
        }), let history = pagedHistories[pageIdx] else {
            refreshUndoRedoFlags()
            return
        }

        let wasResident = pagedCoordinator.residentPages[pageIdx] != nil
        let currentLocal = wasResident
            ? view.extractLocalDrawings(forPage: pageIdx)
            : (history.lastSnapshot?.inkDrawing ?? PKDrawing(), history.lastSnapshot?.highlighterDrawing ?? PKDrawing())
        let currentTexts = pagedCoordinator.residentPages[pageIdx]?.texts ?? history.lastSnapshot?.texts ?? []
        let currentImages = pagedCoordinator.residentPages[pageIdx]?.images ?? history.lastSnapshot?.images ?? []

        guard let target = history.redo(
            currentInk: currentLocal.0,
            currentHighlighter: currentLocal.1,
            currentTexts: currentTexts,
            currentImages: currentImages
        ) else {
            refreshUndoRedoFlags()
            return
        }

        applyPagedHistorySnapshot(target, pageIndex: pageIdx, wasResident: wasResident, in: view)
    }

    private func applyPagedHistorySnapshot(
        _ target: PagedUndoSnapshot,
        pageIndex: Int,
        wasResident: Bool,
        in view: InfiniteCanvasContainerView
    ) {
        view.setPagedPageDrawing(
            pageIndex,
            inkLocal: target.inkDrawing,
            highlighterLocal: target.highlighterDrawing,
            texts: target.texts,
            images: target.images
        )

        let restoredStrokes = view.extractStrokes(forPage: pageIndex)
        let restoredContent = PageContent(
            strokes: restoredStrokes,
            texts: target.texts,
            images: target.images
        )
        if !wasResident {
            pagedCoordinator.restoreFromEviction(pageIndex, content: restoredContent)
        }
        pagedCoordinator.updatePageContent(pageIndex, content: restoredContent, markDirty: true)

        if let range = view.visibleWorldVerticalRange(),
           let visible = pagedCoordinator.stack.visibleRange(top: range.top, bottom: range.bottom),
           !visible.contains(pageIndex) {
            currentPageIndex = pageIndex
            pagedCoordinator.setCurrentPageIndex(pageIndex)
            notebookMeta.lastPage = pageIndex
            let window = max(0, pageIndex - 1)...min(max(0, notebookMeta.pageCount - 1), pageIndex + 1)
            loadPagedWindow(window, into: view)
            view.scrollToPage(pageIndex)
        }

        notebookMeta.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
        isMetaDirty = true
        refreshUndoRedoFlags()
        scheduleAutosave()
    }

    public func resetCenter() {
        canvasContainerView?.resetCenter(pageIndex: currentPageIndex)
    }
}
#endif
