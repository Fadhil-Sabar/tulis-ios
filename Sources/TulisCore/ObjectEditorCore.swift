import Foundation

#if canImport(CryptoKit)
import CryptoKit
#endif

public enum ObjectEditorImageFormat: String, CaseIterable, Sendable {
    case png = "png"
    case jpg = "jpg"
    case webp = "webp"

    public static func detect(data: Data) -> ObjectEditorImageFormat? {
        if data.count >= 8 {
            let pngSig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            if data.prefix(8).elementsEqual(pngSig) {
                return .png
            }
        }
        if data.count >= 3 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2]
            if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF {
                return .jpg
            }
        }
        if data.count >= 12 {
            let riff = Data("RIFF".utf8)
            let webp = Data("WEBP".utf8)
            let head = data.subdata(in: data.startIndex..<(data.startIndex + 4))
            let type = data.subdata(in: (data.startIndex + 8)..<(data.startIndex + 12))
            if head == riff && type == webp {
                return .webp
            }
        }
        return nil
    }

    public static func from(fileExtension ext: String) -> ObjectEditorImageFormat? {
        switch ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() {
        case "png":
            return .png
        case "jpg", "jpeg":
            return .jpg
        case "webp":
            return .webp
        default:
            return nil
        }
    }
}

public enum ObjectEditorAssetError: Error, Equatable, Sendable {
    case emptyData
    case unsupportedFormat
    case invalidAssetName(String)
}

public enum ObjectEditorAssetStore {
    public static func sha1Hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #endif
    }

    public static func assetName(for data: Data, format: ObjectEditorImageFormat) -> String {
        "img_\(sha1Hex(data)).\(format.rawValue)"
    }

    public static func isValidAssetName(_ name: String) -> Bool {
        name.utf8.count <= 64
            && name.range(of: #"^img_[0-9a-f]{40}\.(webp|png|jpg)\z"#, options: .regularExpression) != nil
    }

    @discardableResult
    public static func storeAsset(
        data: Data,
        format: ObjectEditorImageFormat,
        in directory: URL,
        repository: NotebookRepository? = nil
    ) throws -> String {
        guard !data.isEmpty else {
            throw ObjectEditorAssetError.emptyData
        }
        let name = assetName(for: data, format: format)
        guard isValidAssetName(name) else {
            throw ObjectEditorAssetError.invalidAssetName(name)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(name, isDirectory: false)
        if !FileManager.default.fileExists(atPath: target.path) {
            if let repository {
                try repository.atomicWrite(to: target, data: data)
            } else {
                try data.write(to: target, options: .atomic)
            }
        }
        return name
    }

    @discardableResult
    public static func storeAssetDetectingFormat(
        data: Data,
        fallbackExtension: String? = nil,
        in directory: URL,
        repository: NotebookRepository? = nil
    ) throws -> String {
        guard !data.isEmpty else {
            throw ObjectEditorAssetError.emptyData
        }
        let format = ObjectEditorImageFormat.detect(data: data)
            ?? fallbackExtension.flatMap { ObjectEditorImageFormat.from(fileExtension: $0) }
        guard let format else {
            throw ObjectEditorAssetError.unsupportedFormat
        }
        return try storeAsset(data: data, format: format, in: directory, repository: repository)
    }
}

public enum ObjectEditorMath {
    public static let maxImageSidePx = 2048
    public static let minImageWorldSide: Float = 24.0
    public static let defaultTextSizeWorld: Float = 28.0
    public static let defaultTextWidthWorld: Float = 400.0
    public static let minTextSizeWorld: Float = 12.0
    public static let maxTextSizeWorld: Float = 120.0
    public static let minTextWidthWorld: Float = 80.0
    public static let maxTextWidthWorld: Float = 2000.0
    public static let defaultInkArgb: Int32 = -13949372 // 0xFF2B2724

    public static func fitWithin(
        pixelWidth: Int,
        pixelHeight: Int,
        maxSidePx: Int = maxImageSidePx
    ) -> (width: Int, height: Int) {
        guard pixelWidth > 0, pixelHeight > 0 else { return (1, 1) }
        let side = max(maxSidePx, 1)
        let longSide = max(pixelWidth, pixelHeight)
        if longSide <= side {
            return (pixelWidth, pixelHeight)
        }
        let scale = Double(side) / Double(longSide)
        let w = min(max(Int((Double(pixelWidth) * scale).rounded()), 1), side)
        let h = min(max(Int((Double(pixelHeight) * scale).rounded()), 1), side)
        return (w, h)
    }

    public static func initialImageWorldSize(
        pixelWidth: Int,
        pixelHeight: Int,
        meta: NotebookMeta,
        viewportWorldSize: (width: Float, height: Float)? = nil
    ) -> (width: Float, height: Float) {
        let safeW = Float(max(pixelWidth, 1))
        let safeH = Float(max(pixelHeight, 1))
        let visW: Float
        let visH: Float
        if let vp = viewportWorldSize, vp.width > 0, vp.height > 0, vp.width.isFinite, vp.height.isFinite {
            visW = vp.width
            visH = vp.height
        } else if meta.mode == .paged {
            visW = meta.orientation.pageW
            visH = meta.orientation.pageH
        } else {
            visW = 800
            visH = 800
        }

        var maxW = max(visW, 1) * 0.6
        var maxH = max(visH, 1) * 0.6
        if meta.mode == .paged {
            maxW = min(maxW, meta.orientation.pageW)
            maxH = min(maxH, meta.orientation.pageH)
        }
        let scale = min(maxW / safeW, maxH / safeH)
        let w = max(safeW * scale, minImageWorldSide)
        let h = max(safeH * scale, minImageWorldSide)
        return (w, h)
    }

    public static func normalizeAngleDegrees(_ deg: Float) -> Float {
        guard deg.isFinite else { return 0 }
        var normalized = deg.truncatingRemainder(dividingBy: 360)
        if normalized <= -180 { normalized += 360 }
        if normalized > 180 { normalized -= 360 }
        return normalized == 0 ? 0 : normalized
    }

    public static func snapRightAngle(_ deg: Float, tolerance: Float = 5.0) -> Float {
        let norm = normalizeAngleDegrees(deg)
        let nearest = (norm / 90).rounded() * 90
        if abs(norm - nearest) <= tolerance {
            return normalizeAngleDegrees(nearest)
        }
        return norm
    }

    public static func rotatePoint(
        x: Float,
        y: Float,
        cx: Float,
        cy: Float,
        deg: Float
    ) -> (x: Float, y: Float) {
        let rad = Double(deg) * .pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        let dx = Double(x - cx)
        let dy = Double(y - cy)
        return (
            x: Float(Double(cx) + dx * c - dy * s),
            y: Float(Double(cy) + dx * s + dy * c)
        )
    }

    public static func rotatedBounds(
        cx: Float,
        cy: Float,
        width: Float,
        height: Float,
        rotationDeg: Float
    ) -> (left: Float, top: Float, right: Float, bottom: Float) {
        let hw = abs(width) * 0.5
        let hh = abs(height) * 0.5
        if rotationDeg == 0 {
            return (cx - hw, cy - hh, cx + hw, cy + hh)
        }
        let rad = Double(rotationDeg) * .pi / 180.0
        let c = Float(abs(cos(rad)))
        let s = Float(abs(sin(rad)))
        let ex = hw * c + hh * s
        let ey = hw * s + hh * c
        return (cx - ex, cy - ey, cx + ex, cy + ey)
    }

    public static func hitTestImage(_ image: PageImage, worldX: Float, worldY: Float) -> Bool {
        guard image.width > 0, image.height > 0 else { return false }
        let dx = worldX - image.cx
        let dy = worldY - image.cy
        let hw = image.width * 0.5
        let hh = image.height * 0.5
        if image.rotationDeg == 0 {
            return abs(dx) <= hw && abs(dy) <= hh
        }
        let rad = Double(image.rotationDeg) * .pi / 180.0
        let c = Float(cos(rad))
        let s = Float(sin(rad))
        let lx = dx * c + dy * s
        let ly = -dx * s + dy * c
        return abs(lx) <= hw && abs(ly) <= hh
    }

    public static func hitTestText(_ item: TextItem, worldX: Float, worldY: Float) -> Bool {
        let b = item.worldBounds
        return worldX >= b.left && worldX <= b.right && worldY >= b.top && worldY <= b.bottom
    }

    public static func clampImage(
        _ image: PageImage,
        mode: NoteMode,
        orientation: PageOrientation
    ) throws -> PageImage {
        let w = max(image.width.isFinite ? image.width : minImageWorldSide, minImageWorldSide)
        let h = max(image.height.isFinite ? image.height : minImageWorldSide, minImageWorldSide)
        let angle = normalizeAngleDegrees(image.rotationDeg)
        var cx = image.cx.isFinite ? image.cx : 0
        var cy = image.cy.isFinite ? image.cy : 0

        if mode == .paged {
            let pageW = orientation.pageW
            let pageH = orientation.pageH
            let bounds = rotatedBounds(cx: 0, cy: 0, width: w, height: h, rotationDeg: angle)
            let ex = bounds.right
            let ey = bounds.bottom
            if 2 * ex <= pageW {
                cx = min(max(cx, ex), pageW - ex)
            } else {
                cx = min(max(cx, 0), pageW)
            }
            if 2 * ey <= pageH {
                cy = min(max(cy, ey), pageH - ey)
            } else {
                cy = min(max(cy, 0), pageH)
            }
        }

        return try PageImage(
            name: image.name,
            cx: cx,
            cy: cy,
            width: w,
            height: h,
            rotationDeg: angle
        )
    }

    public static func clampText(
        _ item: TextItem,
        mode: NoteMode,
        orientation: PageOrientation
    ) -> TextItem {
        let size = min(
            max(item.sizeWorld.isFinite ? item.sizeWorld : defaultTextSizeWorld, minTextSizeWorld),
            maxTextSizeWorld
        )
        let maxW: Float = mode == .paged ? orientation.pageW : maxTextWidthWorld
        let width = min(
            max(item.widthWorld.isFinite ? item.widthWorld : defaultTextWidthWorld, minTextWidthWorld),
            maxW
        )
        var out = TextItem(
            x: item.x.isFinite ? item.x : 0,
            y: item.y.isFinite ? item.y : 0,
            sizeWorld: size,
            colorArgb: item.colorArgb,
            widthWorld: width,
            text: item.text
        )
        if mode == .paged {
            let maxX = max(0, orientation.pageW - out.widthWorld)
            let maxY = max(0, orientation.pageH - out.heightWorld)
            out.x = min(max(out.x, 0), maxX)
            out.y = min(max(out.y, 0), maxY)
        }
        return out
    }
}

public struct ObjectEditorTextEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var item: TextItem

    public init(id: UUID = UUID(), item: TextItem) {
        self.id = id
        self.item = item
    }
}

public struct ObjectEditorImageEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var item: PageImage

    public init(id: UUID = UUID(), item: PageImage) {
        self.id = id
        self.item = item
    }
}

public enum ObjectEditorSelection: Equatable, Sendable {
    case text(UUID)
    case image(UUID)
}

public struct ObjectEditorDocument: Equatable, Sendable {
    public let mode: NoteMode
    public let orientation: PageOrientation
    public private(set) var textEntries: [ObjectEditorTextEntry]
    public private(set) var imageEntries: [ObjectEditorImageEntry]
    public var selection: ObjectEditorSelection?

    public var texts: [TextItem] { textEntries.map(\.item) }
    public var images: [PageImage] { imageEntries.map(\.item) }

    public init(meta: NotebookMeta, texts: [TextItem], images: [PageImage]) {
        self.init(mode: meta.mode, orientation: meta.orientation, texts: texts, images: images)
    }

    public init(
        mode: NoteMode,
        orientation: PageOrientation,
        texts: [TextItem],
        images: [PageImage]
    ) {
        self.mode = mode
        self.orientation = orientation
        self.textEntries = texts.map { ObjectEditorTextEntry(item: $0) }
        self.imageEntries = images.map { ObjectEditorImageEntry(item: $0) }
        self.selection = nil
    }

    public var selectedTextEntry: ObjectEditorTextEntry? {
        guard case .text(let id) = selection else { return nil }
        return textEntries.first { $0.id == id }
    }

    public var selectedImageEntry: ObjectEditorImageEntry? {
        guard case .image(let id) = selection else { return nil }
        return imageEntries.first { $0.id == id }
    }

    // MARK: - Text operations

    @discardableResult
    public mutating func addText(
        _ text: String,
        at center: (x: Float, y: Float),
        sizeWorld: Float = ObjectEditorMath.defaultTextSizeWorld,
        widthWorld: Float = ObjectEditorMath.defaultTextWidthWorld,
        colorArgb: Int32 = ObjectEditorMath.defaultInkArgb
    ) -> UUID? {
        guard !text.isEmpty else { return nil }
        let draft = TextItem(
            x: 0,
            y: 0,
            sizeWorld: sizeWorld,
            colorArgb: colorArgb,
            widthWorld: widthWorld,
            text: text
        )
        let pre = ObjectEditorMath.clampText(draft, mode: mode, orientation: orientation)
        let positioned = TextItem(
            x: center.x - pre.widthWorld * 0.5,
            y: center.y - pre.heightWorld * 0.5,
            sizeWorld: pre.sizeWorld,
            colorArgb: pre.colorArgb,
            widthWorld: pre.widthWorld,
            text: pre.text
        )
        let clamped = ObjectEditorMath.clampText(positioned, mode: mode, orientation: orientation)
        let entry = ObjectEditorTextEntry(item: clamped)
        textEntries.append(entry)
        selection = .text(entry.id)
        return entry.id
    }

    @discardableResult
    public mutating func updateText(
        id: UUID,
        text: String? = nil,
        sizeWorld: Float? = nil,
        widthWorld: Float? = nil,
        colorArgb: Int32? = nil,
        x: Float? = nil,
        y: Float? = nil
    ) -> Bool {
        guard let idx = textEntries.firstIndex(where: { $0.id == id }) else { return false }
        if let text, text.isEmpty {
            textEntries.remove(at: idx)
            if selection == .text(id) { selection = nil }
            return true
        }
        var current = textEntries[idx].item
        if let text { current.text = text }
        if let sizeWorld { current.sizeWorld = sizeWorld }
        if let widthWorld { current.widthWorld = widthWorld }
        if let colorArgb { current.colorArgb = colorArgb }
        if let x { current.x = x }
        if let y { current.y = y }
        textEntries[idx].item = ObjectEditorMath.clampText(current, mode: mode, orientation: orientation)
        return true
    }

    @discardableResult
    public mutating func moveText(id: UUID, dx: Float, dy: Float) -> Bool {
        guard let idx = textEntries.firstIndex(where: { $0.id == id }) else { return false }
        let cur = textEntries[idx].item
        return updateText(id: id, x: cur.x + dx, y: cur.y + dy)
    }

    @discardableResult
    public mutating func resizeText(id: UUID, widthWorld: Float, sizeWorld: Float? = nil) -> Bool {
        updateText(id: id, sizeWorld: sizeWorld, widthWorld: widthWorld)
    }

    @discardableResult
    public mutating func deleteText(id: UUID) -> Bool {
        guard let idx = textEntries.firstIndex(where: { $0.id == id }) else { return false }
        textEntries.remove(at: idx)
        if selection == .text(id) { selection = nil }
        return true
    }

    // MARK: - Image operations

    @discardableResult
    public mutating func addImage(
        name: String,
        pixelWidth: Int,
        pixelHeight: Int,
        at center: (x: Float, y: Float),
        viewportWorldSize: (width: Float, height: Float)? = nil
    ) throws -> UUID {
        let dummyMeta = NotebookMeta(
            id: "_",
            title: "_",
            mode: mode,
            pageCount: 1,
            updatedAt: 0,
            orientation: orientation
        )
        let size = ObjectEditorMath.initialImageWorldSize(
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            meta: dummyMeta,
            viewportWorldSize: viewportWorldSize
        )
        let raw = try PageImage(
            name: name,
            cx: center.x,
            cy: center.y,
            width: size.width,
            height: size.height,
            rotationDeg: 0
        )
        return try addImage(raw)
    }

    @discardableResult
    public mutating func addImage(_ image: PageImage) throws -> UUID {
        let clamped = try ObjectEditorMath.clampImage(image, mode: mode, orientation: orientation)
        let entry = ObjectEditorImageEntry(item: clamped)
        imageEntries.append(entry)
        selection = .image(entry.id)
        return entry.id
    }

    @discardableResult
    public mutating func setImagePosition(id: UUID, cx: Float, cy: Float) throws -> Bool {
        guard let idx = imageEntries.firstIndex(where: { $0.id == id }) else { return false }
        let cur = imageEntries[idx].item
        let updated = try PageImage(
            name: cur.name,
            cx: cx,
            cy: cy,
            width: cur.width,
            height: cur.height,
            rotationDeg: cur.rotationDeg
        )
        imageEntries[idx].item = try ObjectEditorMath.clampImage(updated, mode: mode, orientation: orientation)
        return true
    }

    @discardableResult
    public mutating func moveImage(id: UUID, dx: Float, dy: Float) throws -> Bool {
        guard let idx = imageEntries.firstIndex(where: { $0.id == id }) else { return false }
        let cur = imageEntries[idx].item
        return try setImagePosition(id: id, cx: cur.cx + dx, cy: cur.cy + dy)
    }

    @discardableResult
    public mutating func resizeImage(
        id: UUID,
        width: Float,
        height: Float,
        preserveAspect: Bool = false
    ) throws -> Bool {
        guard let idx = imageEntries.firstIndex(where: { $0.id == id }) else { return false }
        let cur = imageEntries[idx].item
        let minSide = ObjectEditorMath.minImageWorldSide
        var newW = max(width.isFinite ? width : cur.width, minSide)
        var newH = max(height.isFinite ? height : cur.height, minSide)

        if preserveAspect && cur.width > 0 && cur.height > 0 {
            let ratio = cur.width / cur.height
            if abs(newW - cur.width) >= abs(newH - cur.height) {
                newH = max(newW / ratio, minSide)
                newW = newH * ratio
            } else {
                newW = max(newH * ratio, minSide)
                newH = newW / ratio
            }
        }

        if mode == .paged {
            let maxBound = max(orientation.pageW, orientation.pageH) * 2
            newW = min(newW, maxBound)
            newH = min(newH, maxBound)
        }

        let updated = try PageImage(
            name: cur.name,
            cx: cur.cx,
            cy: cur.cy,
            width: newW,
            height: newH,
            rotationDeg: cur.rotationDeg
        )
        imageEntries[idx].item = try ObjectEditorMath.clampImage(updated, mode: mode, orientation: orientation)
        return true
    }

    @discardableResult
    public mutating func scaleImage(id: UUID, factor: Float) throws -> Bool {
        guard let idx = imageEntries.firstIndex(where: { $0.id == id }) else { return false }
        let cur = imageEntries[idx].item
        let safeFactor = factor.isFinite ? max(factor, 0.05) : 1.0
        let minScale = max(
            ObjectEditorMath.minImageWorldSide / max(cur.width, 1),
            ObjectEditorMath.minImageWorldSide / max(cur.height, 1)
        )
        let applied = max(safeFactor, minScale)
        return try resizeImage(id: id, width: cur.width * applied, height: cur.height * applied, preserveAspect: false)
    }

    @discardableResult
    public mutating func rotateImage(id: UUID, rotationDeg: Float, snap: Bool = false) throws -> Bool {
        guard let idx = imageEntries.firstIndex(where: { $0.id == id }) else { return false }
        let cur = imageEntries[idx].item
        let angle = snap
            ? ObjectEditorMath.snapRightAngle(rotationDeg)
            : ObjectEditorMath.normalizeAngleDegrees(rotationDeg)
        let updated = try PageImage(
            name: cur.name,
            cx: cur.cx,
            cy: cur.cy,
            width: cur.width,
            height: cur.height,
            rotationDeg: angle
        )
        imageEntries[idx].item = try ObjectEditorMath.clampImage(updated, mode: mode, orientation: orientation)
        return true
    }

    @discardableResult
    public mutating func rotateImage(id: UUID, deltaDeg: Float, snap: Bool = false) throws -> Bool {
        guard let idx = imageEntries.firstIndex(where: { $0.id == id }) else { return false }
        let cur = imageEntries[idx].item
        return try rotateImage(id: id, rotationDeg: cur.rotationDeg + deltaDeg, snap: snap)
    }

    @discardableResult
    public mutating func deleteImage(id: UUID) -> Bool {
        guard let idx = imageEntries.firstIndex(where: { $0.id == id }) else { return false }
        imageEntries.remove(at: idx)
        if selection == .image(id) { selection = nil }
        return true
    }

    // MARK: - Selection & Layering

    @discardableResult
    public mutating func deleteSelected() -> Bool {
        switch selection {
        case .text(let id):
            return deleteText(id: id)
        case .image(let id):
            return deleteImage(id: id)
        case .none:
            return false
        }
    }

    @discardableResult
    public mutating func bringSelectedForward() -> Bool {
        switch selection {
        case .text(let id):
            guard let idx = textEntries.firstIndex(where: { $0.id == id }), idx + 1 < textEntries.count else {
                return false
            }
            textEntries.swapAt(idx, idx + 1)
            return true
        case .image(let id):
            guard let idx = imageEntries.firstIndex(where: { $0.id == id }), idx + 1 < imageEntries.count else {
                return false
            }
            imageEntries.swapAt(idx, idx + 1)
            return true
        case .none:
            return false
        }
    }

    @discardableResult
    public mutating func sendSelectedBackward() -> Bool {
        switch selection {
        case .text(let id):
            guard let idx = textEntries.firstIndex(where: { $0.id == id }), idx > 0 else {
                return false
            }
            textEntries.swapAt(idx, idx - 1)
            return true
        case .image(let id):
            guard let idx = imageEntries.firstIndex(where: { $0.id == id }), idx > 0 else {
                return false
            }
            imageEntries.swapAt(idx, idx - 1)
            return true
        case .none:
            return false
        }
    }

    public func hitTest(worldX: Float, worldY: Float) -> ObjectEditorSelection? {
        for entry in textEntries.reversed() {
            if ObjectEditorMath.hitTestText(entry.item, worldX: worldX, worldY: worldY) {
                return .text(entry.id)
            }
        }
        for entry in imageEntries.reversed() {
            if ObjectEditorMath.hitTestImage(entry.item, worldX: worldX, worldY: worldY) {
                return .image(entry.id)
            }
        }
        return nil
    }

    @discardableResult
    public mutating func select(atWorldX worldX: Float, worldY: Float) -> ObjectEditorSelection? {
        let hit = hitTest(worldX: worldX, worldY: worldY)
        selection = hit
        return hit
    }

    public func worldBounds(for target: ObjectEditorSelection) -> (left: Float, top: Float, right: Float, bottom: Float)? {
        switch target {
        case .text(let id):
            return textEntries.first(where: { $0.id == id })?.item.worldBounds
        case .image(let id):
            guard let item = imageEntries.first(where: { $0.id == id })?.item else { return nil }
            return ObjectEditorMath.rotatedBounds(
                cx: item.cx,
                cy: item.cy,
                width: item.width,
                height: item.height,
                rotationDeg: item.rotationDeg
            )
        }
    }

    public func contentWorldBounds() -> (left: Float, top: Float, right: Float, bottom: Float)? {
        var box: (left: Float, top: Float, right: Float, bottom: Float)?
        func merge(_ b: (left: Float, top: Float, right: Float, bottom: Float)) {
            if let cur = box {
                box = (
                    min(cur.left, b.left),
                    min(cur.top, b.top),
                    max(cur.right, b.right),
                    max(cur.bottom, b.bottom)
                )
            } else {
                box = b
            }
        }
        for entry in imageEntries {
            merge(ObjectEditorMath.rotatedBounds(
                cx: entry.item.cx,
                cy: entry.item.cy,
                width: entry.item.width,
                height: entry.item.height,
                rotationDeg: entry.item.rotationDeg
            ))
        }
        for entry in textEntries {
            merge(entry.item.worldBounds)
        }
        return box
    }
}
