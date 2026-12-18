#if canImport(UIKit)
import Foundation
import ImageIO
import TulisCore
import UIKit
import UniformTypeIdentifiers

public struct ObjectEditorImportedImage: Equatable, Sendable {
    public let name: String
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(name: String, pixelWidth: Int, pixelHeight: Int) {
        self.name = name
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public enum ObjectEditorImportError: LocalizedError, Equatable, Sendable {
    case unreadableFile
    case unsupportedImage
    case imageTooLarge

    public var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "File gambar tidak dapat diakses."
        case .unsupportedImage:
            return "Gambar tidak bisa dibaca atau format belum didukung."
        case .imageTooLarge:
            return "Gambar terlalu besar untuk diproses."
        }
    }
}

public enum ObjectEditorImageImporter {
    private static let maxPixels = 100_000_000
    private static let jpegQuality: CGFloat = 0.88

    public static func importFromFileURL(
        _ url: URL,
        into directory: URL,
        repository: NotebookRepository
    ) async throws -> ObjectEditorImportedImage {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let rawData: Data
        do {
            rawData = try await Task.detached(priority: .userInitiated) {
                try readSourceData(from: url)
            }.value
        } catch let error as ObjectEditorImportError {
            throw error
        } catch {
            throw ObjectEditorImportError.unreadableFile
        }

        let fileExtension = url.pathExtension
        return try await Task.detached(priority: .userInitiated) {
            try processAndStore(
                rawData: rawData,
                fileExtension: fileExtension,
                directory: directory,
                repository: repository
            )
        }.value
    }

    private static func readSourceData(from url: URL) throws -> Data {
        var coordinationError: NSError?
        var loadedData: Data?
        var readError: Error?

        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
            do {
                loadedData = try Data(contentsOf: coordinatedURL, options: .mappedIfSafe)
            } catch {
                readError = error
            }
        }

        if let data = loadedData, !data.isEmpty {
            return data
        }
        if coordinationError != nil || readError != nil {
            let fallback = try Data(contentsOf: url)
            guard !fallback.isEmpty else { throw ObjectEditorImportError.unreadableFile }
            return fallback
        }
        throw ObjectEditorImportError.unreadableFile
    }

    public static func processAndStore(
        rawData: Data,
        fileExtension: String? = nil,
        directory: URL,
        repository: NotebookRepository
    ) throws -> ObjectEditorImportedImage {
        guard !rawData.isEmpty else {
            throw ObjectEditorImportError.unreadableFile
        }

        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(rawData as CFData, sourceOptions as CFDictionary) else {
            throw ObjectEditorImportError.unsupportedImage
        }

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let origW = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let origH = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let exifOrientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1

        if origW > 0, origH > 0, origW * origH > maxPixels, max(origW, origH) > ObjectEditorMath.maxImageSidePx * 8 {
            throw ObjectEditorImportError.imageTooLarge
        }

        let cgImage: CGImage
        let needsScale = origW <= 0 || origH <= 0 || max(origW, origH) > ObjectEditorMath.maxImageSidePx
        if needsScale || exifOrientation != 1 {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: ObjectEditorMath.maxImageSidePx,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                throw ObjectEditorImportError.unsupportedImage
            }
            cgImage = thumb
        } else if let direct = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            cgImage = direct
        } else {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: ObjectEditorMath.maxImageSidePx,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                throw ObjectEditorImportError.unsupportedImage
            }
            cgImage = thumb
        }

        let outW = max(cgImage.width, 1)
        let outH = max(cgImage.height, 1)
        let uiImage = UIImage(cgImage: cgImage)

        let alpha = cgImage.alphaInfo
        let hasAlpha = alpha == .first || alpha == .last || alpha == .premultipliedFirst || alpha == .premultipliedLast

        var bestData: Data?
        var bestFormat: ObjectEditorImageFormat?

        func consider(_ data: Data?, _ format: ObjectEditorImageFormat, preferEqual: Bool = false) {
            guard let data, !data.isEmpty else { return }
            if let current = bestData {
                if data.count < current.count || (preferEqual && data.count == current.count) {
                    bestData = data
                    bestFormat = format
                }
            } else {
                bestData = data
                bestFormat = format
            }
        }

        if hasAlpha {
            consider(uiImage.pngData(), .png)
        } else {
            consider(uiImage.jpegData(compressionQuality: jpegQuality), .jpg)
        }

        if !needsScale && exifOrientation == 1 {
            let detected = ObjectEditorImageFormat.detect(data: rawData)
                ?? rawFormat(fromTypeIdentifier: CGImageSourceGetType(source) as String?)
                ?? fileExtension.flatMap { ObjectEditorImageFormat.from(fileExtension: $0) }
            if let detected, UIImage(data: rawData) != nil {
                consider(rawData, detected, preferEqual: true)
            }
        }

        guard let finalData = bestData, let finalFormat = bestFormat else {
            throw ObjectEditorImportError.unsupportedImage
        }

        let name = try ObjectEditorAssetStore.storeAsset(
            data: finalData,
            format: finalFormat,
            in: directory,
            repository: repository
        )
        return ObjectEditorImportedImage(name: name, pixelWidth: outW, pixelHeight: outH)
    }

    private static func rawFormat(fromTypeIdentifier uti: String?) -> ObjectEditorImageFormat? {
        guard let uti else { return nil }
        if uti == UTType.png.identifier { return .png }
        if uti == UTType.jpeg.identifier { return .jpg }
        if uti == UTType.webP.identifier { return .webp }
        return nil
    }
}

final class ObjectEditorImageCache: @unchecked Sendable {
    private let cache = NSCache<NSString, UIImage>()
    let staging = URL.temporaryDirectory.appending(path: UUID().uuidString)

    deinit {
        try? FileManager.default.removeItem(at: staging)
    }

    func commit(_ images: [PageImage], to directory: URL) throws {
        let fm = FileManager.default
        for name in Set(images.map(\.name)) {
            guard ObjectEditorAssetStore.isValidAssetName(name) else {
                throw ObjectEditorAssetError.invalidAssetName(name)
            }
            let file = staging.appendingPathComponent(name)
            let target = directory.appendingPathComponent(name)
            if fm.fileExists(atPath: file.path), !fm.fileExists(atPath: target.path) {
                try fm.moveItem(at: file, to: target)
            }
        }
    }

    init() {
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    func image(named name: String, in directory: URL) -> UIImage? {
        guard ObjectEditorAssetStore.isValidAssetName(name) else { return nil }
        let path = directory.appendingPathComponent(name, isDirectory: false).path
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let staged = staging.appendingPathComponent(name)
        guard let loaded = UIImage(contentsOfFile: path) ?? UIImage(contentsOfFile: staged.path) else { return nil }
        let cost = (loaded.cgImage.map { $0.bytesPerRow * $0.height }) ?? 0
        cache.setObject(loaded, forKey: key, cost: cost)
        return loaded
    }
}
#endif
