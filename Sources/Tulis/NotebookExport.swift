#if canImport(UIKit)
import CoreGraphics
import Foundation
import TulisCore
import UIKit

public enum NotebookExportError: Error, Equatable, Sendable {
    case invalidPage(Int)
    case emptyInfiniteNotebook
    case imageTooLarge
}

/// Renders notebook pages to the same paper and coordinate system used by the editor.
/// PDF output contains one page for every selected paged notebook page. PNG output is
/// one image, selected by `page` for paged notebooks.
@MainActor
public enum NotebookExport {
    private static let pdfPointsPerUnit: CGFloat = 0.595
    private static let pdfMaxPoints: CGFloat = 14_400
    private static let pngMaxPixels: CGFloat = 16_000_000
    private static let pngMaxSide: CGFloat = 8_192
    private static let infiniteMargin: CGFloat = 40

    public static func render(
        _ meta: NotebookMeta,
        repository: NotebookRepository,
        pdf: Bool,
        page: Int? = nil
    ) throws -> Data {
        let pages = try loadPages(meta: meta, repository: repository, page: page)
        if meta.mode == .infinite {
            guard let content = pages.first?.content, infiniteBounds(content) != nil else {
                throw NotebookExportError.emptyInfiniteNotebook
            }
            return pdf
                ? renderPDF(meta: meta, pages: pages)
                : try renderPNG(meta: meta, page: pages[0])
        }
        return pdf
            ? renderPDF(meta: meta, pages: pages)
            : try renderPNG(meta: meta, page: pages[0])
    }

    private struct LoadedPage {
        let directory: URL
        let index: Int
        let content: PageContent
    }

    private static func loadPages(
        meta: NotebookMeta,
        repository: NotebookRepository,
        page: Int?
    ) throws -> [LoadedPage] {
        if meta.mode == .infinite {
            if let page, page != 0 { throw NotebookExportError.invalidPage(page) }
            let content = try loadPage(repository: repository, notebookId: meta.id, index: 0)
            return [LoadedPage(directory: repository.notebookDir(id: meta.id), index: 0, content: content)]
        }

        let count = max(meta.pageCount, 1)
        let indices: [Int]
        if let page {
            guard page >= 0, page < count else { throw NotebookExportError.invalidPage(page) }
            indices = [page]
        } else {
            indices = Array(0..<count)
        }
        return try indices.map { index in
            LoadedPage(
                directory: repository.notebookDir(id: meta.id),
                index: index,
                content: try loadPage(repository: repository, notebookId: meta.id, index: index)
            )
        }
    }

    private static func loadPage(
        repository: NotebookRepository,
        notebookId: String,
        index: Int
    ) throws -> PageContent {
        guard let data = try repository.loadPageData(id: notebookId, index: index) else {
            return PageContent()
        }
        return try PageCodec.decode(data)
    }

    private static func renderPDF(meta: NotebookMeta, pages: [LoadedPage]) -> Data {
        let pageSpecs = pages.map { pageSpec(meta: meta, page: $0.content) }
        let maxWidth = pageSpecs.map(\.size.width).max() ?? 1
        let maxHeight = pageSpecs.map(\.size.height).max() ?? 1
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: meta.title,
            kCGPDFContextCreator as String: "Tulis"
        ]
        let renderer = UIGraphicsPDFRenderer(
            bounds: CGRect(x: 0, y: 0, width: maxWidth, height: maxHeight),
            format: format
        )
        return renderer.pdfData { pdfContext in
            for (loaded, spec) in zip(pages, pageSpecs) {
                pdfContext.beginPage(withBounds: CGRect(origin: .zero, size: spec.size), pageInfo: [:])
                draw(
                    loaded.content, directory: loaded.directory,
                    world: spec.world,
                    scale: spec.scale,
                    meta: meta,
                    context: pdfContext.cgContext,
                    infinite: meta.mode == .infinite
                )
            }
        }
    }

    private static func renderPNG(meta: NotebookMeta, page: LoadedPage) throws -> Data {
        let spec = pageSpec(meta: meta, page: page.content)
        var scale = min(CGFloat(2), pngMaxSide / max(spec.world.width, spec.world.height))
        scale = min(scale, sqrt(pngMaxPixels / max(spec.world.width * spec.world.height, 1)))
        guard scale.isFinite, scale > 0 else { throw NotebookExportError.imageTooLarge }

        let size = CGSize(width: max(1, ceil(spec.world.width * scale)), height: max(1, ceil(spec.world.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            draw(
                page.content, directory: page.directory,
                world: spec.world,
                scale: scale,
                meta: meta,
                context: rendererContext.cgContext,
                infinite: meta.mode == .infinite
            )
        }
        guard let data = image.pngData() else { throw NotebookExportError.imageTooLarge }
        return data
    }

    private struct PageSpec {
        let world: CGRect
        let scale: CGFloat

        var size: CGSize {
            CGSize(width: max(1, ceil(world.width * scale)), height: max(1, ceil(world.height * scale)))
        }
    }

    static func preview(_ meta: NotebookMeta, content: PageContent, directory: URL) -> (image: UIImage, world: CGRect) {
        var world = pageSpec(meta: meta, page: content).world
        if world.isEmpty { world = CGRect(x: -400, y: -400, width: 800, height: 800) }
        let side = max(world.width, world.height)
        world = CGRect(x: world.midX - side / 2, y: world.midY - side / 2, width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320), format: format).image { renderer in
            draw(content, directory: directory, world: world, scale: 320 / side, meta: meta,
                 context: renderer.cgContext, infinite: meta.mode == .infinite)
        }
        return (image, world)
    }

    private static func pageSpec(meta: NotebookMeta, page: PageContent) -> PageSpec {
        if meta.mode == .paged {
            let world = CGRect(
                x: 0,
                y: 0,
                width: CGFloat(meta.orientation.pageW),
                height: CGFloat(meta.orientation.pageH)
            )
            return PageSpec(world: world, scale: pdfPointsPerUnit)
        }

        let bounds = infiniteBounds(page) ?? .zero
        let maxSide = max(bounds.width, bounds.height)
        let scale = min(pdfPointsPerUnit, pdfMaxPoints / max(maxSide, 1))
        return PageSpec(world: bounds, scale: scale)
    }

    private static func infiniteBounds(_ page: PageContent) -> CGRect? {
        var bounds: CGRect?
        for stroke in page.strokes {
            guard let strokeBounds = stroke.worldBounds else { continue }
            bounds = union(bounds, CGRect(
                x: CGFloat(strokeBounds.left),
                y: CGFloat(strokeBounds.top),
                width: CGFloat(strokeBounds.right - strokeBounds.left),
                height: CGFloat(strokeBounds.bottom - strokeBounds.top)
            ))
        }
        for text in page.texts {
            let b = text.worldBounds
            bounds = union(bounds, CGRect(
                x: CGFloat(b.left),
                y: CGFloat(b.top),
                width: CGFloat(max(0, b.right - b.left)),
                height: CGFloat(max(0, b.bottom - b.top))
            ))
        }
        for image in page.images {
            let box = CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                             width: CGFloat(image.width), height: CGFloat(image.height))
            let rotation = CGAffineTransform(rotationAngle: CGFloat(image.rotationDeg) * .pi / 180)
            bounds = union(bounds, box.applying(rotation).offsetBy(dx: CGFloat(image.cx), dy: CGFloat(image.cy)))
        }
        guard let bounds else { return nil }
        return bounds.insetBy(dx: -infiniteMargin, dy: -infiniteMargin)
    }

    private static func union(_ lhs: CGRect?, _ rhs: CGRect) -> CGRect {
        guard let lhs else { return rhs }
        return lhs.union(rhs)
    }

    private static func draw(
        _ page: PageContent, directory: URL,
        world: CGRect,
        scale: CGFloat,
        meta: NotebookMeta,
        context: CGContext,
        infinite: Bool
    ) {
        let outputSize = CGSize(width: world.width * scale, height: world.height * scale)
        context.saveGState()
        context.setFillColor(color(argb: Int32(truncatingIfNeeded: TulisPalette.sheet)).cgColor)
        context.fill(CGRect(origin: .zero, size: outputSize))
        context.translateBy(x: -world.minX * scale, y: -world.minY * scale)
        context.scaleBy(x: scale, y: scale)
        context.saveGState()
        context.addRect(world)
        context.clip()
        drawPattern(
            context: context,
            bounds: world,
            style: meta.paperStyle,
            spacing: CGFloat(meta.paperSpacing),
            infinite: infinite
        )
        context.restoreGState()

        drawImages(page.images, directory: directory, context: context)
        for stroke in StrokeMath.sortedInDrawOrder(page.strokes) {
            draw(stroke: stroke, context: context)
        }
        for text in page.texts {
            draw(text: text, context: context)
        }
        context.restoreGState()
    }

    private static func drawPattern(
        context: CGContext,
        bounds: CGRect,
        style: PaperStyle,
        spacing: CGFloat,
        infinite: Bool
    ) {
        guard style != .plain else { return }
        var step = max(spacing, 1, bounds.minX.ulp * 2, bounds.minY.ulp * 2)
        while ((bounds.width / step + 1) * (bounds.height / step + 1)) > 160_000 {
            step *= 2
        }
        let offsetX = infinite ? 10 : spacing
        let offsetY = infinite ? 14 : spacing
        let startX = floor((bounds.minX - offsetX) / step) * step + offsetX
        let startY = floor((bounds.minY - offsetY) / step) * step + offsetY

        switch style {
        case .dots:
            context.setFillColor(color(argb: 0x2E2B2724).cgColor)
            var y = startY
            while y <= bounds.maxY {
                var x = startX
                while x <= bounds.maxX {
                    if x >= bounds.minX, y >= bounds.minY {
                        context.fillEllipse(in: CGRect(x: x - 1.6, y: y - 1.6, width: 3.2, height: 3.2))
                    }
                    x += step
                }
                y += step
            }
        case .grid, .lines:
            context.setStrokeColor(color(argb: 0x262B2724).cgColor)
            context.setLineWidth(1.5)
            var y = startY
            while y <= bounds.maxY {
                if y >= bounds.minY {
                    context.move(to: CGPoint(x: bounds.minX, y: y))
                    context.addLine(to: CGPoint(x: bounds.maxX, y: y))
                    context.strokePath()
                }
                y += step
            }
            if style == .grid {
                var x = startX
                while x <= bounds.maxX {
                    if x >= bounds.minX {
                        context.move(to: CGPoint(x: x, y: bounds.minY))
                        context.addLine(to: CGPoint(x: x, y: bounds.maxY))
                        context.strokePath()
                    }
                    x += step
                }
            }
        case .plain:
            break
        }
    }

    static func draw(stroke: Stroke, context: CGContext) {
        guard !stroke.points.isEmpty else { return }
        context.saveGState()
        context.concatenate(CGAffineTransform(
            a: CGFloat(stroke.strokeToWorld.a),
            b: CGFloat(stroke.strokeToWorld.b),
            c: CGFloat(stroke.strokeToWorld.c),
            d: CGFloat(stroke.strokeToWorld.d),
            tx: CGFloat(stroke.strokeToWorld.tx),
            ty: CGFloat(stroke.strokeToWorld.ty)
        ))
        let rgba = StrokeMath.rgbaComponents(fromArgb: stroke.colorArgb)
        var alpha = rgba.a
        if stroke.brushKind == .highlighter, alpha >= 0.99 || alpha <= 0.01 {
            alpha = 102.0 / 255.0
        }
        context.setStrokeColor(UIColor(red: CGFloat(rgba.r), green: CGFloat(rgba.g), blue: CGFloat(rgba.b), alpha: CGFloat(alpha)).cgColor)
        context.setFillColor(UIColor(red: CGFloat(rgba.r), green: CGFloat(rgba.g), blue: CGFloat(rgba.b), alpha: CGFloat(alpha)).cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let points = stroke.points
        if points.count == 1 {
            let point = points[0]
            let p = point
            let width = width(of: stroke, pressure: point.pressure)
            context.fillEllipse(in: CGRect(x: CGFloat(p.x) - CGFloat(width) / 2, y: CGFloat(p.y) - CGFloat(width) / 2, width: CGFloat(width), height: CGFloat(width)))
        } else if stroke.brushKind != .pen {
            context.setLineWidth(CGFloat(stroke.sizePx))
            context.addLines(between: points.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
            context.strokePath()
        } else {
            for pair in zip(points, points.dropFirst()) {
                let (p0, p1) = pair
                context.setLineWidth(CGFloat(width(of: stroke, pressure: (p0.pressure + p1.pressure) / 2)))
                context.move(to: CGPoint(x: CGFloat(p0.x), y: CGFloat(p0.y)))
                context.addLine(to: CGPoint(x: CGFloat(p1.x), y: CGFloat(p1.y)))
                context.strokePath()
            }
        }
        context.restoreGState()
    }

    private static func width(of stroke: Stroke, pressure: Float) -> Float {
        stroke.brushKind == .pen
            ? stroke.sizePx * StrokeMath.penWidthFactor(pressure: pressure)
            : stroke.sizePx
    }

    private static let cache = NSCache<NSString, UIImage>()

    static func drawImages(_ items: [PageImage], directory: URL, context: CGContext) {
        cache.totalCostLimit = 32 * 1024 * 1024
        for item in items {
            let path = directory.appendingPathComponent(item.name).path
            let key = path as NSString
            guard let image = cache.object(forKey: key) ?? UIImage(contentsOfFile: path) else { continue }
            if let bitmap = image.cgImage {
                cache.setObject(image, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
            }
            context.saveGState()
            context.translateBy(x: CGFloat(item.cx), y: CGFloat(item.cy))
            context.rotate(by: CGFloat(item.rotationDeg) * .pi / 180)
            image.draw(in: CGRect(x: -CGFloat(item.width) / 2, y: -CGFloat(item.height) / 2,
                                  width: CGFloat(item.width), height: CGFloat(item.height)))
            context.restoreGState()
        }
    }

    static func draw(text: TextItem, context: CGContext) {
        let font = UIFont.systemFont(ofSize: CGFloat(max(text.sizeWorld, 1)))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color(argb: text.colorArgb)
        ]
        let rect = CGRect(
            x: CGFloat(text.x),
            y: CGFloat(text.y),
            width: CGFloat(max(text.widthWorld, 1)),
            height: CGFloat(max(text.heightWorld, text.sizeWorld))
        )
        (text.text as NSString).draw(in: rect, withAttributes: attributes)
    }

    private static func color(argb: Int32) -> UIColor {
        let rgba = StrokeMath.rgbaComponents(fromArgb: argb)
        return UIColor(red: CGFloat(rgba.r), green: CGFloat(rgba.g), blue: CGFloat(rgba.b), alpha: CGFloat(rgba.a))
    }
}
#endif
