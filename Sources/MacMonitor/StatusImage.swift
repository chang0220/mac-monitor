import AppKit

/// 菜单栏上的小图：每项上下两行，上面是很小的英文标签（CPU / MEM），下面是数字，用窄体字。
/// 画成“模板图”，系统会按菜单栏的深浅自动上色。每列宽度固定，数字变化时不会左右晃。
enum StatusImage {
    static let labelFont = NSFont.systemFont(ofSize: 7, weight: .bold, width: .condensed)
    static let valueFont = NSFont.systemFont(ofSize: 12, weight: .medium, width: .compressed)
    static let height: CGFloat = 22
    static let gap: CGFloat = 2

    static func make(_ items: [(label: String, value: String)]) -> NSImage {
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: NSColor.black]
        let valueAttrs: [NSAttributedString.Key: Any] = [.font: valueFont, .foregroundColor: NSColor.black]
        // 列宽按两位数（“99%”）和标签里较宽的定；真到 100% 时那一刻撑宽一点。
        var colW = ("99%" as NSString).size(withAttributes: valueAttrs).width
        for item in items {
            colW = max(colW, (item.label as NSString).size(withAttributes: labelAttrs).width,
                       (item.value as NSString).size(withAttributes: valueAttrs).width)
        }
        colW = ceil(colW)
        let n = CGFloat(items.count)
        let size = NSSize(width: max(1, colW * n + gap * (n - 1)), height: height)
        let img = NSImage(size: size, flipped: false) { _ in
            for (i, item) in items.enumerated() {
                let x = CGFloat(i) * (colW + gap)
                let lw = (item.label as NSString).size(withAttributes: labelAttrs).width
                (item.label as NSString).draw(at: NSPoint(x: x + (colW - lw) / 2, y: 13), withAttributes: labelAttrs)
                let vw = (item.value as NSString).size(withAttributes: valueAttrs).width
                (item.value as NSString).draw(at: NSPoint(x: x + (colW - vw) / 2, y: 0), withAttributes: valueAttrs)
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    /// 自检：把小图放大画到深、浅两条底色上存成 PNG。
    static func writePreview(to path: String) {
        let img = make([("CPU", "19%"), ("MEM", "75%")])
        let scale: CGFloat = 6
        let w = Int((img.size.width + 24) * scale), h = Int(height * 2 * scale)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: scale, y: scale)
        for (row, dark) in [true, false].enumerated() {
            let y = CGFloat(row) * height
            (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(x: 0, y: y, width: img.size.width + 24, height: height).fill()
            let r = NSRect(x: 12, y: y, width: img.size.width, height: height)
            img.draw(in: r)
            // 模板图本身是黑的；深色底上按系统的做法反成白色。
            if dark {
                ctx.setBlendMode(.sourceAtop)
                NSColor.white.setFill()
                ctx.saveGState()
                ctx.clip(to: r, mask: img.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
                r.fill()
                ctx.restoreGState()
                ctx.setBlendMode(.normal)
            }
        }
        NSGraphicsContext.current = nil
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
