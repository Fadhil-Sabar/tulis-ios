#if canImport(UIKit)
import CoreGraphics
import Foundation
import PencilKit
import SwiftUI
import TulisCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

public final class InfiniteCanvasContainerView: UIView, UIScrollViewDelegate, PKCanvasViewDelegate {
    public static let worldOrigin = CGPoint(x: 100_000.0, y: 100_000.0)
    public static let canvasContentSize = CGSize(width: 200_000.0, height: 200_000.0)

    public let patternView = InfinitePaperPatternView()
    private var fitAfterLayout = false
    private var pendingInitialReopen: (scale: Float, tx: Float, ty: Float, lastPage: Int)?
    private var pendingScrollToPageIndex: Int?
    private var lastLayoutSize: CGSize = .zero

    public let highlighterCanvas = PKCanvasView()
    public let inkCanvas = PKCanvasView()

    public var onDrawingChanged: (() -> Void)?
    public var onPagedDrawingChanged: ((Set<Int>) -> Void)?
    public var onViewportChanged: ((Float, Float, Float) -> Void)?

    public private(set) var canvasMode: NoteMode = .infinite
    public private(set) var pageOrientation: PageOrientation = .portrait
    public private(set) var pageSize = CGSize(width: 1000, height: 1414)
    public private(set) var pageStack: PageStack?

    // Infinite mode state
    private var loadedStrokeMap: [PKStrokeKey: Stroke] = [:]

    // Paged mode state (strokes in canvas space, metadata keyed by page-local PKStrokeKey per page)
    private var residentInkStrokes: [Int: [PKStroke]] = [:]
    private var residentHighlighterStrokes: [Int: [PKStroke]] = [:]
    private var pagedLoadedStrokeMaps: [Int: [PKStrokeKey: Stroke]] = [:]
    private var failedPageIndices: Set<Int> = []
    private var inkOwnerCache: [PKStrokeKey: Int] = [:]
    private var highlighterOwnerCache: [PKStrokeKey: Int] = [:]

    public var isUpdatingInternally = false
    private var isSyncingViewport = false
    private var isInitializingViewport = false

    private var activeTool: Tool = .pen
    public private(set) var isErasing = false
    private lazy var eraserGesture = ImmediateDragGestureRecognizer(target: self, action: #selector(handleErase(_:)))
    private var lastErasePoint: CGPoint?
    private var toolConfig: ToolConfig?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        backgroundColor = TulisPalette.uiCanvas

        patternView.translatesAutoresizingMaskIntoConstraints = false
        patternView.isUserInteractionEnabled = false
        addSubview(patternView)

        configureCanvas(highlighterCanvas)
        configureCanvas(inkCanvas)

        addSubview(highlighterCanvas)
        addSubview(inkCanvas)
        let foreground = PaperForeground(frame: bounds)
        foreground.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        foreground.isUserInteractionEnabled = false
        foreground.backgroundColor = .clear
        foreground.isOpaque = false
        foreground.paper = patternView
        patternView.foreground = foreground
        addSubview(foreground)

        NSLayoutConstraint.activate([
            patternView.leadingAnchor.constraint(equalTo: leadingAnchor),
            patternView.trailingAnchor.constraint(equalTo: trailingAnchor),
            patternView.topAnchor.constraint(equalTo: topAnchor),
            patternView.bottomAnchor.constraint(equalTo: bottomAnchor),

            highlighterCanvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            highlighterCanvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            highlighterCanvas.topAnchor.constraint(equalTo: topAnchor),
            highlighterCanvas.bottomAnchor.constraint(equalTo: bottomAnchor),

            inkCanvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            inkCanvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            inkCanvas.topAnchor.constraint(equalTo: topAnchor),
            inkCanvas.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        highlighterCanvas.delegate = self
        inkCanvas.delegate = self

        eraserGesture.isEnabled = false
        inkCanvas.addGestureRecognizer(eraserGesture)
    }

    public func configure(mode: NoteMode, orientation: PageOrientation, pageCount: Int = 1) {
        canvasMode = mode
        pageOrientation = orientation
        pageSize = CGSize(width: CGFloat(orientation.pageW), height: CGFloat(orientation.pageH))

        if mode == .paged {
            backgroundColor = UIColor(red: 230 / 255, green: 221 / 255, blue: 200 / 255, alpha: 1.0)
            let stack = PageStack(pageCount: max(1, pageCount), orientation: orientation)
            pageStack = stack
            patternView.pageStack = stack
            patternView.pageSize = pageSize
            updateCanvasContentSize(for: stack)
        } else {
            backgroundColor = TulisPalette.uiCanvas
            pageStack = nil
            patternView.pageStack = nil
            patternView.pageSize = nil
            setCanvasContentSize(Self.canvasContentSize)
        }
        updatePatternViewport()
    }

    public func updatePageCount(_ pageCount: Int) {
        guard canvasMode == .paged else { return }
        let stack = PageStack(pageCount: max(1, pageCount), orientation: pageOrientation)
        pageStack = stack
        patternView.pageStack = stack
        updateCanvasContentSize(for: stack)
        patternView.setNeedsDisplay()
    }

    private func updateCanvasContentSize(for stack: PageStack) {
        let requiredHeight = max(
            Self.canvasContentSize.height,
            Self.worldOrigin.y + CGFloat(stack.totalHeight()) + 20_000.0
        )
        setCanvasContentSize(CGSize(width: Self.canvasContentSize.width, height: requiredHeight))
    }

    private func setCanvasContentSize(_ size: CGSize) {
        let wasSyncing = isSyncingViewport
        isSyncingViewport = true
        defer { isSyncingViewport = wasSyncing }
        if inkCanvas.contentSize != size {
            inkCanvas.contentSize = size
        }
        if highlighterCanvas.contentSize != size {
            highlighterCanvas.contentSize = size
        }
    }

    @objc private func handleErase(_ gesture: ImmediateDragGestureRecognizer) {
        let location = gesture.location(in: inkCanvas)
        let scale = max(inkCanvas.zoomScale, 0.01)
        let point = CGPoint(x: location.x / scale, y: location.y / scale)
        switch gesture.state {
        case .began:
            isErasing = true
            lastErasePoint = point
            erase(from: point, to: point, radius: 18 / scale)
        case .changed:
            erase(from: lastErasePoint ?? point, to: point, radius: 18 / scale)
            lastErasePoint = point
        case .ended, .cancelled, .failed:
            isErasing = false
            lastErasePoint = nil
            if canvasMode == .paged {
                reconcilePagedDrawingChanges(from: nil)
            } else {
                onDrawingChanged?()
            }
        default:
            break
        }
    }

    private func erase(from start: CGPoint, to end: CGPoint, radius: CGFloat) {
        let protectedRects: [CGRect]
        if canvasMode == .paged, let stack = pageStack, !failedPageIndices.isEmpty {
            protectedRects = failedPageIndices.map {
                PagedStrokeMapper.pageRectInCanvas(pageIndex: $0, stack: stack, worldOrigin: Self.worldOrigin)
            }
        } else {
            protectedRects = []
        }

        if let ink = Self.drawing(inkCanvas.drawing, erasingFrom: start, to: end, radius: radius, protectedRects: protectedRects) {
            inkCanvas.drawing = ink
        }
        if let highlighter = Self.drawing(highlighterCanvas.drawing, erasingFrom: start, to: end, radius: radius, protectedRects: protectedRects) {
            highlighterCanvas.drawing = highlighter
        }
    }

    private static func drawing(
        _ drawing: PKDrawing,
        erasingFrom start: CGPoint,
        to end: CGPoint,
        radius: CGFloat,
        protectedRects: [CGRect] = []
    ) -> PKDrawing? {
        let sweep = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y)
        ).insetBy(dx: -radius, dy: -radius)
        let kept = drawing.strokes.filter { stroke in
            if !protectedRects.isEmpty {
                let firstPoint = stroke.path.first?.location.applying(stroke.transform)
                if let p = firstPoint, protectedRects.contains(where: { $0.contains(p) }) {
                    return true
                }
            }
            guard stroke.renderBounds.intersects(sweep) else { return true }
            return !stroke.path.interpolatedPoints(by: .distance(2)).contains { sample in
                let p = sample.location.applying(stroke.transform)
                let reach = radius + max(sample.size.width, sample.size.height) / 2
                return distance(from: p, toSegment: start, end) <= reach
            }
        }
        return kept.count == drawing.strokes.count ? nil : PKDrawing(strokes: kept)
    }

    private static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private func configureCanvas(_ canvas: PKCanvasView) {
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.contentSize = Self.canvasContentSize
        canvas.minimumZoomScale = 0.08
        canvas.maximumZoomScale = 16.0
        canvas.bouncesZoom = true
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.drawingPolicy = .anyInput
    }

    public func setPaper(style: PaperStyle, spacing: Float) {
        patternView.paperStyle = style
        patternView.paperSpacing = spacing
        updatePatternViewport()
    }

    // MARK: - Infinite Mode Loading / Extraction

    public func loadStrokes(_ strokes: [Stroke], vpScale: Float, vpTx: Float, vpTy: Float) {
        isUpdatingInternally = true
        defer { isUpdatingInternally = false }

        loadedStrokeMap.removeAll()
        var inkPKStrokes: [PKStroke] = []
        var highlighterPKStrokes: [PKStroke] = []

        let originTransform = CGAffineTransform(translationX: Self.worldOrigin.x, y: Self.worldOrigin.y)

        for stroke in strokes {
            var pk = stroke.toPKStroke()
            let fullTransform = pk.transform.concatenating(originTransform)
            pk = PKStroke(ink: pk.ink, path: pk.path, transform: fullTransform)

            let key = PKStrokeKey(pkStroke: pk)
            loadedStrokeMap[key] = stroke

            if stroke.brushKind == .highlighter {
                highlighterPKStrokes.append(pk)
            } else {
                inkPKStrokes.append(pk)
            }
        }

        inkCanvas.drawing = PKDrawing(strokes: inkPKStrokes)
        highlighterCanvas.drawing = PKDrawing(strokes: highlighterPKStrokes)

        applyViewport(scale: vpScale, tx: vpTx, ty: vpTy)
    }

    public func extractStrokes() -> [Stroke] {
        var result: [Stroke] = []
        let backTransform = CGAffineTransform(translationX: -Self.worldOrigin.x, y: -Self.worldOrigin.y)

        for pkStroke in highlighterCanvas.drawing.strokes {
            let key = PKStrokeKey(pkStroke: pkStroke)
            if let existing = loadedStrokeMap[key] {
                result.append(existing)
            } else {
                let strokeWorldTransform = pkStroke.transform.concatenating(backTransform)
                let adjustedPK = PKStroke(ink: pkStroke.ink, path: pkStroke.path, transform: strokeWorldTransform)
                result.append(adjustedPK.toStroke(brushKind: .highlighter))
            }
        }

        for pkStroke in inkCanvas.drawing.strokes {
            let key = PKStrokeKey(pkStroke: pkStroke)
            if let existing = loadedStrokeMap[key] {
                result.append(existing)
            } else {
                let strokeWorldTransform = pkStroke.transform.concatenating(backTransform)
                let adjustedPK = PKStroke(ink: pkStroke.ink, path: pkStroke.path, transform: strokeWorldTransform)
                result.append(adjustedPK.toStroke(brushKind: nil))
            }
        }

        return result
    }

    // MARK: - Paged Mode Loading / Extraction / Eviction

    public func clearPagedPages(pageCount: Int) {
        updatePageCount(pageCount)
        residentInkStrokes.removeAll()
        residentHighlighterStrokes.removeAll()
        pagedLoadedStrokeMaps.removeAll()
        failedPageIndices.removeAll()
        inkOwnerCache.removeAll()
        highlighterOwnerCache.removeAll()
        patternView.pagedPages.removeAll()
        rebuildPagedCanvasDrawings()
        patternView.setNeedsDisplay()
    }

    public func setPagedPage(_ index: Int, content: PageContent, isFailed: Bool) {
        guard let stack = pageStack else { return }
        let offsetY = CGFloat(stack.offsetY(for: index))
        let canvasShift = CGAffineTransform(translationX: Self.worldOrigin.x, y: Self.worldOrigin.y + offsetY)

        var strokeMap: [PKStrokeKey: Stroke] = [:]
        var inkPK: [PKStroke] = []
        var highPK: [PKStroke] = []

        for stroke in content.strokes {
            let localPK = stroke.toPKStroke()
            strokeMap[PKStrokeKey(pkStroke: localPK)] = stroke

            let canvasTransform = localPK.transform.concatenating(canvasShift)
            let canvasPK = PKStroke(ink: localPK.ink, path: localPK.path, transform: canvasTransform)

            if stroke.brushKind == .highlighter {
                highPK.append(canvasPK)
            } else {
                inkPK.append(canvasPK)
            }
        }

        pagedLoadedStrokeMaps[index] = strokeMap
        residentInkStrokes[index] = inkPK
        residentHighlighterStrokes[index] = highPK
        if isFailed {
            failedPageIndices.insert(index)
        } else {
            failedPageIndices.remove(index)
        }
        patternView.pagedPages[index] = PagedRenderPage(
            texts: content.texts,
            images: content.images,
            isFailed: isFailed
        )

        rebuildPagedCanvasDrawings()
        patternView.setNeedsDisplay()
    }

    public func setPagedPageObjects(_ index: Int, texts: [TextItem], images: [PageImage]) {
        var entry = patternView.pagedPages[index] ?? PagedRenderPage()
        entry.texts = texts
        entry.images = images
        patternView.pagedPages[index] = entry
        patternView.setNeedsDisplay()
    }

    public func setPagedPageDrawing(
        _ index: Int,
        inkLocal: PKDrawing,
        highlighterLocal: PKDrawing,
        texts: [TextItem],
        images: [PageImage]
    ) {
        guard let stack = pageStack else { return }
        let offsetY = CGFloat(stack.offsetY(for: index))
        let dx = Self.worldOrigin.x
        let dy = Self.worldOrigin.y + offsetY

        residentInkStrokes[index] = inkLocal.strokes.map { PagedStrokeMapper.shiftStroke($0, dx: dx, dy: dy) }
        residentHighlighterStrokes[index] = highlighterLocal.strokes.map { PagedStrokeMapper.shiftStroke($0, dx: dx, dy: dy) }

        var entry = patternView.pagedPages[index] ?? PagedRenderPage()
        entry.texts = texts
        entry.images = images
        patternView.pagedPages[index] = entry

        rebuildPagedCanvasDrawings()
        patternView.setNeedsDisplay()
    }

    public func evictPagedPage(_ index: Int) {
        residentInkStrokes.removeValue(forKey: index)
        residentHighlighterStrokes.removeValue(forKey: index)
        pagedLoadedStrokeMaps.removeValue(forKey: index)
        failedPageIndices.remove(index)
        patternView.pagedPages.removeValue(forKey: index)
        rebuildPagedCanvasDrawings()
        patternView.setNeedsDisplay()
    }

    public func extractStrokes(forPage index: Int) -> [Stroke] {
        guard let stack = pageStack else { return [] }
        let offsetY = CGFloat(stack.offsetY(for: index))
        let backShift = CGAffineTransform(translationX: -Self.worldOrigin.x, y: -(Self.worldOrigin.y + offsetY))
        let map = pagedLoadedStrokeMaps[index] ?? [:]

        var result: [Stroke] = []
        for pk in residentHighlighterStrokes[index] ?? [] {
            let localTransform = pk.transform.concatenating(backShift)
            let localPK = PKStroke(ink: pk.ink, path: pk.path, transform: localTransform)
            if let existing = map[PKStrokeKey(pkStroke: localPK)] {
                result.append(existing)
            } else {
                result.append(localPK.toStroke(brushKind: .highlighter))
            }
        }
        for pk in residentInkStrokes[index] ?? [] {
            let localTransform = pk.transform.concatenating(backShift)
            let localPK = PKStroke(ink: pk.ink, path: pk.path, transform: localTransform)
            if let existing = map[PKStrokeKey(pkStroke: localPK)] {
                result.append(existing)
            } else {
                result.append(localPK.toStroke(brushKind: nil))
            }
        }
        return result
    }

    public func extractLocalDrawings(forPage index: Int) -> (ink: PKDrawing, highlighter: PKDrawing) {
        guard let stack = pageStack else { return (PKDrawing(), PKDrawing()) }
        let dx = -Self.worldOrigin.x
        let dy = -(Self.worldOrigin.y + CGFloat(stack.offsetY(for: index)))
        let inkStrokes = (residentInkStrokes[index] ?? []).map { PagedStrokeMapper.shiftStroke($0, dx: dx, dy: dy) }
        let highStrokes = (residentHighlighterStrokes[index] ?? []).map { PagedStrokeMapper.shiftStroke($0, dx: dx, dy: dy) }
        return (PKDrawing(strokes: inkStrokes), PKDrawing(strokes: highStrokes))
    }

    public func pagedLoadedTexts(forPage index: Int) -> [TextItem] {
        patternView.pagedPages[index]?.texts ?? []
    }

    public func pagedLoadedImages(forPage index: Int) -> [PageImage] {
        patternView.pagedPages[index]?.images ?? []
    }

    private func rebuildPagedCanvasDrawings() {
        isUpdatingInternally = true
        defer { isUpdatingInternally = false }

        let indices = Set(residentInkStrokes.keys).union(residentHighlighterStrokes.keys).sorted()
        var allInk: [PKStroke] = []
        var allHigh: [PKStroke] = []
        var newInkOwners: [PKStrokeKey: Int] = [:]
        var newHighOwners: [PKStrokeKey: Int] = [:]

        for idx in indices {
            for pk in residentInkStrokes[idx] ?? [] {
                allInk.append(pk)
                newInkOwners[PKStrokeKey(pkStroke: pk)] = idx
            }
            for pk in residentHighlighterStrokes[idx] ?? [] {
                allHigh.append(pk)
                newHighOwners[PKStrokeKey(pkStroke: pk)] = idx
            }
        }

        inkOwnerCache = newInkOwners
        highlighterOwnerCache = newHighOwners
        inkCanvas.drawing = PKDrawing(strokes: allInk)
        highlighterCanvas.drawing = PKDrawing(strokes: allHigh)
    }

    // MARK: - Viewport & Navigation

    public func configureInitialPagedViewport(
        savedScale: Float,
        savedTx: Float,
        savedTy: Float,
        lastPage: Int
    ) {
        guard canvasMode == .paged, let stack = pageStack else {
            applyViewport(scale: savedScale, tx: savedTx, ty: savedTy)
            return
        }
        guard !bounds.isEmpty else {
            pendingInitialReopen = (savedScale, savedTx, savedTy, lastPage)
            return
        }
        pendingInitialReopen = nil
        let vp = stack.reopenViewport(
            savedScale: savedScale,
            savedTx: savedTx,
            savedTy: savedTy,
            lastPage: lastPage,
            viewWidth: Float(bounds.width),
            viewHeight: Float(bounds.height),
            topInset: Float(safeAreaInsets.top),
            bottomInset: Float(safeAreaInsets.bottom)
        )
        applyViewport(scale: vp.scale, tx: vp.tx, ty: vp.ty)
        onViewportChanged?(vp.scale, vp.tx, vp.ty)
    }

    public func applyViewport(scale: Float, tx: Float, ty: Float) {
        let clampedScale = CGFloat(min(max(scale, 0.08), 16.0))
        var targetTx = tx
        var targetTy = ty
        if canvasMode == .paged, let stack = pageStack, !bounds.isEmpty {
            let clamped = stack.clampedViewport(
                scale: Float(clampedScale),
                tx: tx,
                ty: ty,
                viewWidth: Float(bounds.width),
                viewHeight: Float(bounds.height)
            )
            targetTx = clamped.tx
            targetTy = clamped.ty
        }

        let offset = ViewportMapping.contentOffset(
            scale: Float(clampedScale),
            tx: targetTx,
            ty: targetTy,
            originX: Double(Self.worldOrigin.x),
            originY: Double(Self.worldOrigin.y)
        )
        let pt = CGPoint(x: offset.offsetX, y: offset.offsetY)

        isInitializingViewport = true
        isSyncingViewport = true
        defer {
            isInitializingViewport = false
            isSyncingViewport = false
        }

        inkCanvas.zoomScale = clampedScale
        inkCanvas.contentOffset = pt

        highlighterCanvas.zoomScale = clampedScale
        highlighterCanvas.contentOffset = pt

        updatePatternViewport()
    }

    public func currentViewport() -> (scale: Float, tx: Float, ty: Float) {
        let activeCanvas = (activeTool == .highlighter) ? highlighterCanvas : inkCanvas
        let s = Float(activeCanvas.zoomScale)
        let off = activeCanvas.contentOffset
        let vp = ViewportMapping.viewportTranslation(
            scale: s,
            offsetX: Double(off.x),
            offsetY: Double(off.y),
            originX: Double(Self.worldOrigin.x),
            originY: Double(Self.worldOrigin.y)
        )
        return (scale: s, tx: vp.tx, ty: vp.ty)
    }

    public func visibleWorldVerticalRange() -> (top: Float, bottom: Float)? {
        guard !bounds.isEmpty else { return nil }
        let vp = currentViewport()
        let top = Float(ViewportMapping.screenToWorld(
            screenX: 0,
            screenY: 0,
            scale: vp.scale,
            tx: vp.tx,
            ty: vp.ty
        ).worldY)
        let bottom = Float(ViewportMapping.screenToWorld(
            screenX: Double(bounds.width),
            screenY: Double(bounds.height),
            scale: vp.scale,
            tx: vp.tx,
            ty: vp.ty
        ).worldY)
        return (top, bottom)
    }

    public func visiblePageIndex(preferredIndex: Int? = nil) -> Int {
        guard let stack = pageStack, let range = visibleWorldVerticalRange() else { return 0 }
        return stack.visiblePageIndex(top: range.top, bottom: range.bottom, preferredIndex: preferredIndex)
    }

    public func scrollToPage(_ index: Int) {
        guard canvasMode == .paged, let stack = pageStack else { return }
        guard !bounds.isEmpty else {
            pendingScrollToPageIndex = index
            return
        }
        pendingScrollToPageIndex = nil
        let current = currentViewport()
        let topMargin = Float(safeAreaInsets.top + 140.0)
        let target = stack.scrollToPageViewport(
            pageIndex: index,
            scale: current.scale,
            currentTx: current.tx,
            viewWidth: Float(bounds.width),
            viewHeight: Float(bounds.height),
            topMargin: topMargin
        )
        applyViewport(scale: current.scale, tx: target.tx, ty: target.ty)
        onViewportChanged?(current.scale, target.tx, target.ty)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard !bounds.isEmpty else { return }
        let sizeChanged = bounds.size != lastLayoutSize
        lastLayoutSize = bounds.size

        if let pending = pendingInitialReopen, canvasMode == .paged, let stack = pageStack {
            pendingInitialReopen = nil
            fitAfterLayout = false
            let vp = stack.reopenViewport(
                savedScale: pending.scale,
                savedTx: pending.tx,
                savedTy: pending.ty,
                lastPage: pending.lastPage,
                viewWidth: Float(bounds.width),
                viewHeight: Float(bounds.height),
                topInset: Float(safeAreaInsets.top),
                bottomInset: Float(safeAreaInsets.bottom)
            )
            applyViewport(scale: vp.scale, tx: vp.tx, ty: vp.ty)
            onViewportChanged?(vp.scale, vp.tx, vp.ty)
            return
        }

        if let targetPage = pendingScrollToPageIndex, canvasMode == .paged {
            pendingScrollToPageIndex = nil
            scrollToPage(targetPage)
            return
        }

        if fitAfterLayout {
            fitAfterLayout = false
            resetCenter()
            return
        }

        if sizeChanged && canvasMode == .paged {
            let vp = currentViewport()
            applyViewport(scale: vp.scale, tx: vp.tx, ty: vp.ty)
            onViewportChanged?(vp.scale, vp.tx, vp.ty)
        }
    }

    public func resetCenter(pageIndex: Int = 0) {
        guard !bounds.isEmpty else {
            fitAfterLayout = true
            return
        }
        let scale: Float
        let tx: Float
        let ty: Float
        if canvasMode == .paged, let stack = pageStack {
            let targetIndex = pageIndex > 0 ? pageIndex : visiblePageIndex()
            let vp = stack.fitPageViewport(
                viewWidth: Float(bounds.width),
                viewHeight: Float(bounds.height),
                topInset: Float(safeAreaInsets.top),
                bottomInset: Float(safeAreaInsets.bottom),
                currentPageIndex: targetIndex
            )
            scale = vp.scale
            tx = vp.tx
            ty = vp.ty
        } else if canvasMode == .paged {
            let height = bounds.height - safeAreaInsets.top - safeAreaInsets.bottom - 250
            let s = max(0.08, min((bounds.width - 24) / pageSize.width, height / pageSize.height))
            scale = Float(s)
            tx = Float((bounds.width - pageSize.width * s) / 2)
            ty = Float(safeAreaInsets.top + 160 + (height - pageSize.height * s) / 2)
        } else {
            scale = 1
            tx = Float(bounds.midX)
            ty = Float(bounds.midY)
        }
        applyViewport(scale: scale, tx: tx, ty: ty)
        onViewportChanged?(scale, tx, ty)
    }

    // MARK: - Tool Application

    public func applyTool(tool: Tool, color: Int32, width: Float, fingerDraws: Bool) {
        let config = ToolConfig(tool: tool, color: color, width: width, fingerDraws: fingerDraws)
        guard config != toolConfig else { return }
        toolConfig = config
        self.activeTool = tool

        let uiCol = StrokeConversion.uiColor(fromArgb: color)
        let drawPolicy: PKCanvasViewDrawingPolicy = fingerDraws ? .anyInput : .pencilOnly

        highlighterCanvas.drawingPolicy = drawPolicy
        inkCanvas.drawingPolicy = drawPolicy

        inkCanvas.drawingGestureRecognizer.isEnabled = true
        highlighterCanvas.drawingGestureRecognizer.isEnabled = true
        eraserGesture.isEnabled = tool == .eraser
        let panTouches = fingerDraws ? 2 : 1
        inkCanvas.panGestureRecognizer.minimumNumberOfTouches = panTouches
        highlighterCanvas.panGestureRecognizer.minimumNumberOfTouches = panTouches

        switch tool {
        case .pen:
            highlighterCanvas.isUserInteractionEnabled = false
            inkCanvas.isUserInteractionEnabled = true
            inkCanvas.tool = PKInkingTool(.pen, color: uiCol, width: CGFloat(width))

        case .marker:
            highlighterCanvas.isUserInteractionEnabled = false
            inkCanvas.isUserInteractionEnabled = true
            inkCanvas.tool = PKInkingTool(.monoline, color: uiCol, width: CGFloat(width))

        case .highlighter:
            inkCanvas.isUserInteractionEnabled = false
            highlighterCanvas.isUserInteractionEnabled = true
            let (r, g, b, _) = StrokeMath.rgbaComponents(fromArgb: color)
            let highColor = UIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 0.4)
            highlighterCanvas.tool = PKInkingTool(.marker, color: highColor, width: CGFloat(width))

        case .eraser:
            highlighterCanvas.isUserInteractionEnabled = false
            inkCanvas.isUserInteractionEnabled = true
            inkCanvas.drawingGestureRecognizer.isEnabled = false
            eraserGesture.allowedTouchTypes = fingerDraws
                ? [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
                : [NSNumber(value: UITouch.TouchType.pencil.rawValue)]

        case .pan:
            highlighterCanvas.isUserInteractionEnabled = false
            inkCanvas.isUserInteractionEnabled = true
            inkCanvas.drawingGestureRecognizer.isEnabled = false
            inkCanvas.panGestureRecognizer.minimumNumberOfTouches = 1

        default:
            highlighterCanvas.isUserInteractionEnabled = false
            inkCanvas.isUserInteractionEnabled = true
            inkCanvas.tool = PKInkingTool(.pen, color: uiCol, width: CGFloat(width))
        }
    }

    private func updatePatternViewport() {
        let vp = currentViewport()
        patternView.scale = vp.scale
        patternView.tx = vp.tx
        patternView.ty = vp.ty
        patternView.foreground?.setNeedsDisplay()
        patternView.setNeedsDisplay()
    }

    // MARK: - UIScrollViewDelegate

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isSyncingViewport else { return }
        isSyncingViewport = true
        defer { isSyncingViewport = false }

        let active = scrollView === highlighterCanvas ? highlighterCanvas : inkCanvas
        var offset = active.contentOffset

        if canvasMode == .paged, let stack = pageStack, !isInitializingViewport, !bounds.isEmpty {
            let s = Float(active.zoomScale)
            let vp = ViewportMapping.viewportTranslation(
                scale: s,
                offsetX: Double(offset.x),
                offsetY: Double(offset.y),
                originX: Double(Self.worldOrigin.x),
                originY: Double(Self.worldOrigin.y)
            )
            let clamped = stack.clampedViewport(
                scale: s,
                tx: vp.tx,
                ty: vp.ty,
                viewWidth: Float(bounds.width),
                viewHeight: Float(bounds.height)
            )
            if abs(clamped.tx - vp.tx) > 0.5 || abs(clamped.ty - vp.ty) > 0.5 {
                let cOffset = ViewportMapping.contentOffset(
                    scale: s,
                    tx: clamped.tx,
                    ty: clamped.ty,
                    originX: Double(Self.worldOrigin.x),
                    originY: Double(Self.worldOrigin.y)
                )
                offset = CGPoint(x: cOffset.offsetX, y: cOffset.offsetY)
                inkCanvas.contentOffset = offset
                highlighterCanvas.contentOffset = offset
            }
        }

        if scrollView === inkCanvas {
            highlighterCanvas.contentOffset = offset
        } else if scrollView === highlighterCanvas {
            inkCanvas.contentOffset = offset
        }

        updatePatternViewport()
        guard !isInitializingViewport else { return }
        let vp = currentViewport()
        onViewportChanged?(vp.scale, vp.tx, vp.ty)
    }

    public func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !isSyncingViewport else { return }
        isSyncingViewport = true
        defer { isSyncingViewport = false }

        if scrollView === inkCanvas {
            highlighterCanvas.zoomScale = inkCanvas.zoomScale
            highlighterCanvas.contentOffset = inkCanvas.contentOffset
        } else if scrollView === highlighterCanvas {
            inkCanvas.zoomScale = highlighterCanvas.zoomScale
            inkCanvas.contentOffset = highlighterCanvas.contentOffset
        }

        updatePatternViewport()
        guard !isInitializingViewport else { return }
        let vp = currentViewport()
        onViewportChanged?(vp.scale, vp.tx, vp.ty)
    }

    // MARK: - PKCanvasViewDelegate

    public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isUpdatingInternally, !isErasing else { return }
        if canvasMode == .paged {
            reconcilePagedDrawingChanges(from: canvasView)
        } else {
            if canvasView === inkCanvas { applySyntheticPressureToNewPenStroke() }
            onDrawingChanged?()
        }
    }

    private func reconcilePagedDrawingChanges(from sourceCanvas: PKCanvasView?) {
        guard let stack = pageStack else { return }
        let residentSet = Set(patternView.pagedPages.keys)
        let previousTotalInkCount = residentInkStrokes.values.reduce(0) { $0 + $1.count }

        var newInkByPage: [Int: [PKStroke]] = [:]
        var newHighByPage: [Int: [PKStroke]] = [:]
        for idx in residentSet {
            newInkByPage[idx] = []
            newHighByPage[idx] = []
        }

        var filteredInk: [PKStroke] = []
        var rejectedInk = false
        for pk in inkCanvas.drawing.strokes {
            let key = PKStrokeKey(pkStroke: pk)
            let owner: Int?
            if let cached = inkOwnerCache[key], residentSet.contains(cached), !failedPageIndices.contains(cached) {
                owner = cached
            } else {
                owner = PagedStrokeMapper.resolvePageIndex(
                    for: pk,
                    stack: stack,
                    residentPageIndices: residentSet,
                    failedPageIndices: failedPageIndices,
                    worldOrigin: Self.worldOrigin
                )
            }
            if let owner {
                newInkByPage[owner, default: []].append(pk)
                filteredInk.append(pk)
            } else {
                rejectedInk = true
            }
        }

        var filteredHigh: [PKStroke] = []
        var rejectedHigh = false
        for pk in highlighterCanvas.drawing.strokes {
            let key = PKStrokeKey(pkStroke: pk)
            let owner: Int?
            if let cached = highlighterOwnerCache[key], residentSet.contains(cached), !failedPageIndices.contains(cached) {
                owner = cached
            } else {
                owner = PagedStrokeMapper.resolvePageIndex(
                    for: pk,
                    stack: stack,
                    residentPageIndices: residentSet,
                    failedPageIndices: failedPageIndices,
                    worldOrigin: Self.worldOrigin
                )
            }
            if let owner {
                newHighByPage[owner, default: []].append(pk)
                filteredHigh.append(pk)
            } else {
                rejectedHigh = true
            }
        }

        if rejectedInk || rejectedHigh {
            isUpdatingInternally = true
            if rejectedInk { inkCanvas.drawing = PKDrawing(strokes: filteredInk) }
            if rejectedHigh { highlighterCanvas.drawing = PKDrawing(strokes: filteredHigh) }
            isUpdatingInternally = false
        }

        if sourceCanvas === inkCanvas,
           !rejectedInk,
           filteredInk.count > previousTotalInkCount,
           toolConfig?.tool == .pen,
           let last = filteredInk.last,
           last.ink.inkType == .pen,
           last.path.count > 1 {
            let forces = last.path.map(\.force)
            if let first = forces.first, forces.allSatisfy({ abs($0 - first) < 0.001 }) {
                let updated = StrokeConversion.withSyntheticPressure(last)
                filteredInk[filteredInk.count - 1] = updated
                isUpdatingInternally = true
                inkCanvas.drawing = PKDrawing(strokes: filteredInk)
                isUpdatingInternally = false
                if let owner = PagedStrokeMapper.resolvePageIndex(
                    for: updated,
                    stack: stack,
                    residentPageIndices: residentSet,
                    failedPageIndices: failedPageIndices,
                    worldOrigin: Self.worldOrigin
                ), var pageStrokes = newInkByPage[owner], !pageStrokes.isEmpty {
                    pageStrokes[pageStrokes.count - 1] = updated
                    newInkByPage[owner] = pageStrokes
                }
            }
        }

        var changedPages: Set<Int> = []
        var updatedInkOwners: [PKStrokeKey: Int] = [:]
        var updatedHighOwners: [PKStrokeKey: Int] = [:]

        for idx in residentSet {
            let oldInk = residentInkStrokes[idx] ?? []
            let newInk = newInkByPage[idx] ?? []
            if !Self.strokesEqual(oldInk, newInk) {
                changedPages.insert(idx)
            }
            residentInkStrokes[idx] = newInk
            for pk in newInk {
                updatedInkOwners[PKStrokeKey(pkStroke: pk)] = idx
            }

            let oldHigh = residentHighlighterStrokes[idx] ?? []
            let newHigh = newHighByPage[idx] ?? []
            if !Self.strokesEqual(oldHigh, newHigh) {
                changedPages.insert(idx)
            }
            residentHighlighterStrokes[idx] = newHigh
            for pk in newHigh {
                updatedHighOwners[PKStrokeKey(pkStroke: pk)] = idx
            }
        }

        inkOwnerCache = updatedInkOwners
        highlighterOwnerCache = updatedHighOwners

        if !changedPages.isEmpty {
            onPagedDrawingChanged?(changedPages)
        }
    }

    private static func strokesEqual(_ lhs: [PKStroke], _ rhs: [PKStroke]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            if a.path.count != b.path.count || a.transform != b.transform || a.renderBounds != b.renderBounds {
                return false
            }
        }
        return true
    }
}

extension InfiniteCanvasContainerView {
    private func applySyntheticPressureToNewPenStroke() {
        guard toolConfig?.tool == .pen else { return }
        var strokes = inkCanvas.drawing.strokes
        guard let last = strokes.last, last.ink.inkType == .pen, last.path.count > 1 else { return }
        let forces = last.path.map(\.force)
        guard let first = forces.first, forces.allSatisfy({ abs($0 - first) < 0.001 }) else { return }
        strokes[strokes.count - 1] = StrokeConversion.withSyntheticPressure(last)
        isUpdatingInternally = true
        inkCanvas.drawing = PKDrawing(strokes: strokes)
        isUpdatingInternally = false
    }
}

private struct ToolConfig: Equatable {
    let tool: Tool
    let color: Int32
    let width: Float
    let fingerDraws: Bool
}

public final class ImmediateDragGestureRecognizer: UIGestureRecognizer {
    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.count == 1, numberOfTouches <= 1 else {
            state = state == .possible ? .failed : .cancelled
            return
        }
        state = .began
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .changed
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .ended
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }
}

private final class PaperForeground: UIView {
    weak var paper: InfinitePaperPatternView?

    override func draw(_ rect: CGRect) {
        guard let paper, let context = UIGraphicsGetCurrentContext() else { return }
        let scale = CGFloat(paper.scale)
        guard scale > 0 else { return }

        func drawText(_ texts: [TextItem], origin: CGPoint, clip: CGRect) {
            guard !texts.isEmpty else { return }
            context.saveGState()
            context.clip(to: clip)
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: scale, y: scale)
            for text in texts { NotebookExport.draw(text: text, context: context) }
            context.restoreGState()
        }

        let origin = CGPoint(x: CGFloat(paper.tx), y: CGFloat(paper.ty))
        guard let stack = paper.pageStack else {
            drawText(paper.texts, origin: origin, clip: rect)
            return
        }
        let desk = UIBezierPath(rect: rect)
        desk.usesEvenOddFillRule = true
        let top = Float((rect.minY - origin.y) / scale)
        let bottom = Float((rect.maxY - origin.y) / scale)
        if let visible = stack.visibleRange(top: top, bottom: bottom) {
            for index in visible {
                let box = CGRect(x: origin.x, y: origin.y + CGFloat(stack.offsetY(for: index)) * scale,
                                 width: CGFloat(stack.pageWidth) * scale, height: CGFloat(stack.pageHeight) * scale)
                desk.append(UIBezierPath(rect: box))
                drawText(paper.pagedPages[index]?.texts ?? [], origin: box.origin, clip: box)
            }
        }
        superview?.backgroundColor?.setFill()
        desk.fill()
    }
}

public final class InfinitePaperPatternView: UIView {
    var pageSize: CGSize?
    var pageStack: PageStack?
    fileprivate weak var foreground: PaperForeground?
    var pagedPages: [Int: PagedRenderPage] = [:] { didSet { foreground?.setNeedsDisplay() } }
    var texts: [TextItem] = [] { didSet { foreground?.setNeedsDisplay() } }
    var images: [PageImage] = []
    var directory: URL?
    public var paperStyle: PaperStyle = .dots
    public var paperSpacing: Float = 28.0
    public var scale: Float = 1.0
    public var tx: Float = 0.0
    public var ty: Float = 0.0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .clear
        isOpaque = false
    }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        if let stack = pageStack {
            drawPagedStack(stack: stack, rect: rect, context: ctx)
            return
        }

        if let pageSize {
            let page = CGRect(
                x: CGFloat(tx),
                y: CGFloat(ty),
                width: pageSize.width * CGFloat(scale),
                height: pageSize.height * CGFloat(scale)
            )
            guard page.intersects(rect) else { return }
            UIColor.white.setFill()
            ctx.fill(page)
            UIColor(white: 0.2, alpha: 0.25).setStroke()
            ctx.stroke(page)
            ctx.clip(to: page)
        }
        defer {
            if let directory, !images.isEmpty {
                ctx.saveGState()
                ctx.translateBy(x: CGFloat(tx), y: CGFloat(ty))
                ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                NotebookExport.drawImages(images, directory: directory, context: ctx)
                ctx.restoreGState()
            }
        }
        guard paperStyle != .plain else { return }

        let s = CGFloat(scale)
        let stepScreen = CGFloat(max(paperSpacing, 12.0)) * s
        guard stepScreen >= 4.0 else { return }

        let originScreen = ViewportMapping.worldToScreen(
            worldX: pageSize == nil ? 10 : 0,
            worldY: pageSize == nil ? 14 : 0,
            scale: scale,
            tx: tx,
            ty: ty
        )
        drawPattern(
            context: ctx,
            clipRect: rect,
            originX: originScreen.screenX,
            originY: originScreen.screenY,
            stepScreen: stepScreen
        )
    }

    private func drawPagedStack(stack: PageStack, rect: CGRect, context ctx: CGContext) {
        let s = Double(max(scale, 0.01))
        let visTop = Float((Double(rect.minY) - Double(ty)) / s)
        let visBottom = Float((Double(rect.maxY) - Double(ty)) / s)
        guard let visibleRange = stack.visibleRange(top: visTop, bottom: visBottom) else { return }

        let pageW = CGFloat(stack.pageWidth) * CGFloat(scale)
        let pageH = CGFloat(stack.pageHeight) * CGFloat(scale)
        let sheetColor = UIColor(red: 1.0, green: 253 / 255, blue: 246 / 255, alpha: 1.0)
        let borderColor = UIColor(red: 43 / 255, green: 39 / 255, blue: 36 / 255, alpha: 0.35)

        for i in visibleRange {
            let offsetY = CGFloat(stack.offsetY(for: i))
            let pageTopScreen = offsetY * CGFloat(scale) + CGFloat(ty)
            let pageRect = CGRect(x: CGFloat(tx), y: pageTopScreen, width: pageW, height: pageH)
            guard pageRect.intersects(rect) else { continue }

            sheetColor.setFill()
            ctx.fill(pageRect)

            borderColor.setStroke()
            ctx.setLineWidth(1.5)
            ctx.stroke(pageRect)

            ctx.saveGState()
            ctx.clip(to: pageRect)

            let clipRect = pageRect.intersection(rect)
            if paperStyle != .plain {
                let stepScreen = CGFloat(max(paperSpacing, 12.0)) * CGFloat(scale)
                if stepScreen >= 4.0 {
                    let originScreen = ViewportMapping.worldToScreen(
                        worldX: Double(paperSpacing),
                        worldY: Double(offsetY) + Double(paperSpacing),
                        scale: scale,
                        tx: tx,
                        ty: ty
                    )
                    drawPattern(
                        context: ctx,
                        clipRect: clipRect,
                        originX: originScreen.screenX,
                        originY: originScreen.screenY,
                        stepScreen: stepScreen
                    )
                }
            }

            if let page = pagedPages[i] {
                if let directory, !page.images.isEmpty {
                    ctx.saveGState()
                    ctx.translateBy(x: CGFloat(tx), y: pageTopScreen)
                    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                    NotebookExport.drawImages(page.images, directory: directory, context: ctx)
                    ctx.restoreGState()
                }
                if page.isFailed {
                    let note = "Halaman \(i + 1) tidak bisa dibuka (hanya baca)" as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .foregroundColor: TulisPalette.uiInkSoft,
                        .font: UIFont.systemFont(ofSize: max(11, 16 * CGFloat(scale)), weight: .medium)
                    ]
                    let size = note.size(withAttributes: attrs)
                    let origin = CGPoint(x: pageRect.midX - size.width / 2, y: pageRect.midY - size.height / 2)
                    note.draw(at: origin, withAttributes: attrs)
                }
            }

            ctx.restoreGState()
        }
    }

    private func drawPattern(
        context ctx: CGContext,
        clipRect: CGRect,
        originX: Double,
        originY: Double,
        stepScreen: CGFloat
    ) {
        let dotColor = UIColor(red: 43 / 255, green: 39 / 255, blue: 36 / 255, alpha: 0.18)
        let lineColor = UIColor(red: 43 / 255, green: 39 / 255, blue: 36 / 255, alpha: 0.12)
        let step = Double(stepScreen)
        let firstX = originX + ceil((Double(clipRect.minX) - originX) / step) * step
        let firstY = originY + ceil((Double(clipRect.minY) - originY) / step) * step

        switch paperStyle {
        case .plain:
            break
        case .dots:
            ctx.setFillColor(dotColor.cgColor)
            var y = CGFloat(firstY)
            while y <= clipRect.maxY {
                var x = CGFloat(firstX)
                while x <= clipRect.maxX {
                    ctx.fillEllipse(in: CGRect(x: x - 1.0, y: y - 1.0, width: 2.0, height: 2.0))
                    x += stepScreen
                }
                y += stepScreen
            }
        case .grid:
            ctx.setStrokeColor(lineColor.cgColor)
            ctx.setLineWidth(1.0)
            var x = CGFloat(firstX)
            while x <= clipRect.maxX {
                ctx.move(to: CGPoint(x: x, y: clipRect.minY))
                ctx.addLine(to: CGPoint(x: x, y: clipRect.maxY))
                x += stepScreen
            }
            var y = CGFloat(firstY)
            while y <= clipRect.maxY {
                ctx.move(to: CGPoint(x: clipRect.minX, y: y))
                ctx.addLine(to: CGPoint(x: clipRect.maxX, y: y))
                y += stepScreen
            }
            ctx.strokePath()
        case .lines:
            ctx.setStrokeColor(lineColor.cgColor)
            ctx.setLineWidth(1.0)
            var y = CGFloat(firstY)
            while y <= clipRect.maxY {
                ctx.move(to: CGPoint(x: clipRect.minX, y: y))
                ctx.addLine(to: CGPoint(x: clipRect.maxX, y: y))
                y += stepScreen
            }
            ctx.strokePath()
        }
    }
}

public struct PKStrokeKey: Hashable, Sendable {
    public let count: Int
    public let firstX: Int
    public let firstY: Int
    public let lastX: Int
    public let lastY: Int
    private let created: Date
    public let transformTx: Int
    public let transformTy: Int

    public init(pkStroke: PKStroke) {
        let path = pkStroke.path
        self.created = path.creationDate
        self.count = path.count
        if let first = path.first {
            self.firstX = Int((first.location.x * 10).rounded())
            self.firstY = Int((first.location.y * 10).rounded())
        } else {
            self.firstX = 0
            self.firstY = 0
        }
        if let last = path.last {
            self.lastX = Int((last.location.x * 10).rounded())
            self.lastY = Int((last.location.y * 10).rounded())
        } else {
            self.lastX = 0
            self.lastY = 0
        }
        self.transformTx = Int((pkStroke.transform.tx * 10).rounded())
        self.transformTy = Int((pkStroke.transform.ty * 10).rounded())
    }
}
#endif
