import Foundation
import ImageIO
import UIKit

enum DetectedImageFormat {
    case jpeg
    case png
    case webp
    case heic
    case unknown
}

struct ImageBounds {
    let width: Int
    let height: Int
    let format: DetectedImageFormat
}

struct PreparedImageResult {
    let jpegPath: String
    let width: Int
    let height: Int
    let sizeBytes: Int64
}

enum ImageProcessor {
    private static let thumbnailMaxEdge: Int = 320

    static func detectFormat(at url: URL) -> DetectedImageFormat {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .unknown
        }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 16)
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return .unknown }

        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return .jpeg
        }
        if bytes.count >= 8 &&
            bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return .png
        }
        if bytes.count >= 12 &&
            bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
            bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return .webp
        }
        if bytes.count >= 12 &&
            bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(brand) {
                return .heic
            }
        }
        return .unknown
    }

    static func inspectBounds(at url: URL) -> ImageBounds? {
        let format = detectFormat(at: url)
        guard format != .unknown else { return nil }

        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int,
              pixelWidth > 0, pixelHeight > 0 else {
            return nil
        }

        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let swapped = orientation >= 5 && orientation <= 8
        return ImageBounds(
            width: swapped ? pixelHeight : pixelWidth,
            height: swapped ? pixelWidth : pixelHeight,
            format: format
        )
    }

    static func createThumbnail(rawURL: URL, thumbURL: URL) -> Bool {
        guard let cgImage = decodeDownsampled(url: rawURL, maxLongestEdge: thumbnailMaxEdge) else {
            return false
        }
        guard let data = renderJpeg(cgImage: cgImage, quality: 75, grayscale: false) else {
            return false
        }
        do {
            try data.write(to: thumbURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func prepareForPdf(
        rawURL: URL,
        outURL: URL,
        maxLongestEdgePx: Int?,
        quality: Int,
        grayscale: Bool,
        rotationQuarterTurns: Int
    ) throws -> PreparedImageResult {
        guard let decoded = decodeDownsampled(url: rawURL, maxLongestEdge: maxLongestEdgePx) else {
            throw NSError(domain: "pagebind", code: 1)
        }

        let rotated = rotateCGImage(decoded, quarterTurns: rotationQuarterTurns) ?? decoded
        guard let jpegData = renderJpeg(
            cgImage: rotated,
            quality: max(1, min(100, quality)),
            grayscale: grayscale
        ) else {
            throw NSError(domain: "pagebind", code: 2)
        }

        try jpegData.write(to: outURL, options: .atomic)
        return PreparedImageResult(
            jpegPath: outURL.path,
            width: rotated.width,
            height: rotated.height,
            sizeBytes: Int64(jpegData.count)
        )
    }

    private static func decodeDownsampled(url: URL, maxLongestEdge: Int?) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }

        if let maxEdge = maxLongestEdge,
           let bounds = inspectBounds(at: url),
           max(bounds.width, bounds.height) > maxEdge {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxEdge
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
        }

        // Decode full resolution with orientation applied, never upscaling.
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    private static func rotateCGImage(_ image: CGImage, quarterTurns: Int) -> CGImage? {
        let normalized = ((quarterTurns % 4) + 4) % 4
        if normalized == 0 { return image }

        let swap = normalized % 2 == 1
        let targetW = swap ? image.height : image.width
        let targetH = swap ? image.width : image.height

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))

        ctx.translateBy(x: CGFloat(targetW) / 2.0, y: CGFloat(targetH) / 2.0)
        // CoreGraphics Y-axis points up, so clockwise rotation is negative radians.
        ctx.rotate(by: -CGFloat(normalized) * (.pi / 2.0))
        ctx.draw(
            image,
            in: CGRect(
                x: -CGFloat(image.width) / 2.0,
                y: -CGFloat(image.height) / 2.0,
                width: CGFloat(image.width),
                height: CGFloat(image.height)
            )
        )
        return ctx.makeImage()
    }

    private static func renderJpeg(cgImage: CGImage, quality: Int, grayscale: Bool) -> Data? {
        let width = cgImage.width
        let height = cgImage.height
        let colorSpace = grayscale ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = grayscale
            ? CGImageAlphaInfo.none.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let flattened = ctx.makeImage() else { return nil }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            "public.jpeg" as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: CGFloat(quality) / 100.0
        ]
        CGImageDestinationAddImage(dest, flattened, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }
}
