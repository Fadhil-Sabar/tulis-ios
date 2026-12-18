import Foundation

public struct PageStack: Equatable, Sendable {
    public static let defaultGap: Float = 48.0
    public static let maxResident: Int = 12

    public var pageCount: Int
    public let pageWidth: Float
    public let pageHeight: Float
    public let gap: Float

    public init(
        pageCount: Int,
        pageWidth: Float,
        pageHeight: Float,
        gap: Float = PageStack.defaultGap
    ) {
        self.pageCount = max(0, pageCount)
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        self.gap = gap
    }

    public init(pageCount: Int, orientation: PageOrientation, gap: Float = PageStack.defaultGap) {
        self.init(pageCount: pageCount, pageWidth: orientation.pageW, pageHeight: orientation.pageH, gap: gap)
    }

    public var stride: Float {
        pageHeight + gap
    }

    public func offsetY(for index: Int) -> Float {
        Float(index) * stride
    }

    public func totalHeight() -> Float {
        guard pageCount > 0 else { return 0 }
        return Float(pageCount) * pageHeight + Float(pageCount - 1) * gap
    }

    public func pageAt(worldY: Float) -> Int? {
        guard worldY >= 0, pageCount > 0, stride > 0 else { return nil }
        let idx = Int(worldY / stride)
        guard idx >= 0, idx < pageCount else { return nil }
        let top = offsetY(for: idx)
        let bottom = top + pageHeight
        return (worldY >= top && worldY <= bottom) ? idx : nil
    }

    public func hitPage(worldX: Float, worldY: Float) -> (pageIndex: Int, localX: Float, localY: Float)? {
        guard worldX >= 0, worldX <= pageWidth else { return nil }
        guard let idx = pageAt(worldY: worldY) else { return nil }
        return (idx, worldX, worldY - offsetY(for: idx))
    }

    public func visibleRange(top: Float, bottom: Float) -> ClosedRange<Int>? {
        guard pageCount > 0, top <= bottom, stride > 0 else { return nil }
        let firstCandidate = max(0, Int(floor(top / stride)))
        let lastCandidate = min(pageCount - 1, Int(floor(bottom / stride)))
        guard firstCandidate <= lastCandidate else { return nil }

        var first: Int?
        var last: Int?
        for i in firstCandidate...lastCandidate {
            let pTop = offsetY(for: i)
            let pBottom = pTop + pageHeight
            if pBottom >= top && pTop <= bottom {
                if first == nil { first = i }
                last = i
            }
        }
        guard let first, let last else { return nil }
        return first...last
    }

    public func visiblePageIndex(top: Float, bottom: Float, preferredIndex: Int? = nil) -> Int {
        guard pageCount > 0 else { return 0 }
        guard let range = visibleRange(top: top, bottom: bottom) else {
            return top >= totalHeight() ? pageCount - 1 : 0
        }
        var bestPage = range.lowerBound
        var bestOverlap: Float = -1
        for i in range {
            let pTop = offsetY(for: i)
            let pBottom = pTop + pageHeight
            let overlap = min(pBottom, bottom) - max(pTop, top)
            if overlap > bestOverlap + 0.5 || (abs(overlap - bestOverlap) <= 0.5 && i == preferredIndex) {
                bestOverlap = overlap
                bestPage = i
            }
        }
        return bestPage
    }

    public func loadWindow(top: Float, bottom: Float) -> ClosedRange<Int> {
        guard pageCount > 0 else { return 0...0 }
        if let range = visibleRange(top: top, bottom: bottom) {
            let first = max(0, range.lowerBound - 1)
            let last = min(pageCount - 1, range.upperBound + 1)
            return first...last
        }
        let fallback = visiblePageIndex(top: top, bottom: bottom)
        return max(0, fallback - 1)...min(pageCount - 1, fallback + 1)
    }

    public func shouldEvict(pageIndex: Int, window: ClosedRange<Int>) -> Bool {
        pageIndex < window.lowerBound - 1 || pageIndex > window.upperBound + 1
    }

    public func clampedViewport(
        scale: Float,
        tx: Float,
        ty: Float,
        viewWidth: Float,
        viewHeight: Float,
        minVisiblePx: Float = 48.0
    ) -> (tx: Float, ty: Float) {
        let sW = pageWidth * scale
        let sH = totalHeight() * scale
        let minTx = minVisiblePx - sW
        let maxTx = viewWidth - minVisiblePx
        let minTy = minVisiblePx - sH
        let maxTy = viewHeight - minVisiblePx

        let clampedTx: Float = if minTx > maxTx {
            (viewWidth - sW) * 0.5
        } else {
            min(max(tx, minTx), maxTx)
        }
        let clampedTy: Float = if minTy > maxTy {
            (viewHeight - sH) * 0.5
        } else {
            min(max(ty, minTy), maxTy)
        }
        return (clampedTx, clampedTy)
    }

    public func fitPageViewport(
        viewWidth: Float,
        viewHeight: Float,
        topInset: Float,
        bottomInset: Float,
        currentPageIndex: Int
    ) -> (scale: Float, tx: Float, ty: Float) {
        let clampedIndex = min(max(0, currentPageIndex), max(0, pageCount - 1))
        let availHeight = max(80.0, viewHeight - topInset - bottomInset - 250.0)
        let availWidth = max(80.0, viewWidth - 24.0)
        let scale = max(0.08, min(availWidth / pageWidth, availHeight / pageHeight))
        let tx = (viewWidth - pageWidth * scale) * 0.5
        let topAnchor = topInset + 160.0 + (availHeight - pageHeight * scale) * 0.5
        let rawTy = topAnchor - offsetY(for: clampedIndex) * scale
        let clamped = clampedViewport(
            scale: scale,
            tx: tx,
            ty: rawTy,
            viewWidth: viewWidth,
            viewHeight: viewHeight
        )
        return (scale, clamped.tx, clamped.ty)
    }

    public func scrollToPageViewport(
        pageIndex: Int,
        scale: Float,
        currentTx: Float,
        viewWidth: Float,
        viewHeight: Float,
        topMargin: Float = 160.0
    ) -> (tx: Float, ty: Float) {
        let clampedIndex = min(max(0, pageIndex), max(0, pageCount - 1))
        let rawTy = topMargin - offsetY(for: clampedIndex) * scale
        return clampedViewport(
            scale: scale,
            tx: currentTx,
            ty: rawTy,
            viewWidth: viewWidth,
            viewHeight: viewHeight
        )
    }

    public func reopenViewport(
        savedScale: Float,
        savedTx: Float,
        savedTy: Float,
        lastPage: Int,
        viewWidth: Float,
        viewHeight: Float,
        topInset: Float,
        bottomInset: Float
    ) -> (scale: Float, tx: Float, ty: Float) {
        let targetPage = min(max(0, lastPage), max(0, pageCount - 1))
        let isDefaultViewport = savedScale == 1.0 && savedTx == 0.0 && savedTy == 0.0
        if !isDefaultViewport {
            let clampedScale = min(max(savedScale, 0.08), 16.0)
            let clamped = clampedViewport(
                scale: clampedScale,
                tx: savedTx,
                ty: savedTy,
                viewWidth: viewWidth,
                viewHeight: viewHeight
            )
            let visTop = Float(ViewportMapping.screenToWorld(
                screenX: 0,
                screenY: 0,
                scale: clampedScale,
                tx: clamped.tx,
                ty: clamped.ty
            ).worldY)
            let visBottom = Float(ViewportMapping.screenToWorld(
                screenX: Double(viewWidth),
                screenY: Double(viewHeight),
                scale: clampedScale,
                tx: clamped.tx,
                ty: clamped.ty
            ).worldY)
            if let range = visibleRange(top: visTop, bottom: visBottom), range.contains(targetPage) {
                return (clampedScale, clamped.tx, clamped.ty)
            }
        }
        return fitPageViewport(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            topInset: topInset,
            bottomInset: bottomInset,
            currentPageIndex: targetPage
        )
    }

    public func worldToLocal(worldX: Float, worldY: Float, pageIndex: Int) -> (localX: Float, localY: Float) {
        (worldX, worldY - offsetY(for: pageIndex))
    }

    public func localToWorld(localX: Float, localY: Float, pageIndex: Int) -> (worldX: Float, worldY: Float) {
        (localX, localY + offsetY(for: pageIndex))
    }

    public func localToWorld(stroke: Stroke, pageIndex: Int) -> Stroke {
        var copy = stroke
        copy.strokeToWorld = stroke.strokeToWorld.concatenating(
            AffineTransform(tx: 0, ty: offsetY(for: pageIndex))
        )
        return copy
    }

    public func worldToLocal(stroke: Stroke, pageIndex: Int) -> Stroke {
        var copy = stroke
        copy.strokeToWorld = stroke.strokeToWorld.concatenating(
            AffineTransform(tx: 0, ty: -offsetY(for: pageIndex))
        )
        return copy
    }
}

public struct PagedWindowUpdate: Equatable, Sendable {
    public let loadedIndices: [Int]
    public let failedIndices: [Int]
    public let evictedIndices: [Int]
    public let dirtyEvictionCandidates: [Int]

    public init(
        loadedIndices: [Int],
        failedIndices: [Int],
        evictedIndices: [Int],
        dirtyEvictionCandidates: [Int]
    ) {
        self.loadedIndices = loadedIndices
        self.failedIndices = failedIndices
        self.evictedIndices = evictedIndices
        self.dirtyEvictionCandidates = dirtyEvictionCandidates
    }
}

public struct PagedNotebookCoordinator: Sendable {
    public static let maxHistoryOrder = 500

    public private(set) var stack: PageStack
    public private(set) var currentPageIndex: Int
    public private(set) var residentPages: [Int: PageContent] = [:]
    public private(set) var lastSavedPages: [Int: PageContent] = [:]
    public private(set) var dirtyPages: Set<Int> = []
    public private(set) var failedPages: [Int: String] = [:]
    public private(set) var pendingEvictions: Set<Int> = []
    public private(set) var evictedHistoryPages: [Int] = []
    public private(set) var undoOrder: [Int] = []
    public private(set) var redoOrder: [Int] = []

    public init(
        pageCount: Int,
        orientation: PageOrientation,
        initialPageIndex: Int = 0,
        gap: Float = PageStack.defaultGap
    ) {
        let count = max(1, pageCount)
        self.stack = PageStack(pageCount: count, orientation: orientation, gap: gap)
        self.currentPageIndex = min(max(0, initialPageIndex), count - 1)
    }

    public mutating func setCurrentPageIndex(_ index: Int) {
        guard stack.pageCount > 0 else { return }
        currentPageIndex = min(max(0, index), stack.pageCount - 1)
    }

    @discardableResult
    public mutating func updateWindow(
        _ window: ClosedRange<Int>,
        loader: (Int) throws -> PageContent?
    ) -> PagedWindowUpdate {
        let clampedLower = max(0, window.lowerBound)
        let clampedUpper = min(max(0, stack.pageCount - 1), window.upperBound)
        guard clampedLower <= clampedUpper else {
            return PagedWindowUpdate(loadedIndices: [], failedIndices: [], evictedIndices: [], dirtyEvictionCandidates: [])
        }
        let validWindow = clampedLower...clampedUpper

        var loaded: [Int] = []
        var failed: [Int] = []
        for idx in validWindow {
            pendingEvictions.remove(idx)
            if residentPages[idx] != nil || failedPages[idx] != nil {
                continue
            }
            do {
                let content = try loader(idx) ?? PageContent()
                residentPages[idx] = content
                if lastSavedPages[idx] == nil {
                    lastSavedPages[idx] = content
                }
                evictedHistoryPages.removeAll { $0 == idx }
                loaded.append(idx)
            } catch {
                failedPages[idx] = error.localizedDescription
                failed.append(idx)
            }
        }

        var evicted: [Int] = []
        var dirtyCandidates: [Int] = []
        for idx in residentPages.keys.sorted() where stack.shouldEvict(pageIndex: idx, window: validWindow) {
            if dirtyPages.contains(idx) {
                pendingEvictions.insert(idx)
                dirtyCandidates.append(idx)
            } else {
                residentPages.removeValue(forKey: idx)
                lastSavedPages.removeValue(forKey: idx)
                evicted.append(idx)
            }
        }

        return PagedWindowUpdate(
            loadedIndices: loaded,
            failedIndices: failed,
            evictedIndices: evicted,
            dirtyEvictionCandidates: dirtyCandidates
        )
    }

    public mutating func markEvictedWithHistory(_ index: Int, hasHistory: Bool) -> [Int] {
        residentPages.removeValue(forKey: index)
        lastSavedPages.removeValue(forKey: index)
        pendingEvictions.remove(index)
        var droppedHistoryIndices: [Int] = []
        if hasHistory {
            evictedHistoryPages.removeAll { $0 == index }
            evictedHistoryPages.append(index)
            while evictedHistoryPages.count > PageStack.maxResident {
                let dropped = evictedHistoryPages.removeFirst()
                cleanHistory(forPage: dropped)
                droppedHistoryIndices.append(dropped)
            }
        } else {
            evictedHistoryPages.removeAll { $0 == index }
            cleanHistory(forPage: index)
        }
        return droppedHistoryIndices
    }

    public mutating func restoreFromEviction(_ index: Int, content: PageContent) {
        evictedHistoryPages.removeAll { $0 == index }
        pendingEvictions.remove(index)
        residentPages[index] = content
        if lastSavedPages[index] == nil {
            lastSavedPages[index] = content
        }
    }

    public mutating func updatePageContent(_ index: Int, content: PageContent, markDirty: Bool) {
        guard failedPages[index] == nil else { return }
        residentPages[index] = content
        if markDirty {
            dirtyPages.insert(index)
        }
    }

    public mutating func replaceObjects(texts: [TextItem], images: [PageImage], onPage index: Int) -> Bool {
        guard failedPages[index] == nil, var page = residentPages[index] else { return false }
        guard page.texts != texts || page.images != images else { return false }
        page.texts = texts
        page.images = images
        residentPages[index] = page
        dirtyPages.insert(index)
        return true
    }

    public mutating func recordUndoAction(onPage index: Int) {
        guard failedPages[index] == nil else { return }
        undoOrder.append(index)
        if undoOrder.count > Self.maxHistoryOrder {
            undoOrder.removeFirst()
        }
        redoOrder.removeAll()
    }

    public mutating func popUndoPage(canUndo: (Int) -> Bool) -> Int? {
        while let pageIndex = undoOrder.popLast() {
            guard failedPages[pageIndex] == nil, canUndo(pageIndex) else { continue }
            redoOrder.append(pageIndex)
            return pageIndex
        }
        return nil
    }

    public mutating func popRedoPage(canRedo: (Int) -> Bool) -> Int? {
        while let pageIndex = redoOrder.popLast() {
            guard failedPages[pageIndex] == nil, canRedo(pageIndex) else { continue }
            undoOrder.append(pageIndex)
            if undoOrder.count > Self.maxHistoryOrder {
                undoOrder.removeFirst()
            }
            return pageIndex
        }
        return nil
    }

    public func canUndo(using check: (Int) -> Bool) -> Bool {
        for idx in undoOrder.reversed() {
            if failedPages[idx] == nil, check(idx) {
                return true
            }
        }
        return false
    }

    public func canRedo(using check: (Int) -> Bool) -> Bool {
        for idx in redoOrder.reversed() {
            if failedPages[idx] == nil, check(idx) {
                return true
            }
        }
        return false
    }

    public mutating func saveDirtyPages(
        contentProvider: (Int, PageContent) -> PageContent = { _, content in content },
        saver: (Int, PageContent) throws -> Void
    ) -> (saved: [Int], failed: [Int]) {
        var saved: [Int] = []
        var failed: [Int] = []

        for idx in dirtyPages.sorted() {
            guard failedPages[idx] == nil, let resident = residentPages[idx] else { continue }
            let latest = contentProvider(idx, resident)
            residentPages[idx] = latest
            if lastSavedPages[idx] == latest {
                dirtyPages.remove(idx)
                continue
            }
            do {
                try saver(idx, latest)
                lastSavedPages[idx] = latest
                dirtyPages.remove(idx)
                saved.append(idx)
            } catch {
                failed.append(idx)
            }
        }

        return (saved, failed)
    }

    public mutating func applyInsertPage(at newIndex: Int, content: PageContent = PageContent()) {
        residentPages = shiftDictionary(residentPages, from: newIndex, delta: 1)
        lastSavedPages = shiftDictionary(lastSavedPages, from: newIndex, delta: 1)
        failedPages = shiftDictionary(failedPages, from: newIndex, delta: 1)
        dirtyPages = shiftSet(dirtyPages, from: newIndex, delta: 1)
        pendingEvictions = shiftSet(pendingEvictions, from: newIndex, delta: 1)
        evictedHistoryPages = evictedHistoryPages.map { $0 >= newIndex ? $0 + 1 : $0 }
        undoOrder = undoOrder.map { $0 >= newIndex ? $0 + 1 : $0 }
        redoOrder = redoOrder.map { $0 >= newIndex ? $0 + 1 : $0 }

        stack.pageCount += 1
        residentPages[newIndex] = content
        lastSavedPages[newIndex] = content
        currentPageIndex = min(max(0, newIndex), stack.pageCount - 1)
    }

    @discardableResult
    public mutating func applyDeletePage(at deleteIndex: Int) -> Int {
        guard stack.pageCount > 1, (0..<stack.pageCount).contains(deleteIndex) else {
            return currentPageIndex
        }
        residentPages.removeValue(forKey: deleteIndex)
        lastSavedPages.removeValue(forKey: deleteIndex)
        failedPages.removeValue(forKey: deleteIndex)
        dirtyPages.remove(deleteIndex)
        pendingEvictions.remove(deleteIndex)
        evictedHistoryPages.removeAll { $0 == deleteIndex }
        cleanHistory(forPage: deleteIndex)

        residentPages = shiftDictionary(residentPages, from: deleteIndex + 1, delta: -1)
        lastSavedPages = shiftDictionary(lastSavedPages, from: deleteIndex + 1, delta: -1)
        failedPages = shiftDictionary(failedPages, from: deleteIndex + 1, delta: -1)
        dirtyPages = shiftSet(dirtyPages, from: deleteIndex + 1, delta: -1)
        pendingEvictions = shiftSet(pendingEvictions, from: deleteIndex + 1, delta: -1)
        evictedHistoryPages = evictedHistoryPages.map { $0 > deleteIndex ? $0 - 1 : $0 }
        undoOrder = undoOrder.map { $0 > deleteIndex ? $0 - 1 : $0 }
        redoOrder = redoOrder.map { $0 > deleteIndex ? $0 - 1 : $0 }

        stack.pageCount -= 1
        currentPageIndex = min(deleteIndex, stack.pageCount - 1)
        return currentPageIndex
    }

    private mutating func cleanHistory(forPage index: Int) {
        undoOrder.removeAll { $0 == index }
        redoOrder.removeAll { $0 == index }
    }

    private func shiftDictionary<V>(_ dict: [Int: V], from startIndex: Int, delta: Int) -> [Int: V] {
        var result: [Int: V] = [:]
        result.reserveCapacity(dict.count)
        for (key, value) in dict {
            result[key >= startIndex ? key + delta : key] = value
        }
        return result
    }

    private func shiftSet(_ set: Set<Int>, from startIndex: Int, delta: Int) -> Set<Int> {
        var result: Set<Int> = []
        result.reserveCapacity(set.count)
        for key in set {
            result.insert(key >= startIndex ? key + delta : key)
        }
        return result
    }
}
