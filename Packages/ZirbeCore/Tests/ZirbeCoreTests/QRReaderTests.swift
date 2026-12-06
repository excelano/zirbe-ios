// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(Vision)

import XCTest
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers
@testable import ZirbeCore

final class QRReaderTests: XCTestCase {
    private func demoCode() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "demo-qr", withExtension: "png", subdirectory: "Fixtures/QR"))
        return try Data(contentsOf: url)
    }

    private func code(_ text: String) throws -> CGImage {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        let output = try XCTUnwrap(filter.outputImage)
        return try XCTUnwrap(CIContext().createCGImage(output, from: output.extent))
    }

    private func canvas(width: Int, height: Int, codes: [(text: String, frame: CGRect)]) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        for (text, frame) in codes {
            let flipped = CGRect(x: frame.minX, y: CGFloat(height) - frame.maxY, width: frame.width, height: frame.height)
            context.draw(try code(text), in: flipped)
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func claiming(width: UInt32, height: UInt32) -> Data {
        func chunk(_ kind: String, _ data: [UInt8]) -> [UInt8] {
            var crc: UInt32 = ~0
            for byte in Array(kind.utf8) + data {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
            }
            return withUnsafeBytes(of: UInt32(data.count).bigEndian, Array.init) + Array(kind.utf8) + data
                + withUnsafeBytes(of: (~crc).bigEndian, Array.init)
        }
        let header = withUnsafeBytes(of: width.bigEndian, Array.init) + withUnsafeBytes(of: height.bigEndian, Array.init) + [8, 0, 0, 0, 0]
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IDAT", []) + chunk("IEND", []))
    }

    func testTheDemoCodeReadsAsItsWebAddress() async throws {
        let links = await QRReader.links(in: try demoCode())
        XCTAssertEqual(links, ["https://pay-portal.example/q"])
    }

    func testAnImageWithoutACodeGivesNothing() async throws {
        let blank = try png(canvas(width: 300, height: 300, codes: []))
        let none = await QRReader.links(in: blank)
        XCTAssertEqual(none, [])
        let unreadable = await QRReader.links(in: Data("not an image at all".utf8))
        XCTAssertEqual(unreadable, [])
    }

    func testCodesHoldingAnythingButAWebAddressAreIgnored() async throws {
        for text in ["Hello from the allotment", "tel:+15551234567", "mailto:orders@lindenmoor.example"] {
            let image = try png(canvas(width: 400, height: 400, codes: [(text, CGRect(x: 40, y: 40, width: 320, height: 320))]))
            let links = await QRReader.links(in: image)
            XCTAssertEqual(links, [], text)
        }
    }

    func testEveryWebAddressIsFoundOnceInReadingOrder() async throws {
        let image = try png(canvas(width: 1200, height: 1200, codes: [
            ("https://second.example/b", CGRect(x: 650, y: 60, width: 480, height: 480)),
            ("https://first.example/a", CGRect(x: 60, y: 70, width: 480, height: 480)),
            ("https://third.example/c", CGRect(x: 60, y: 660, width: 480, height: 480)),
            ("https://first.example/a", CGRect(x: 650, y: 660, width: 480, height: 480)),
        ]))
        let links = await QRReader.links(in: image)
        XCTAssertEqual(links, ["https://second.example/b", "https://first.example/a", "https://third.example/c"])
    }

    func testCodesAreOrderedTopToBottomThenLeftToRight() {
        let found = [
            QRReader.Found(payload: "c", x: 10, y: 500),
            QRReader.Found(payload: "b", x: 400, y: 20),
            QRReader.Found(payload: "a", x: 30, y: 20),
            QRReader.Found(payload: "d", x: 30, y: 500),
            QRReader.Found(payload: "e", x: 30, y: 500),
        ]
        XCTAssertEqual(QRReader.ordered(found), ["a", "b", "c", "d", "e"])
    }

    func testVisionsBottomLeftCornerBecomesAPixelFromTheTopLeft() {
        let point = QRReader.pixel(CGPoint(x: 0.25, y: 0.75), width: 400, height: 200)
        XCTAssertEqual(point.x, 100)
        XCTAssertEqual(point.y, 50)
        let corner = QRReader.pixel(CGPoint(x: 0, y: 1), width: 400, height: 200)
        XCTAssertEqual(corner.x, 0)
        XCTAssertEqual(corner.y, 0)
    }

    func testAnImageTooSmallToHoldACodeIsNotRead() {
        XCTAssertFalse(QRReader.scannable(width: 20, height: 300))
        XCTAssertFalse(QRReader.scannable(width: 300, height: 1))
        XCTAssertTrue(QRReader.scannable(width: 21, height: 21))
    }

    private func page(_ images: [Data]) -> WebViewBody {
        WebViewBody(html: images.map { "<img src=\"data:image/png;base64,\($0.base64EncodedString())\">" }.joined())
    }

    func testACodeAfterManyOtherImagesIsStillFound() async throws {
        let decoys = try (0..<25).map { try png(canvas(width: 21 + $0 * 7, height: 60, codes: [])) }
        let pixels = try (0..<50).map { try png(canvas(width: 1 + $0 % 20, height: 1, codes: [])) }
        let code = try demoCode()
        let afterDecoys = await QRReader.codes(in: page(decoys + [code]))
        XCTAssertEqual(afterDecoys.map(\.links), [["https://pay-portal.example/q"]])
        let afterPixels = await QRReader.codes(in: page(pixels + [code]))
        XCTAssertEqual(afterPixels.map(\.links), [["https://pay-portal.example/q"]])
    }

    func testAnImageOfMoreThanFortyMillionPixelsIsNotRead() async {
        XCTAssertTrue(QRReader.scannable(width: 8000, height: 5000))
        XCTAssertFalse(QRReader.scannable(width: 8001, height: 5000))
        XCTAssertFalse(QRReader.scannable(width: Int(UInt32.max), height: Int(UInt32.max)))
        let links = await QRReader.links(in: claiming(width: 10001, height: 10000))
        XCTAssertEqual(links, [])
    }

    @MainActor
    func testALargeImageIsScaledDownAndReadWithoutBlockingTheMainActor() async throws {
        let image = try png(canvas(width: 7000, height: 5000, codes: [
            ("https://big.example/scan", CGRect(x: 2500, y: 1500, width: 2000, height: 2000)),
        ]))
        var links: [String]?
        let started = ContinuousClock.now
        let reading = Task { @MainActor in links = await QRReader.links(in: image) }
        var last = ContinuousClock.now
        var longest = Duration.zero
        while links == nil {
            try await Task.sleep(for: .milliseconds(10))
            let now = ContinuousClock.now
            longest = max(longest, now - last)
            last = now
        }
        await reading.value
        let took = ContinuousClock.now - started
        print("reading a 35 megapixel image took \(took); the main actor's longest wait was \(longest)")
        XCTAssertEqual(links, ["https://big.example/scan"])
        XCTAssertGreaterThan(took, .milliseconds(50), "the read was too quick to show whether it blocks")
        XCTAssertLessThan(longest * 4, took, "the main actor waited through most of the read")
    }

    private func pdfPage(width: Double, height: Double, codes: [(text: String, top: Double, side: Double)]) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(box)
        context.interpolationQuality = .none
        for (text, top, side) in codes {
            context.draw(try code(text), in: CGRect(x: (width - side) / 2, y: height - top - side, width: side, height: side))
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    func testCodesOnALongPageAreFoundInOrderWhereverTheyAre() async throws {
        let page = try pdfPage(width: 400, height: 6000, codes: [
            ("https://bottom.example/b", 5700, 200),
            ("https://top.example/a", 100, 200),
            ("https://middle.example/m", 3280, 120),
        ])
        let links = await QRReader.links(inPage: page)
        XCTAssertEqual(links, ["https://top.example/a", "https://middle.example/m", "https://bottom.example/b"])
    }

    func testThePageBudgetCountsEachRowOnceThoughTilesOverlap() async throws {
        let width = 400.0
        let rows = 8000
        let budget = Int(width * QRReader.pageScale) * rows
        let reach = Double(rows) / QRReader.pageScale
        let page = try pdfPage(width: width, height: reach + 1000, codes: [
            ("https://top.example/a", 100, 200),
            ("https://past-half.example/b", reach * 0.75, 200),
            ("https://last.example/c", reach - 250, 200),
            ("https://beyond.example/d", reach + 300, 200),
        ])
        let links = await QRReader.links(inPage: page, budget: budget)
        XCTAssertEqual(links, ["https://top.example/a", "https://past-half.example/b", "https://last.example/c"])
    }
}

#endif
