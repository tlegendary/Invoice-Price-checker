import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import PDFKit
import Vision

extension UIImage {
    /// Upright copy, no larger than `maxSide` on its long edge. `quarterTurns` rotates it clockwise.
    func prepared(maxSide: CGFloat = 2600, quarterTurns: Int = 0) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return self }
        let scale = min(1, maxSide / longest)
        let base = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let turns = ((quarterTurns % 4) + 4) % 4
        let canvas = turns % 2 == 0 ? base : CGSize(width: base.height, height: base.width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: canvas))
            let cg = context.cgContext
            cg.translateBy(x: canvas.width / 2, y: canvas.height / 2)
            cg.rotate(by: CGFloat(turns) * .pi / 2)
            draw(in: CGRect(x: -base.width / 2, y: -base.height / 2, width: base.width, height: base.height))
        }
    }

    /// A photo of a page taken at an angle (held in the hand, on a counter), flattened: Apple's page detector finds the
    /// page's four corners and the page is straightened to a rectangle, so its rows run level and its columns
    /// straight. Scans from the document camera are already flat and come back as they were.
    func flattened() -> UIImage {
        guard let cg = cgImage, hasBackgroundAround(cg) else { return self }
        let request = VNDetectDocumentSegmentationRequest()
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
        guard (try? handler.perform([request])) != nil, let page = request.results?.first, page.confidence >= 0.5 else { return self }
        let corners = [page.topLeft, page.topRight, page.bottomRight, page.bottomLeft]
        // the page already fills the photo: nothing to straighten
        if corners.allSatisfy({ min($0.x, 1 - $0.x) < 0.03 && min($0.y, 1 - $0.y) < 0.03 }) { return self }
        // a quad that small is more likely the invoice's table than the whole page
        let area = abs((page.topRight.x - page.topLeft.x) * (page.topLeft.y - page.bottomLeft.y))
        guard area >= 0.45 else { return self }
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        func point(_ p: CGPoint) -> CIVector { CIVector(x: p.x * width, y: p.y * height) }   // both measured from the bottom left
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = CIImage(cgImage: cg)
        filter.topLeft = point(page.topLeft).cgPointValue
        filter.topRight = point(page.topRight).cgPointValue
        filter.bottomRight = point(page.bottomRight).cgPointValue
        filter.bottomLeft = point(page.bottomLeft).cgPointValue
        guard let output = filter.outputImage, output.extent.width > 200, output.extent.height > 200,
              let flat = CIContext().createCGImage(output, from: output.extent) else { return self }
        return UIImage(cgImage: flat)
    }

    /// Is there a background around the page (a counter, a hand, a table)? Only then is there a page to find: on a scan
    /// or a page that fills the picture, the page finder picks out the invoice's table instead and would crop the rest.
    /// Looks at the photo shrunk to 16×16: its corners darker than its middle.
    private func hasBackgroundAround(_ cg: CGImage) -> Bool {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        func average(_ xs: Range<Int>, _ ys: Range<Int>) -> Double {
            var total = 0, count = 0
            for y in ys { for x in xs { total += Int(pixels[y * side + x]); count += 1 } }
            return Double(total) / Double(max(1, count)) / 255
        }
        let corners = [average(0..<2, 0..<2), average(14..<16, 0..<2), average(0..<2, 14..<16), average(14..<16, 14..<16)]
        let middle = average(5..<11, 5..<11)
        let darkCorners = corners.filter { $0 < middle - 0.25 }.count
        return middle > 0.55 && darkCorners >= 2
    }

    /// A black-and-white, higher-contrast copy: a different view of the same photo for the double check.
    func highContrast() -> CGImage? {
        guard let input = cgImage else { return nil }
        // coloured ink (red quantities, blue totals) made dark first: the darkest of red, green and blue, so it reads
        // as strongly as black ink instead of fading to grey
        let darkest = CIFilter(name: "CIMinimumComponent", parameters: [kCIInputImageKey: CIImage(cgImage: input)])?.outputImage
        let filter = CIFilter.colorControls()
        filter.inputImage = darkest ?? CIImage(cgImage: input)
        filter.saturation = 0
        filter.contrast = 1.45
        filter.brightness = 0.02
        guard let output = filter.outputImage else { return input }
        return ImageTools.context.createCGImage(output, from: output.extent) ?? input
    }

    func thumbnail(side: CGFloat = 120) -> UIImage {
        prepared(maxSide: side)
    }
}

enum ImageTools {
    static let context = CIContext()

    /// Each page of a PDF as a picture (up to `maxPages`).
    static func pages(ofPDF url: URL, maxPages: Int = 10) -> [UIImage] {
        guard let document = PDFDocument(url: url) else { return [] }
        var images: [UIImage] = []
        for index in 0..<min(document.pageCount, maxPages) {
            guard let page = document.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let longest = max(bounds.width, bounds.height)
            guard longest > 0 else { continue }
            let scale = min(4, 2400 / longest)
            let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            let picture = page.thumbnail(of: size, for: .mediaBox)
            // put it on white: PDF pages can have a clear background
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let flat = UIGraphicsImageRenderer(size: picture.size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: picture.size))
                picture.draw(at: .zero)
            }
            images.append(flat)
        }
        return images
    }
}

/// Why a photo might have been hard to read. Only used to word the "couldn't read" message.
enum PhotoProblem {
    case dark
    case blurry
}

extension ImageTools {
    /// A quick look at a photo: is it too dark, or blurry? Works on a small grey copy, so it is fast.
    static func problem(with image: UIImage) -> PhotoProblem? {
        guard let picture = image.cgImage, picture.width > 0, picture.height > 0 else { return nil }
        let width = 256
        let height = max(16, min(1024, Int(Double(width) * Double(picture.height) / Double(picture.width))))
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let grey = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                       bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            grey.interpolationQuality = .medium
            grey.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let brightness = pixels.reduce(0.0) { $0 + Double($1) } / Double(pixels.count)
        if brightness < 70 { return .dark }
        // sharpness: how sharply each pixel differs from its neighbours (the spread of the Laplacian)
        var sum = 0.0, sumOfSquares = 0.0, count = 0.0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let edge = 4 * Double(pixels[i]) - Double(pixels[i - 1]) - Double(pixels[i + 1])
                    - Double(pixels[i - width]) - Double(pixels[i + width])
                sum += edge
                sumOfSquares += edge * edge
                count += 1
            }
        }
        guard count > 0 else { return nil }
        let spread = sumOfSquares / count - (sum / count) * (sum / count)
        return spread < 60 ? .blurry : nil
    }
}
