import Foundation
import CoreGraphics
import ImageIO

enum Mode: String, CaseIterable { case photo = "Photo", text = "Text" }
struct EncodeError: LocalizedError { let msg: String; var errorDescription: String? { msg } }

/// 1 byte per pixel: 0 black, 255 white.
struct Bitmap { let width: Int, height: Int; var px: [UInt8] }

enum Encoder {
    static let width = 384, rowBytes = 48, maxRows = 20_000

    static func load(_ url: URL) throws -> CGImage {
        if url.pathExtension.lowercased() == "pdf" {
            guard let data = try? Data(contentsOf: url) else { throw EncodeError(msg: "Can't read this PDF") }
            return try pdfPage(try pdfDocument(data), 1).0
        }
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw EncodeError(msg: "Can't read this file") }
        return try load(s)
    }

    static func load(data: Data) throws -> CGImage {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { throw EncodeError(msg: "Can't read this image") }
        return try load(s)
    }

    static func pdfDocument(_ data: Data) throws -> CGPDFDocument {
        guard let p = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(p) else { throw EncodeError(msg: "Can't read this PDF") }
        guard doc.isUnlocked else { throw EncodeError(msg: "This PDF is password-protected") }
        guard doc.numberOfPages > 0 else { throw EncodeError(msg: "This PDF has no pages") }
        return doc
    }

    /// PDF pages are drawn at about this many pixels per mm (254 dpi): sharp even across 4 strips.
    static let pdfPxPerMM = 10.0

    /// Page n (from 1) drawn on white, and its pixels per mm, for True size.
    static func pdfPage(_ doc: CGPDFDocument, _ n: Int) throws -> (CGImage, Double) {
        guard let page = doc.page(at: n) else { throw EncodeError(msg: "Can't read page \(n) of this PDF") }
        var box = page.getBoxRect(.cropBox)
        if page.rotationAngle % 180 != 0 { box = CGRect(x: 0, y: 0, width: box.height, height: box.width) }
        guard box.width > 1, box.height > 1 else { throw EncodeError(msg: "Empty PDF page") }
        let s = min(pdfPxPerMM * 25.4 / 72, 8000 / max(box.width, box.height)) // pixels per point
        let w = max(1, Int(box.width * s)), h = max(1, Int(box.height * s))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw EncodeError(msg: "Can't draw PDF") }
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.scaleBy(x: s, y: s)
        c.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: box.size), rotate: 0, preserveAspectRatio: true))
        c.drawPDFPage(page)
        guard let i = c.makeImage() else { throw EncodeError(msg: "Can't draw PDF") }
        return (i, s * 72 / 25.4)
    }

    /// Pages in a PDF or TIFF, 1 for anything else.
    static func pages(_ url: URL) -> Int {
        switch url.pathExtension.lowercased() {
        case "pdf": return CGPDFDocument(url as CFURL)?.numberOfPages ?? 1
        case "tif", "tiff": return CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 1
        default: return 1
        }
    }

    private static func load(_ s: CGImageSource) throws -> CGImage {
        // Keep the short side near 800 px: plenty for 384 dots, without holding huge photos in memory.
        var limit = 6000
        if let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
           let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, min(w, h) > 0 {
            guard Double(w) * Double(h) <= 100_000_000 else { throw EncodeError(msg: "Image is too large (over 100 megapixels)") }
            let long = max(w, h), short = min(w, h)
            limit = short <= 800 ? min(long, 20_000) : min(20_000, Int(800.0 * Double(long) / Double(short)))
        }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: limit]
        guard let i = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) else { throw EncodeError(msg: "Can't read this file") }
        return i
    }

    /// White space kept around a trimmed image, so nothing sits on the paper's edge.
    static let trimMargin = 6

    /// How far (0...255, any channel) a pixel may differ from the background and still count as empty.
    static let trimTolerance = 28

    /// Crops the empty border. The background is read from the picture's own edge, so off-white paper,
    /// grey backgrounds, JPEG and scanner noise trim too; transparent pixels always count as empty.
    /// If the edge isn't one even colour (a photo), only white and transparent count. Small specks
    /// (fewer than a handful of touching pixels) are ignored. A blank image is returned unchanged.
    static func trimmed(_ img: CGImage) -> CGImage {
        let w = img.width, h = img.height
        guard w > 2, h > 2, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        // Background: the median edge colour, used only if most of the edge is close to it.
        var edge = [Int]()
        for x in 0..<w { edge.append(x); edge.append((h - 1) * w + x) }
        for y in 1..<h - 1 { edge.append(y * w); edge.append(y * w + w - 1) }
        let med = (0..<4).map { k -> Int in let v = edge.map { Int(p[$0 * 4 + k]) }.sorted(); return v[v.count / 2] }
        func near(_ i: Int, _ bg: [Int]) -> Bool { (0..<4).allSatisfy { abs(Int(p[i * 4 + $0]) - bg[$0]) <= trimTolerance } }
        let even = edge.filter { near($0, med) }.count * 10 >= edge.count * 6
        let bg = even ? med : [255, 255, 255, 255]
        var mark = [Bool](repeating: false, count: w * h)
        for i in 0..<w * h where p[i * 4 + 3] > 8 && !near(i, bg) { mark[i] = true }
        // Keep the box around connected marks big enough to be part of the picture; lone specks and noise don't count.
        let speck = max(6, w * h / 200_000)
        var x0 = w, x1 = -1, y0 = h, y1 = -1, stack = [Int]()
        for start in 0..<w * h where mark[start] {
            mark[start] = false; stack.append(start)
            var n = 0, bx0 = w, bx1 = -1, by0 = h, by1 = -1
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                n += 1; bx0 = min(bx0, x); bx1 = max(bx1, x); by0 = min(by0, y); by1 = max(by1, y)
                for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) where mark[yy * w + xx] {
                    mark[yy * w + xx] = false; stack.append(yy * w + xx)
                } }
            }
            if n >= speck { x0 = min(x0, bx0); x1 = max(x1, bx1); y0 = min(y0, by0); y1 = max(y1, by1) }
        }
        guard x1 >= 0 else { return img }
        return img.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)) ?? img
    }

    /// brightness -1...1, 0 = unchanged.
    /// strips > 1 renders that many paper widths side by side, to be cut apart with `split`.
    /// dotsPerPx draws the image at that scale (True size), centred, instead of filling the width.
    static func render(_ source: CGImage, mode: Mode, turns: Int, brightness: Double = 0, trim: Bool = false, strips: Int = 1, dotsPerPx: Double? = nil) throws -> Bitmap {
        let img = trim ? trimmed(source) : source
        let side = turns % 2 == 1
        let iw = CGFloat(side ? img.height : img.width), ih = CGFloat(side ? img.width : img.height)
        let m = trim ? trimMargin : 0
        let w = width * max(1, strips)
        let tw = dotsPerPx.map { min(w - 2 * m, max(1, Int((Double(iw) * $0).rounded()))) } ?? w - 2 * m
        let th = max(1, Int((ih * CGFloat(tw) / iw).rounded())), h = th + 2 * m
        guard h <= maxRows else { throw EncodeError(msg: "Image is too long to print") }
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw EncodeError(msg: "Out of memory") }
        c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.interpolationQuality = .high
        c.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        c.rotate(by: -CGFloat(turns) * .pi / 2)
        let dw = CGFloat(side ? th : tw), dh = CGFloat(side ? tw : th)
        c.draw(img, in: CGRect(x: -dw / 2, y: -dh / 2, width: dw, height: dh))
        let g = c.data!.assumingMemoryBound(to: UInt8.self)
        if brightness != 0 {
            let e = pow(2.0, -brightness * 1.5)
            let lut = (0...255).map { UInt8((255 * pow(Double($0) / 255, e)).rounded()) }
            for i in 0..<w * h { g[i] = lut[Int(g[i])] }
        }
        return toBits(g, w, h, mode)
    }

    static func toBits(_ g: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int, _ mode: Mode) -> Bitmap {
        var out = [UInt8](repeating: 255, count: w * h)
        if mode == .text {
            for i in 0..<w * h { out[i] = g[i] < 128 ? 0 : 255 }
        } else { // Floyd-Steinberg
            var cur = [Float](repeating: 0, count: w + 2), nxt = cur
            for y in 0..<h {
                for x in 0..<w {
                    let v = Float(g[y * w + x]) + cur[x + 1]
                    let n: Float = v < 128 ? 0 : 255
                    out[y * w + x] = UInt8(n)
                    let e = v - n
                    cur[x + 2] += e * 7 / 16; nxt[x] += e * 3 / 16; nxt[x + 1] += e * 5 / 16; nxt[x + 2] += e / 16
                }
                cur = nxt; nxt = [Float](repeating: 0, count: w + 2)
            }
        }
        return Bitmap(width: w, height: h, px: out)
    }

    /// Most strips True size may use; wider than this is refused.
    static let maxStrips = 8

    /// Strips needed to print an image at its real size (dotsPerPx = printer dots per image pixel).
    static func trueStrips(_ source: CGImage, turns: Int, trim: Bool, dotsPerPx: Double) throws -> Int {
        let img = trim ? trimmed(source) : source
        let dots = Double(turns % 2 == 1 ? img.height : img.width) * dotsPerPx + Double(trim ? 2 * trimMargin : 0)
        let n = max(1, Int((dots / Double(width)).rounded(.up)))
        guard n <= maxStrips else { throw EncodeError(msg: "Too wide for True size (it needs \(n) strips). Choose 4 strips instead.") }
        return n
    }

    /// Bitmaps of the same width as one continuous print: blank rows where two of them meet are dropped,
    /// so each page's content runs straight into the next.
    static func stack(_ bs: [Bitmap]) throws -> Bitmap {
        guard let first = bs.first else { throw EncodeError(msg: "Nothing to print") }
        let w = first.width
        func blank(_ b: Bitmap, _ y: Int) -> Bool { !b.px[y * w..<(y + 1) * w].contains(0) }
        var px = [UInt8]()
        for (i, b) in bs.enumerated() {
            var top = 0, bottom = b.height
            if i > 0 { while top < bottom && blank(b, top) { top += 1 } }
            if i < bs.count - 1 { while bottom > top && blank(b, bottom - 1) { bottom -= 1 } }
            px += b.px[top * w..<bottom * w]
            guard px.count / w <= maxRows else { throw EncodeError(msg: "Joined pages are too long to print (over \(maxRows / 8 / 10) cm). Print fewer pages or don't join them.") }
        }
        guard !px.isEmpty else { return first }
        return Bitmap(width: w, height: px.count / w, px: px)
    }

    /// Blank rows above and below each split strip, holding the cut marks and the strip number.
    static let markRows = 24

    /// Cuts a wide bitmap into paper-wide strips, left to right. Joining edges get short cut marks
    /// above and below the image; dots at the top count the strip's place (1 dot = leftmost).
    static func split(_ b: Bitmap) -> [Bitmap] {
        let n = b.width / width
        guard n > 1 else { return [b] }
        let h = b.height + 2 * markRows
        return (0..<n).map { k in
            var px = [UInt8](repeating: 255, count: width * h)
            for y in 0..<b.height { for x in 0..<width { px[(y + markRows) * width + x] = b.px[y * b.width + k * width + x] } }
            func dot(_ x0: Int, _ y0: Int, _ dw: Int, _ dh: Int) { for y in y0..<y0 + dh { for x in x0..<x0 + dw { px[y * width + x] = 0 } } }
            for y0 in [0, h - 16] {
                if k > 0 { dot(0, y0, 2, 16) }
                if k < n - 1 { dot(width - 2, y0, 2, 16) }
            }
            let x0 = width / 2 - ((k + 1) * 14 - 6) / 2
            for i in 0...k { dot(x0 + i * 14, 4, 8, 8) }
            return Bitmap(width: width, height: h, px: px)
        }
    }

    /// Rows per continuous strip (about 12.5 cm).
    static let stripRows = 1000
    static let headerBytes = 24

    /// One Data per strip: reset, raster header with a 16-bit row count, rows. Joins between rasters
    /// were suspected of shifting the print; those tests were later found unreliable (see CHANGELOG).
    static func strips(_ b: Bitmap) -> [Data] {
        stride(from: 0, to: b.height, by: stripRows).map { start in
            let n = min(stripRows, b.height - start)
            var d = Data([0x10, 0xff, 0xfe, 0x01] + [UInt8](repeating: 0, count: 12) + [0x1d, 0x76, 0x30, 0, UInt8(rowBytes), 0, UInt8(n & 255), UInt8(n >> 8)])
            for y in start..<start + n {
                for xb in 0..<rowBytes {
                    var v: UInt8 = 0
                    for k in 0..<8 where b.px[y * b.width + xb * 8 + k] == 0 { v |= 0x80 >> UInt8(k) }
                    d.append(v)
                }
            }
            return d
        }
    }

    /// How a print looks on paper, roughly, fitted to a photo of a calibration strip (Light, Normal, Dark).
    /// Isolated dots print weaker, and heat fills in the gaps between dense dots.
    /// Display only; print data never uses this.
    static let solid: [Float] = [80, 72, 72], alone: [Float] = [0.2, 0.4, 0.6], fill: [Float] = [108, 192, 192]

    static func preview(_ b: Bitmap, strength: Int) -> CGImage? {
        let w = b.width, h = b.height, k = max(0, min(2, strength))
        // Greys by neighbour count, in half steps 0...12 (6 = all eight neighbours black, diagonals count half).
        let ink: Float = solid[k], weak: Float = alone[k], heat: Float = fill[k]
        var black = [UInt8](), white = [UInt8]()
        for i in 0...12 {
            let part: Float = Float(i) / 12
            let cover: Float = weak + (1 - weak) * part
            black.append(UInt8(255 - (255 - ink) * cover))
            let spread: Float = heat * powf(part, 2.5)
            white.append(UInt8(max(ink, 255 - spread)))
        }
        var o = [UInt8](repeating: 255, count: w * h)
        b.px.withUnsafeBufferPointer { px in
            for y in 0..<h { for x in 0..<w {
                var n = 0
                for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) where px[yy * w + xx] == 0 && (xx != x || yy != y) {
                    n += xx == x || yy == y ? 2 : 1
                } }
                o[y * w + x] = px[y * w + x] == 0 ? black[n] : white[n]
            } }
        }
        guard let p = CGDataProvider(data: Data(o) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
