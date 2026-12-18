#if canImport(UIKit)
import CoreGraphics
import Foundation
import PencilKit
import TulisCore
import UIKit

public struct PagedRenderPage {
    public var texts: [TextItem]
    public var images: [PageImage]
    public var isFailed: Bool

    public init(texts: [TextItem] = [], images: [PageImage] = [], isFailed: Bool = false) {
        self.texts = texts
        self.images = images
        self.isFailed = isFailed
    }
}

public enum PagedStrokeMapper {
    public static func shiftStroke(_ pkStroke: PKStroke, dx: CGFloat, dy: CGFloat) -> PKStroke {
        let translated = pkStroke.transform.concatenating(CGAffineTransform(translationX: dx, y: dy))
        return PKStroke(ink: pkStroke.ink, path: pkStroke.path, transform: translated, mask: pkStroke.mask)
    }

    public static func shiftDrawing(_ drawing: PKDrawing, dx: CGFloat, dy: CGFloat) -> PKDrawing {
        PKDrawing(strokes: drawing.strokes.map { shiftStroke($0, dx: dx, dy: dy) })
    }

    public static func pageRectInCanvas(pageIndex: Int, stack: PageStack, worldOrigin: CGPoint) -> CGRect {
        CGRect(
            x: worldOrigin.x,
            y: worldOrigin.y + CGFloat(stack.offsetY(for: pageIndex)),
            width: CGFloat(stack.pageWidth),
            height: CGFloat(stack.pageHeight)
        )
    }

    public static func resolvePageIndex(
        for pkStroke: PKStroke,
        stack: PageStack,
        residentPageIndices: Set<Int>,
        failedPageIndices: Set<Int>,
        worldOrigin: CGPoint
    ) -> Int? {
        if let first = pkStroke.path.first {
            let canvasPoint = first.location.applying(pkStroke.transform)
            let worldX = Float(canvasPoint.x - worldOrigin.x)
            let worldY = Float(canvasPoint.y - worldOrigin.y)
            if let hit = stack.hitPage(worldX: worldX, worldY: worldY),
               residentPageIndices.contains(hit.pageIndex),
               !failedPageIndices.contains(hit.pageIndex) {
                return hit.pageIndex
            }
        }

        let strokeBounds = pkStroke.renderBounds
        var bestIndex: Int?
        var bestArea: CGFloat = 0

        for idx in residentPageIndices where !failedPageIndices.contains(idx) {
            let rect = pageRectInCanvas(pageIndex: idx, stack: stack, worldOrigin: worldOrigin)
            let intersection = strokeBounds.intersection(rect)
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestIndex = idx
            }
        }
        return bestIndex
    }
}

public struct PagedUndoSnapshot {
    public let inkDrawing: PKDrawing
    public let highlighterDrawing: PKDrawing
    public let texts: [TextItem]
    public let images: [PageImage]

    public init(
        inkDrawing: PKDrawing,
        highlighterDrawing: PKDrawing,
        texts: [TextItem] = [],
        images: [PageImage] = []
    ) {
        self.inkDrawing = inkDrawing
        self.highlighterDrawing = highlighterDrawing
        self.texts = texts
        self.images = images
    }
}

@MainActor
public final class PagedPageHistory {
    private var undoStack: [PagedUndoSnapshot] = []
    private var redoStack: [PagedUndoSnapshot] = []
    public var lastSnapshot: PagedUndoSnapshot?

    public let maxHistoryDepth: Int = 100

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var onChange: (() -> Void)?

    public init() {}

    public func setInitialSnapshot(
        ink: PKDrawing,
        highlighter: PKDrawing,
        texts: [TextItem] = [],
        images: [PageImage] = []
    ) {
        lastSnapshot = PagedUndoSnapshot(
            inkDrawing: ink,
            highlighterDrawing: highlighter,
            texts: texts,
            images: images
        )
        undoStack.removeAll()
        redoStack.removeAll()
        onChange?()
    }

    public func recordChange(
        ink: PKDrawing,
        highlighter: PKDrawing,
        texts: [TextItem],
        images: [PageImage]
    ) -> Bool {
        let current = PagedUndoSnapshot(
            inkDrawing: ink,
            highlighterDrawing: highlighter,
            texts: texts,
            images: images
        )
        if let prev = lastSnapshot, Self.sameContent(prev, current) {
            return false
        }
        if let prev = lastSnapshot {
            undoStack.append(prev)
            if undoStack.count > maxHistoryDepth {
                undoStack.removeFirst()
            }
        }
        lastSnapshot = current
        redoStack.removeAll()
        onChange?()
        return true
    }

    public func undo(
        currentInk: PKDrawing,
        currentHighlighter: PKDrawing,
        currentTexts: [TextItem],
        currentImages: [PageImage]
    ) -> PagedUndoSnapshot? {
        guard let target = undoStack.popLast() else { return nil }
        redoStack.append(PagedUndoSnapshot(
            inkDrawing: currentInk,
            highlighterDrawing: currentHighlighter,
            texts: currentTexts,
            images: currentImages
        ))
        if redoStack.count > maxHistoryDepth {
            redoStack.removeFirst()
        }
        lastSnapshot = target
        onChange?()
        return target
    }

    public func redo(
        currentInk: PKDrawing,
        currentHighlighter: PKDrawing,
        currentTexts: [TextItem],
        currentImages: [PageImage]
    ) -> PagedUndoSnapshot? {
        guard let target = redoStack.popLast() else { return nil }
        undoStack.append(PagedUndoSnapshot(
            inkDrawing: currentInk,
            highlighterDrawing: currentHighlighter,
            texts: currentTexts,
            images: currentImages
        ))
        if undoStack.count > maxHistoryDepth {
            undoStack.removeFirst()
        }
        lastSnapshot = target
        onChange?()
        return target
    }

    public func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
        lastSnapshot = nil
        onChange?()
    }

    private static func sameContent(_ a: PagedUndoSnapshot, _ b: PagedUndoSnapshot) -> Bool {
        sameDrawing(a.inkDrawing, b.inkDrawing) &&
        sameDrawing(a.highlighterDrawing, b.highlighterDrawing) &&
        a.texts == b.texts &&
        a.images == b.images
    }

    private static func sameDrawing(_ a: PKDrawing, _ b: PKDrawing) -> Bool {
        a.strokes.count == b.strokes.count && a.bounds == b.bounds
    }
}
#endif
