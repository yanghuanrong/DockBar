import AppKit

enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func image(for url: URL, pointSize: CGFloat) -> NSImage? {
        let key = "\(url.absoluteString)#\(Int(pointSize * 100))"
        if let cached = cache[key] { return cached }

        let source: NSImage
        if url.path.hasSuffix(".Trash") || url.lastPathComponent == ".Trash" {
            guard let trash = NSImage(named: NSImage.trashEmptyName) else { return nil }
            source = trash
        } else {
            source = NSWorkspace.shared.icon(forFile: url.resolvingSymlinksInPath().path)
        }

        // 先完整画出，再裁透明留白，最后居中贴回正方形，避免拉伸或缺角。
        let scale: CGFloat = 2
        let pixel = max(1, Int(pointSize * scale))
        guard let drawn = render(source, pixel: pixel) else { return nil }
        let trimmed = trimTransparentPadding(drawn) ?? drawn
        guard let squared = centerInSquare(trimmed, pixel: pixel) else { return nil }

        let image = NSImage(cgImage: squared, size: NSSize(width: pointSize, height: pointSize))
        image.isTemplate = false
        cache[key] = image
        return image
    }

    static func clear() {
        cache.removeAll()
    }

    private static func render(_ image: NSImage, pixel: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixel,
            height: pixel,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.clear(CGRect(x: 0, y: 0, width: pixel, height: pixel))
        ctx.interpolationQuality = .high

        let srcSize = image.size
        guard srcSize.width > 0, srcSize.height > 0 else { return nil }
        let side = CGFloat(pixel)
        // 轻微内边距，避免 Touch Bar 按钮边缘裁切抗锯齿像素
        let inset = side * 0.04
        let box = side - inset * 2
        let scale = min(box / srcSize.width, box / srcSize.height)
        let drawW = srcSize.width * scale
        let drawH = srcSize.height * scale
        let drawRect = CGRect(
            x: (side - drawW) / 2,
            y: (side - drawH) / 2,
            width: drawW,
            height: drawH
        )

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(
            in: drawRect,
            from: NSRect(origin: .zero, size: srcSize),
            operation: .copy,
            fraction: 1.0,
            respectFlipped: false,
            hints: [.interpolation: NSImageInterpolation.high]
        )
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()
    }

    private static func trimTransparentPadding(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let alphaThreshold: UInt8 = 16
        var minX = width, minY = height, maxX = 0, maxY = 0
        var found = false

        for y in 0..<height {
            for x in 0..<width {
                let a = data[(y * width + x) * 4 + 3]
                if a > alphaThreshold {
                    found = true
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        guard found else { return image }

        // 四周再留 1px，避免裁掉抗锯齿边缘
        let pad = 1
        let x = max(0, minX - pad)
        let y = max(0, minY - pad)
        let w = min(width - x, maxX - minX + 1 + pad * 2)
        let h = min(height - y, maxY - minY + 1 + pad * 2)
        return image.cropping(to: CGRect(x: x, y: y, width: w, height: h))
    }

    private static func centerInSquare(_ image: CGImage, pixel: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixel,
            height: pixel,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.clear(CGRect(x: 0, y: 0, width: pixel, height: pixel))
        ctx.interpolationQuality = .high

        let iw = CGFloat(image.width)
        let ih = CGFloat(image.height)
        let side = CGFloat(pixel)
        let fit = min(side / iw, side / ih)
        let dw = iw * fit
        let dh = ih * fit
        ctx.draw(image, in: CGRect(x: (side - dw) / 2, y: (side - dh) / 2, width: dw, height: dh))
        return ctx.makeImage()
    }
}
