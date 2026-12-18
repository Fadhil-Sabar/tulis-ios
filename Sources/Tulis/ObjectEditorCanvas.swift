#if canImport(UIKit)
import SwiftUI
import TulisCore
import UIKit

struct ObjectEditorCanvas: View {
    @Binding var document: ObjectEditorDocument
    let meta: NotebookMeta
    let notebookDir: URL
    let center: CGPoint
    let imageCache: ObjectEditorImageCache
    let strokes: [Stroke]
    let onEditText: (ObjectEditorTextEntry) -> Void

    @State private var vpScale: CGFloat = 1.0
    @State private var vpTx: CGFloat = 0.0
    @State private var vpTy: CGFloat = 0.0
    @State private var hasInitializedViewport = false
    @State private var canvasSize: CGSize = .zero

    @State private var dragMode: DragMode = .none
    @State private var pinchBase: (scale: CGFloat, tx: CGFloat, ty: CGFloat)?
    @State private var activeRotationDegrees: Int?

    private enum DragMode {
        case none
        case pan(startTx: CGFloat, startTy: CGFloat)
        case moveText(id: UUID, startX: Float, startY: Float)
        case resizeTextWidth(id: UUID, startWidth: Float)
        case resizeTextSize(id: UUID, startSize: Float)
        case moveImage(id: UUID, startCx: Float, startCy: Float)
        case resizeImage(id: UUID, startWidth: Float, startHeight: Float, startDist: CGFloat)
        case rotateImage(id: UUID, startRotation: Float, startPointerAngle: CGFloat)
    }

    private let accentBlue = Color(red: 45/255, green: 93/255, blue: 168/255)
    private let deskColor = Color(red: 230/255, green: 221/255, blue: 200/255)
    private let sheetColor = Color(red: 1.0, green: 253/255, blue: 246/255)
    private let handleHitRadius: CGFloat = 26

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                Canvas { context, size in
                    drawCanvas(context: context, size: size)
                }
                .contentShape(Rectangle())
                .gesture(dragGesture)
                .simultaneousGesture(magnifyGesture)
                .simultaneousGesture(
                    SpatialTapGesture(count: 2)
                        .onEnded { value in
                            handleDoubleTap(at: value.location)
                        }
                )
                .simultaneousGesture(
                    SpatialTapGesture(count: 1)
                        .onEnded { value in
                            handleSingleTap(at: value.location)
                        }
                )

                canvasOverlayControls
                    .padding(10)
            }
            .onAppear {
                updateCanvasSize(geo.size)
            }
            .onChange(of: geo.size) { _, newSize in
                updateCanvasSize(newSize)
            }
        }
        .clipped()
    }

    private var canvasOverlayControls: some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 6) {
                if let deg = activeRotationDegrees {
                    Text("\(deg)°")
                        .font(.caption.monospacedDigit().bold())
                        .foregroundStyle(Color(uiColor: TulisPalette.uiCanvas))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(accentBlue, in: Capsule())
                }

                Text("\(Int((vpScale * 100).rounded()))%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color(uiColor: TulisPalette.uiInk))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: TulisPalette.uiCard).opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(Color(uiColor: TulisPalette.uiInk).opacity(0.25), lineWidth: 1))

                Button {
                    centerOnInsertionPoint()
                } label: {
                    Image(systemName: "scope")
                        .font(.caption.bold())
                        .foregroundStyle(Color(uiColor: TulisPalette.uiInk))
                        .frame(width: 30, height: 30)
                        .background(Color(uiColor: TulisPalette.uiCard).opacity(0.92), in: Circle())
                        .overlay(Circle().stroke(Color(uiColor: TulisPalette.uiInk).opacity(0.25), lineWidth: 1))
                }
                .accessibilityLabel("Fokus ke pusat")

                Button {
                    fitCanvasToContent()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.bold())
                        .foregroundStyle(Color(uiColor: TulisPalette.uiInk))
                        .frame(width: 30, height: 30)
                        .background(Color(uiColor: TulisPalette.uiCard).opacity(0.92), in: Circle())
                        .overlay(Circle().stroke(Color(uiColor: TulisPalette.uiInk).opacity(0.25), lineWidth: 1))
                }
                .accessibilityLabel("Sesuaikan tampilan")
            }
        }
    }

    // MARK: - Coordinate Mapping

    private func worldToScreen(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: pt.x * vpScale + vpTx, y: pt.y * vpScale + vpTy)
    }

    private func screenToWorld(_ pt: CGPoint) -> CGPoint {
        let safeScale = max(vpScale, 0.01)
        return CGPoint(x: (pt.x - vpTx) / safeScale, y: (pt.y - vpTy) / safeScale)
    }

    private func updateCanvasSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        canvasSize = size
        if !hasInitializedViewport {
            hasInitializedViewport = true
            fitCanvasToContent()
        }
    }

    func centerOnInsertionPoint() {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        let targetScale: CGFloat = meta.mode == .paged ? min(max(vpScale, 0.4), 1.5) : 0.85
        vpScale = targetScale
        vpTx = canvasSize.width * 0.5 - center.x * targetScale
        vpTy = canvasSize.height * 0.5 - center.y * targetScale
    }

    func fitCanvasToContent() {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        let targetRect: CGRect
        if meta.mode == .paged {
            targetRect = CGRect(
                x: 0,
                y: 0,
                width: CGFloat(meta.orientation.pageW),
                height: CGFloat(meta.orientation.pageH)
            )
        } else if let bounds = document.contentWorldBounds() {
            let contentRect = CGRect(
                x: CGFloat(bounds.left),
                y: CGFloat(bounds.top),
                width: CGFloat(max(bounds.right - bounds.left, 100)),
                height: CGFloat(max(bounds.bottom - bounds.top, 100))
            )
            let centerBox = CGRect(x: center.x - 240, y: center.y - 240, width: 480, height: 480)
            targetRect = contentRect.union(centerBox).insetBy(dx: -40, dy: -40)
        } else {
            targetRect = CGRect(x: center.x - 320, y: center.y - 260, width: 640, height: 520)
        }

        let pad: CGFloat = 24
        let availW = max(canvasSize.width - pad * 2, 40)
        let availH = max(canvasSize.height - pad * 2, 40)
        let rawScale = min(availW / max(targetRect.width, 1), availH / max(targetRect.height, 1))
        let clampedScale = min(max(rawScale, 0.12), 2.0)
        vpScale = clampedScale
        vpTx = canvasSize.width * 0.5 - targetRect.midX * clampedScale
        vpTy = canvasSize.height * 0.5 - targetRect.midY * clampedScale
    }

    func focusOn(selection: ObjectEditorSelection) {
        guard canvasSize.width > 0, canvasSize.height > 0,
              let bounds = document.worldBounds(for: selection) else { return }
        let midX = CGFloat((bounds.left + bounds.right) * 0.5)
        let midY = CGFloat((bounds.top + bounds.bottom) * 0.5)
        vpTx = canvasSize.width * 0.5 - midX * vpScale
        vpTy = canvasSize.height * 0.5 - midY * vpScale
    }

    // MARK: - Drawing

    private func drawCanvas(context: GraphicsContext, size: CGSize) {
        let fullRect = CGRect(origin: .zero, size: size)
        if meta.mode == .paged {
            context.fill(Path(fullRect), with: .color(deskColor))
            let pageRect = CGRect(
                x: vpTx,
                y: vpTy,
                width: CGFloat(meta.orientation.pageW) * vpScale,
                height: CGFloat(meta.orientation.pageH) * vpScale
            )
            context.fill(Path(pageRect), with: .color(sheetColor))
            context.stroke(
                Path(pageRect),
                with: .color(Color(uiColor: TulisPalette.uiInk).opacity(0.28)),
                lineWidth: 1.5
            )
            var clipped = context
            clipped.clip(to: Path(pageRect))
            drawPaperPattern(context: clipped, bounds: pageRect)
        } else {
            context.fill(Path(fullRect), with: .color(Color(uiColor: TulisPalette.uiCanvas)))
            drawPaperPattern(context: context, bounds: fullRect)
        }

        drawInsertionCenterCrosshair(context: context)

        for entry in document.imageEntries {
            drawImageEntry(entry, context: context)
        }
        if !strokes.isEmpty {
            context.withCGContext { cg in
                cg.translateBy(x: vpTx, y: vpTy)
                cg.scaleBy(x: vpScale, y: vpScale)
                if meta.mode == .paged {
                    cg.clip(to: CGRect(x: 0, y: 0, width: CGFloat(meta.orientation.pageW), height: CGFloat(meta.orientation.pageH)))
                }
                for stroke in strokes {
                    NotebookExport.draw(stroke: stroke, context: cg)
                }
            }
        }
        for entry in document.textEntries {
            drawTextEntry(entry, context: context)
        }
        drawSelectionOverlay(context: context)
    }

    private func drawPaperPattern(context: GraphicsContext, bounds: CGRect) {
        guard meta.paperStyle != .plain else { return }
        let stepScreen = CGFloat(max(meta.paperSpacing, 12)) * vpScale
        guard stepScreen >= 4 else { return }

        let originWorldX: Double = meta.mode == .paged ? 0 : 10
        let originWorldY: Double = meta.mode == .paged ? 0 : 14
        let originScreenX = originWorldX * Double(vpScale) + Double(vpTx)
        let originScreenY = originWorldY * Double(vpScale) + Double(vpTy)

        var firstX = originScreenX.truncatingRemainder(dividingBy: Double(stepScreen))
        if firstX < 0 { firstX += Double(stepScreen) }
        var firstY = originScreenY.truncatingRemainder(dividingBy: Double(stepScreen))
        if firstY < 0 { firstY += Double(stepScreen) }

        let offsetX = floor((Double(bounds.minX) - firstX) / Double(stepScreen)) * Double(stepScreen)
        let offsetY = floor((Double(bounds.minY) - firstY) / Double(stepScreen)) * Double(stepScreen)
        let startX = firstX + offsetX
        let startY = firstY + offsetY

        let dotColor = Color(red: 43/255, green: 39/255, blue: 36/255).opacity(0.18)
        let lineColor = Color(red: 43/255, green: 39/255, blue: 36/255).opacity(0.12)

        switch meta.paperStyle {
        case .plain:
            break
        case .dots:
            var path = Path()
            var y = CGFloat(startY)
            while y <= bounds.maxY {
                var x = CGFloat(startX)
                while x <= bounds.maxX {
                    path.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                    x += stepScreen
                }
                y += stepScreen
            }
            context.fill(path, with: .color(dotColor))
        case .grid:
            var path = Path()
            var x = CGFloat(startX)
            while x <= bounds.maxX {
                path.move(to: CGPoint(x: x, y: bounds.minY))
                path.addLine(to: CGPoint(x: x, y: bounds.maxY))
                x += stepScreen
            }
            var y = CGFloat(startY)
            while y <= bounds.maxY {
                path.move(to: CGPoint(x: bounds.minX, y: y))
                path.addLine(to: CGPoint(x: bounds.maxX, y: y))
                y += stepScreen
            }
            context.stroke(path, with: .color(lineColor), lineWidth: 1)
        case .lines:
            var path = Path()
            var y = CGFloat(startY)
            while y <= bounds.maxY {
                path.move(to: CGPoint(x: bounds.minX, y: y))
                path.addLine(to: CGPoint(x: bounds.maxX, y: y))
                y += stepScreen
            }
            context.stroke(path, with: .color(lineColor), lineWidth: 1)
        }
    }

    private func drawInsertionCenterCrosshair(context: GraphicsContext) {
        let pt = worldToScreen(center)
        var path = Path()
        path.move(to: CGPoint(x: pt.x - 10, y: pt.y))
        path.addLine(to: CGPoint(x: pt.x + 10, y: pt.y))
        path.move(to: CGPoint(x: pt.x, y: pt.y - 10))
        path.addLine(to: CGPoint(x: pt.x, y: pt.y + 10))
        context.stroke(
            path,
            with: .color(Color(uiColor: TulisPalette.uiInkSoft).opacity(0.35)),
            style: StrokeStyle(lineWidth: 1.2, dash: [3, 2])
        )
    }

    private func drawImageEntry(_ entry: ObjectEditorImageEntry, context: GraphicsContext) {
        let item = entry.item
        let sc = worldToScreen(CGPoint(x: CGFloat(item.cx), y: CGFloat(item.cy)))
        let sw = CGFloat(item.width) * vpScale
        let sh = CGFloat(item.height) * vpScale
        let localRect = CGRect(x: -sw * 0.5, y: -sh * 0.5, width: sw, height: sh)

        var ctx = context
        ctx.translateBy(x: sc.x, y: sc.y)
        ctx.rotate(by: .degrees(Double(item.rotationDeg)))

        if let uiImage = imageCache.image(named: item.name, in: notebookDir) {
            ctx.draw(Image(uiImage: uiImage), in: localRect)
        } else {
            ctx.fill(Path(localRect), with: .color(Color.gray.opacity(0.22)))
            ctx.stroke(Path(localRect), with: .color(Color.gray.opacity(0.6)), lineWidth: 1.5)
            let symbol = Image(systemName: "photo")
            ctx.draw(symbol, at: .zero)
        }
    }

    private func drawTextEntry(_ entry: ObjectEditorTextEntry, context: GraphicsContext) {
        let item = entry.item
        let topLeft = worldToScreen(CGPoint(x: CGFloat(item.x), y: CGFloat(item.y)))
        let boxWidth = max(CGFloat(item.widthWorld) * vpScale, 1)
        let boxHeight = max(CGFloat(item.heightWorld) * vpScale, CGFloat(item.sizeWorld) * vpScale * 2) + 400
        let drawRect = CGRect(x: topLeft.x, y: topLeft.y, width: boxWidth, height: boxHeight)
        let color = Color(uiColor: StrokeConversion.uiColor(fromArgb: item.colorArgb))
        let fontSize = max(CGFloat(item.sizeWorld) * vpScale, 1)
        let resolved = context.resolve(
            Text(item.text)
                .font(.system(size: fontSize))
                .foregroundStyle(color)
        )
        context.draw(resolved, in: drawRect)
    }

    private func drawSelectionOverlay(context: GraphicsContext) {
        switch document.selection {
        case .image(let id):
            guard let entry = document.imageEntries.first(where: { $0.id == id }) else { return }
            let item = entry.item
            let sc = worldToScreen(CGPoint(x: CGFloat(item.cx), y: CGFloat(item.cy)))
            let sw = CGFloat(item.width) * vpScale
            let sh = CGFloat(item.height) * vpScale
            let localRect = CGRect(x: -sw * 0.5, y: -sh * 0.5, width: sw, height: sh)

            var ctx = context
            ctx.translateBy(x: sc.x, y: sc.y)
            ctx.rotate(by: .degrees(Double(item.rotationDeg)))

            ctx.stroke(
                Path(localRect),
                with: .color(accentBlue),
                style: StrokeStyle(lineWidth: 2, dash: [6, 4])
            )

            // Rotation stem + handle
            let rotY = -sh * 0.5 - 32
            var stem = Path()
            stem.move(to: CGPoint(x: 0, y: -sh * 0.5))
            stem.addLine(to: CGPoint(x: 0, y: rotY))
            ctx.stroke(stem, with: .color(accentBlue), lineWidth: 1.8)
            drawHandle(at: CGPoint(x: 0, y: rotY), radius: 8, fill: accentBlue, stroke: .white, context: ctx)

            // 4 corner resize handles
            for corner in imageLocalCorners(width: sw, height: sh) {
                drawHandle(at: corner, radius: 7, fill: .white, stroke: accentBlue, context: ctx)
            }

        case .text(let id):
            guard let entry = document.textEntries.first(where: { $0.id == id }) else { return }
            let item = entry.item
            let tl = worldToScreen(CGPoint(x: CGFloat(item.x), y: CGFloat(item.y)))
            let sw = CGFloat(item.widthWorld) * vpScale
            let sh = max(CGFloat(item.heightWorld) * vpScale, 20)
            let box = CGRect(x: tl.x, y: tl.y, width: sw, height: sh)

            context.stroke(
                Path(box),
                with: .color(accentBlue),
                style: StrokeStyle(lineWidth: 2, dash: [6, 4])
            )
            // Width handle on right edge
            let widthHandle = CGPoint(x: box.maxX, y: box.midY)
            let pill = CGRect(x: widthHandle.x - 5, y: widthHandle.y - 12, width: 10, height: 24)
            context.fill(Path(roundedRect: pill, cornerRadius: 5), with: .color(.white))
            context.stroke(Path(roundedRect: pill, cornerRadius: 5), with: .color(accentBlue), lineWidth: 2)

            // Font size handle on bottom-right corner
            drawHandle(
                at: CGPoint(x: box.maxX, y: box.maxY),
                radius: 7,
                fill: .white,
                stroke: accentBlue,
                context: context
            )

        case .none:
            break
        }
    }

    private func drawHandle(
        at point: CGPoint,
        radius: CGFloat,
        fill: Color,
        stroke: Color,
        context: GraphicsContext
    ) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(fill))
        context.stroke(Path(ellipseIn: rect), with: .color(stroke), lineWidth: 2)
    }

    // MARK: - Handle Geometry & Hit Testing

    private func imageLocalCorners(width: CGFloat, height: CGFloat) -> [CGPoint] {
        let hw = width * 0.5
        let hh = height * 0.5
        return [
            CGPoint(x: -hw, y: -hh),
            CGPoint(x: hw, y: -hh),
            CGPoint(x: hw, y: hh),
            CGPoint(x: -hw, y: hh)
        ]
    }

    private func imageScreenPoint(local: CGPoint, item: PageImage) -> CGPoint {
        let sc = worldToScreen(CGPoint(x: CGFloat(item.cx), y: CGFloat(item.cy)))
        let rad = Double(item.rotationDeg) * .pi / 180.0
        let c = CGFloat(cos(rad))
        let s = CGFloat(sin(rad))
        return CGPoint(
            x: sc.x + local.x * c - local.y * s,
            y: sc.y + local.x * s + local.y * c
        )
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // MARK: - Gestures

    private func handleSingleTap(at location: CGPoint) {
        let world = screenToWorld(location)
        _ = document.select(atWorldX: Float(world.x), worldY: Float(world.y))
    }

    private func handleDoubleTap(at location: CGPoint) {
        let world = screenToWorld(location)
        if case .text(let id) = document.select(atWorldX: Float(world.x), worldY: Float(world.y)),
           let entry = document.textEntries.first(where: { $0.id == id }) {
            onEditText(entry)
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if case .none = dragMode {
                    dragMode = resolveDragMode(startLocation: value.startLocation)
                }
                applyDrag(value)
            }
            .onEnded { _ in
                dragMode = .none
                activeRotationDegrees = nil
            }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchBase == nil {
                    pinchBase = (vpScale, vpTx, vpTy)
                }
                guard let base = pinchBase, canvasSize.width > 0, canvasSize.height > 0 else { return }
                let anchor = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                let newScale = min(max(base.scale * value.magnification, 0.1), 6.0)
                let worldAnchorX = (anchor.x - base.tx) / base.scale
                let worldAnchorY = (anchor.y - base.ty) / base.scale
                vpScale = newScale
                vpTx = anchor.x - worldAnchorX * newScale
                vpTy = anchor.y - worldAnchorY * newScale
            }
            .onEnded { _ in
                pinchBase = nil
            }
    }

    private func resolveDragMode(startLocation: CGPoint) -> DragMode {
        switch document.selection {
        case .image(let id):
            if let item = document.imageEntries.first(where: { $0.id == id })?.item {
                let sw = CGFloat(item.width) * vpScale
                let sh = CGFloat(item.height) * vpScale
                let rotHandle = imageScreenPoint(local: CGPoint(x: 0, y: -sh * 0.5 - 32), item: item)
                if distance(startLocation, rotHandle) <= handleHitRadius {
                    let sc = worldToScreen(CGPoint(x: CGFloat(item.cx), y: CGFloat(item.cy)))
                    let pointerAngle = atan2(startLocation.y - sc.y, startLocation.x - sc.x) * 180 / .pi
                    return .rotateImage(id: id, startRotation: item.rotationDeg, startPointerAngle: pointerAngle)
                }
                for corner in imageLocalCorners(width: sw, height: sh) {
                    let pt = imageScreenPoint(local: corner, item: item)
                    if distance(startLocation, pt) <= handleHitRadius {
                        let sc = worldToScreen(CGPoint(x: CGFloat(item.cx), y: CGFloat(item.cy)))
                        return .resizeImage(
                            id: id,
                            startWidth: item.width,
                            startHeight: item.height,
                            startDist: max(distance(startLocation, sc), 8)
                        )
                    }
                }
            }

        case .text(let id):
            if let item = document.textEntries.first(where: { $0.id == id })?.item {
                let tl = worldToScreen(CGPoint(x: CGFloat(item.x), y: CGFloat(item.y)))
                let sw = CGFloat(item.widthWorld) * vpScale
                let sh = max(CGFloat(item.heightWorld) * vpScale, 20)
                let sizeHandle = CGPoint(x: tl.x + sw, y: tl.y + sh)
                if distance(startLocation, sizeHandle) <= handleHitRadius {
                    return .resizeTextSize(id: id, startSize: item.sizeWorld)
                }
                let widthHandle = CGPoint(x: tl.x + sw, y: tl.y + sh * 0.5)
                if distance(startLocation, widthHandle) <= handleHitRadius {
                    return .resizeTextWidth(id: id, startWidth: item.widthWorld)
                }
            }

        case .none:
            break
        }

        let worldStart = screenToWorld(startLocation)
        if let hit = document.select(atWorldX: Float(worldStart.x), worldY: Float(worldStart.y)) {
            switch hit {
            case .text(let id):
                if let item = document.textEntries.first(where: { $0.id == id })?.item {
                    return .moveText(id: id, startX: item.x, startY: item.y)
                }
            case .image(let id):
                if let item = document.imageEntries.first(where: { $0.id == id })?.item {
                    return .moveImage(id: id, startCx: item.cx, startCy: item.cy)
                }
            }
        }

        return .pan(startTx: vpTx, startTy: vpTy)
    }

    private func applyDrag(_ value: DragGesture.Value) {
        let safeScale = max(vpScale, 0.01)
        let dxWorld = Float(value.translation.width / safeScale)
        let dyWorld = Float(value.translation.height / safeScale)

        switch dragMode {
        case .none:
            break
        case .pan(let startTx, let startTy):
            vpTx = startTx + value.translation.width
            vpTy = startTy + value.translation.height

        case .moveText(let id, let startX, let startY):
            _ = document.updateText(id: id, x: startX + dxWorld, y: startY + dyWorld)

        case .resizeTextWidth(let id, let startWidth):
            _ = document.resizeText(id: id, widthWorld: startWidth + dxWorld)

        case .resizeTextSize(let id, let startSize):
            let delta = (dxWorld + dyWorld) * 0.15
            _ = document.updateText(id: id, sizeWorld: startSize + delta)

        case .moveImage(let id, let startCx, let startCy):
            _ = try? document.setImagePosition(id: id, cx: startCx + dxWorld, cy: startCy + dyWorld)

        case .resizeImage(let id, let startWidth, let startHeight, let startDist):
            guard let item = document.imageEntries.first(where: { $0.id == id })?.item else { return }
            let sc = worldToScreen(CGPoint(x: CGFloat(item.cx), y: CGFloat(item.cy)))
            let currentDist = distance(value.location, sc)
            let factor = Float(max(currentDist / startDist, 0.08))
            _ = try? document.resizeImage(
                id: id,
                width: startWidth * factor,
                height: startHeight * factor,
                preserveAspect: false
            )

        case .rotateImage(let id, let startRotation, let startPointerAngle):
            guard let item = document.imageEntries.first(where: { $0.id == id })?.item else { return }
            let sc = worldToScreen(CGPoint(x: CGFloat(item.cx), y: CGFloat(item.cy)))
            let currentAngle = atan2(value.location.y - sc.y, value.location.x - sc.x) * 180 / .pi
            let delta = Float(currentAngle - startPointerAngle)
            let raw = startRotation + delta
            let snapped = ObjectEditorMath.snapRightAngle(raw, tolerance: 4.5)
            _ = try? document.rotateImage(id: id, rotationDeg: snapped, snap: false)
            activeRotationDegrees = Int(snapped.rounded())
        }
    }
}
#endif
