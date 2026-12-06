// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(Vision)
import CoreGraphics
import Foundation
import ImageIO
import Vision
import CoreML
import ZirbeTrust

public enum QRReader {
    static let scanPixels = 40_000_000
    static let longSide = 1600
    static let pageScale = 2.0
    static let tileHeight = 1600
    static let smallestSide = 21

    struct Found: Equatable {
        let payload: String
        let x: Int
        let y: Int
    }

    public static func links(in data: Data) async -> [String] {
        await Task.detached(priority: .utility) { autoreleasepool { links(reading: data) } }.value
    }

    public static func links(inPage pdf: Data) async -> [String] {
        await links(inPage: pdf, budget: scanPixels)
    }

    static func links(inPage pdf: Data, budget: Int) async -> [String] {
        await Task.detached(priority: .utility) { links(readingPage: pdf, budget: budget) }.value
    }

    public static func codes(in email: WebViewBody) async -> [ImageCodes] {
        var codes: [ImageCodes] = []
        for source in PageImages.sources(in: email.html) {
            guard !Task.isCancelled else { return [] }
            guard let data = PageImages.data(for: source, inlineImages: email.inlineImages),
                  let size = pixelSize(of: data), scannable(width: size.width, height: size.height) else { continue }
            let links = await links(in: data)
            if !links.isEmpty {
                codes.append(ImageCodes(source: source, links: links))
            }
        }
        return codes
    }

    static func scannable(width: Int, height: Int) -> Bool {
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        return min(width, height) >= smallestSide && !overflow && pixels <= scanPixels
    }

    static func ordered(_ found: [Found]) -> [String] {
        found.enumerated()
            .sorted { ($0.element.y, $0.element.x, $0.offset) < ($1.element.y, $1.element.x, $1.offset) }
            .map(\.element.payload)
    }

    static func pixel(_ point: CGPoint, width: Int, height: Int) -> (x: Int, y: Int) {
        (Int((point.x * CGFloat(width)).rounded()), Int(((1 - point.y) * CGFloat(height)).rounded()))
    }

    private static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    private static func links(reading data: Data) -> [String] {
        guard let (width, height) = pixelSize(of: data), scannable(width: width, height: height),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return [] }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), longSide),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let flat = onWhite(width: image.width, height: image.height, { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) })
        else { return [] }
        return qrLinks(ordered(found(in: flat)))
    }

    private static func links(readingPage pdf: Data, budget: Int) -> [String] {
        guard let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider) else { return [] }
        var found: [Found] = []
        var top = 0
        var budget = budget
        for number in 1...max(document.numberOfPages, 1) {
            guard let page = document.page(at: number) else { continue }
            let box = page.getBoxRect(.mediaBox)
            let scale = min(pageScale, Double(longSide) / max(box.width, 1))
            let width = Int((box.width * scale).rounded(.up))
            let height = Int((box.height * scale).rounded(.up))
            var tileTop = 0
            var readTo = 0
            while tileTop < height, budget > 0 {
                let tileHeight = min(tileHeight, height - tileTop)
                budget -= width * (tileTop + tileHeight - readTo)
                readTo = tileTop + tileHeight
                let tile = onWhite(width: width, height: tileHeight) { context in
                    context.translateBy(x: 0, y: CGFloat(tileHeight - height + tileTop))
                    context.scaleBy(x: scale, y: scale)
                    context.translateBy(x: -box.minX, y: -box.minY)
                    context.drawPDFPage(page)
                }
                if let tile {
                    found += self.found(in: tile).map { Found(payload: $0.payload, x: $0.x, y: top + tileTop + $0.y) }
                }
                if tileTop + tileHeight >= height { break }
                tileTop += Self.tileHeight / 2
            }
            top += height
        }
        return qrLinks(ordered(found))
    }

    private static func onWhite(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()
    }

    private static func found(in image: CGImage) -> [Found] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        #if targetEnvironment(simulator)
        request.revision = VNDetectBarcodesRequestRevision2
        for (stage, devices) in (try? request.supportedComputeStageDevices) ?? [:] {
            if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) {
                request.setComputeDevice(cpu, for: stage)
            }
        }
        #endif
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return []
        }
        return (request.results ?? []).compactMap { code in
            guard let payload = code.payloadStringValue else { return nil }
            let corner = pixel(code.topLeft, width: image.width, height: image.height)
            return Found(payload: payload, x: corner.x, y: corner.y)
        }
    }
}
#endif
