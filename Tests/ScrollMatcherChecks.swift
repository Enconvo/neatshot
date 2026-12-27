import Cocoa

/// Known scrolling distances over text pages exercise the same append call used by the HUD worker.
/// Pixel expectations come from the uncut page, independently of matcher features or thresholds.
func runScrollMatcherChecks() throws {
    func page(width: Int, height: Int, sparseEdge: Bool = false) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 22, weight: .medium), .foregroundColor: NSColor.black]
        for index in 0..<(height / 100) {
            let y = CGFloat(height - index * 100 - 50)
            if sparseEdge {
                (String(format: "%03d", index + 1) as NSString).draw(at: NSPoint(x: 80, y: y), withAttributes: attributes)
                ("Repeated description · token 131" as NSString).draw(at: NSPoint(x: 300, y: y), withAttributes: attributes)
            } else {
                (String(format: "ENShot row %03d · token %d", index + 1, index * index + 131) as NSString)
                    .draw(at: NSPoint(x: 24, y: y), withAttributes: attributes)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }
    func crop(_ image: CGImage, y: Int, height: Int) -> CGImage {
        image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: height))!
    }
    func pixels(_ image: CGImage) -> Data {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }

    let sparse = page(width: 1600, height: 1800, sparseEdge: true)
    let edge = ScrollStitcher(first: crop(sparse, y: 0, height: 600))
    check(try edge.append(crop(sparse, y: 300, height: 600)), "changing row numbers near the selected area's edge are new scrolling content")
    check(try edge.append(crop(sparse, y: 600, height: 600)), "a second sparse text viewport is not mistaken for the page end")
    check(edge.image.height == 1200 && pixels(edge.image) == pixels(crop(sparse, y: 0, height: 1200)),
          "sparse edge text is stitched at its known distance without dropped or duplicated rows")
    let unchanged = crop(sparse, y: 600, height: 600), beforeDuplicate = pixels(edge.image)
    check(try !edge.append(unchanged) && edge.frameCount == 3 && pixels(edge.image) == beforeDuplicate,
          "an actually unchanged sparse viewport remains a duplicate")
    var noisy = [UInt8](pixels(unchanged))
    for offset in stride(from: 0, to: noisy.count, by: 20) {
        for channel in 0..<3 { noisy[offset + channel] = noisy[offset + channel] > 0 ? noisy[offset + channel] - 1 : 0 }
    }
    let noisyImage = CGImage(width: unchanged.width, height: unchanged.height, bitsPerComponent: 8, bitsPerPixel: 32,
                             bytesPerRow: unchanged.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                             provider: CGDataProvider(data: Data(noisy) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    check(try !edge.append(noisyImage) && pixels(edge.image) == beforeDuplicate, "subtle rendering noise does not invent scrolling content")
    do {
        try edge.append(testImage(width: 1600, height: 600))
        check(false, "unrelated noise must not be aligned to sparse text")
    } catch { check(edge.frameCount == 3 && pixels(edge.image) == beforeDuplicate, "unrelated noise leaves sparse captures intact") }

    let article = page(width: 660, height: 2000)
    let manual = ScrollStitcher(first: crop(article, y: 0, height: 620))
    do {
        check(try manual.append(crop(article, y: 590, height: 620), overlap: 30), "a known 30 pixel overlap works across blank article margins")
    } catch { check(false, "a known 30 pixel overlap must not be rejected as overlapping fixed bars: \(error)") }
    check(manual.image.height == 1210 && pixels(manual.image) == pixels(crop(article, y: 0, height: 1210)),
          "manual alignment across blank article margins preserves every expected pixel")
    let repeatFirst = crop(article, y: 0, height: 620), repeated = ScrollStitcher(first: repeatFirst)
    check(try repeated.append(repeatFirst, overlap: 30) && repeated.image.height == 1210,
          "an explicit overlap can force repeated content instead of being ignored as a duplicate")
    let forced = CGContext(data: nil, width: 660, height: 1210, bitsPerComponent: 8, bytesPerRow: 660 * 4,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    forced.draw(repeatFirst, in: CGRect(x: 0, y: 590, width: 660, height: 620))
    forced.draw(crop(repeatFirst, y: 30, height: 590), in: CGRect(x: 0, y: 0, width: 660, height: 590))
    check(pixels(repeated.image) == pixels(forced.makeImage()!), "forced repeated content preserves the exact requested manual seam")

    func chrome(_ body: CGImage) -> CGImage {
        let context = CGContext(data: nil, width: body.width, height: body.height + 80, bitsPerComponent: 8, bytesPerRow: body.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: body.height + 30, width: body.width, height: 50))
        context.setFillColor(CGColor(red: 0.6, green: 0.2, blue: 0.1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: body.width, height: 30))
        context.draw(body, in: CGRect(x: 0, y: 30, width: body.width, height: body.height))
        return context.makeImage()!
    }
    let sticky = ScrollStitcher(first: chrome(crop(article, y: 0, height: 420)))
    check(try sticky.append(chrome(crop(article, y: 220, height: 420)), overlap: 280), "manual alignment still accepts real fixed header and footer bars")
    check(pixels(sticky.image) == pixels(chrome(crop(article, y: 0, height: 640))), "manual alignment keeps real fixed header and footer pixels exactly once")
}
