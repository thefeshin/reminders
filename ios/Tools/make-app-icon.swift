// Generates the 1024x1024 Indigo Focus iOS app icons (default, dark, tinted) with no alpha channel.
// Run: swift ios/Tools/make-app-icon.swift <output-dir>
import AppKit
import CoreGraphics

let canvasSize = 1024
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func cgColor(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [
        CGFloat((hex >> 16) & 0xFF) / 255,
        CGFloat((hex >> 8) & 0xFF) / 255,
        CGFloat(hex & 0xFF) / 255,
        alpha,
    ])!
}

func makeLayer(bits: Int = 16) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: canvasSize, pixelsHigh: canvasSize,
        bitsPerSample: bits, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bitmapFormat: [],
        bytesPerRow: canvasSize * 4 * (bits / 8), bitsPerPixel: 4 * bits
    )!
    return rep.retagging(with: .sRGB) ?? rep
}

func drawInto(_ rep: NSBitmapImageRep, _ body: (CGContext) -> Void) {
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    nsCtx.imageInterpolation = .high
    body(nsCtx.cgContext)
    nsCtx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
}

func inkedBounds(of rep: NSBitmapImageRep) -> CGRect {
    let w = rep.pixelsWide, h = rep.pixelsHigh, ptr = rep.bitmapData!, bpr = rep.bytesPerRow
    var minX = w, minY = h, maxX = -1, maxY = -1
    for y in 0..<h {
        let row = ptr.advanced(by: y * bpr)
        for x in 0..<w where row[x * 4 + 3] > 0 {
            if x < minX { minX = x }; if x > maxX { maxX = x }
            if y < minY { minY = y }; if y > maxY { maxY = y }
        }
    }
    return CGRect(x: minX, y: h - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
}

func measureBell() -> (symbol: NSImage, drawRect: CGRect, inkedRect: CGRect, badgeCenter: CGPoint) {
    let cfg = NSImage.SymbolConfiguration(pointSize: 520, weight: .semibold)
    let symbol = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: nil)!
        .withSymbolConfiguration(cfg)!
    let s = CGFloat(canvasSize)
    let probeRect = CGRect(
        x: (s - symbol.size.width) / 2, y: (s - symbol.size.height) / 2,
        width: symbol.size.width, height: symbol.size.height
    )
    let probe = makeLayer(bits: 8)
    drawInto(probe) { _ in symbol.draw(in: probeRect, from: .zero, operation: .sourceOver, fraction: 1) }
    let measured = inkedBounds(of: probe)
    let targetH = s * 0.52, scale = targetH / measured.height, targetW = measured.width * scale
    let badgeR = s * 0.16 / 2
    let badgeRelX = targetW * 0.43
    let combinedMinX = -targetW / 2
    let combinedMaxX = max(targetW / 2, badgeRelX + badgeR)
    let groupShiftX = -(combinedMinX + combinedMaxX) / 2
    let inked = CGRect(
        x: (s - targetW) / 2 + groupShiftX,
        y: (s - targetH) / 2 - 6,
        width: targetW, height: targetH
    )
    let badgeCenter = CGPoint(
        x: inked.midX + badgeRelX,
        y: inked.maxY - targetH * 0.27
    )
    let drawRect = CGRect(
        x: inked.minX + (probeRect.minX - measured.minX) * scale,
        y: inked.minY + (probeRect.minY - measured.minY) * scale,
        width: probeRect.width * scale, height: probeRect.height * scale
    )
    return (symbol, drawRect, inked, badgeCenter)
}

struct Style {
    let filename: String
    let bgTop, bgBottom, bellTop, bellBottom, badge: UInt32
    let diagonalBg, radialHighlight, dropShadow: Bool
}

func render(_ style: Style, bell: (symbol: NSImage, drawRect: CGRect, inkedRect: CGRect, badgeCenter: CGPoint)) -> Data {
    let s = CGFloat(canvasSize)
    let badgeD = s * 0.16, badgeR = badgeD / 2, cutoutR = badgeR + s * 0.035
    let badgeCenter = bell.badgeCenter

    let bellLayer = makeLayer(bits: 16)
    drawInto(bellLayer) { ctx in
        bell.symbol.draw(in: bell.drawRect, from: .zero, operation: .sourceOver, fraction: 1)
        ctx.setBlendMode(.sourceIn)
        let grad = CGGradient(
            colorsSpace: srgb,
            colors: [cgColor(style.bellTop), cgColor(style.bellBottom)] as CFArray,
            locations: [0, 1]
        )!
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: bell.inkedRect.midX, y: bell.inkedRect.maxY),
            end: CGPoint(x: bell.inkedRect.midX, y: bell.inkedRect.minY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: CGRect(
            x: badgeCenter.x - cutoutR, y: badgeCenter.y - cutoutR,
            width: cutoutR * 2, height: cutoutR * 2
        ))
    }

    let canvas = makeLayer(bits: 16)
    drawInto(canvas) { ctx in
        let bg = CGGradient(
            colorsSpace: srgb,
            colors: [cgColor(style.bgTop), cgColor(style.bgBottom)] as CFArray,
            locations: [0, 1]
        )!
        let start = style.diagonalBg ? CGPoint(x: 0, y: s) : CGPoint(x: s / 2, y: s)
        let end = style.diagonalBg ? CGPoint(x: s, y: 0) : CGPoint(x: s / 2, y: 0)
        ctx.drawLinearGradient(bg, start: start, end: end, options: [])

        if style.radialHighlight {
            let hl = CGGradient(
                colorsSpace: srgb,
                colors: [cgColor(0xFFFFFF, alpha: 0.10), cgColor(0xFFFFFF, alpha: 0)] as CFArray,
                locations: [0, 1]
            )!
            let c = CGPoint(x: s * 0.31, y: s * 0.71)
            ctx.drawRadialGradient(hl, startCenter: c, startRadius: 0, endCenter: c, endRadius: s * 0.50, options: [])
        }

        if style.dropShadow {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: cgColor(0x000000, alpha: 0.22))
        }
        ctx.draw(bellLayer.cgImage!, in: CGRect(x: 0, y: 0, width: s, height: s))
        ctx.setFillColor(cgColor(style.badge))
        ctx.fillEllipse(in: CGRect(x: badgeCenter.x - badgeR, y: badgeCenter.y - badgeR, width: badgeD, height: badgeD))
        if style.dropShadow { ctx.restoreGState() }
    }

    let rgbRep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: canvasSize, pixelsHigh: canvasSize,
        bitsPerSample: 16, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
        colorSpaceName: .deviceRGB, bitmapFormat: canvas.bitmapFormat,
        bytesPerRow: canvasSize * 6, bitsPerPixel: 48
    )!
    let src = UnsafeRawPointer(canvas.bitmapData!).assumingMemoryBound(to: UInt16.self)
    let dst = UnsafeMutableRawPointer(rgbRep.bitmapData!).assumingMemoryBound(to: UInt16.self)
    for i in 0..<(canvasSize * canvasSize) {
        dst[i * 3] = src[i * 4]; dst[i * 3 + 1] = src[i * 4 + 1]; dst[i * 3 + 2] = src[i * 4 + 2]
    }
    return (rgbRep.retagging(with: .sRGB) ?? rgbRep).representation(using: .png, properties: [:])!
}

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: swift ios/Tools/make-app-icon.swift <output-dir>\n", stderr)
    exit(1)
}
let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let bell = measureBell()
let styles = [
    Style(filename: "AppIcon-1024.png", bgTop: 0x5B64E6, bgBottom: 0x3A41B8,
          bellTop: 0xFFFFFF, bellBottom: 0xFFFFFF, badge: 0x3CCFBE,
          diagonalBg: true, radialHighlight: true, dropShadow: true),
    Style(filename: "AppIcon-Dark-1024.png", bgTop: 0x1B2133, bgBottom: 0x0E1220,
          bellTop: 0xA3AAFF, bellBottom: 0x8D96FF, badge: 0x3CCFBE,
          diagonalBg: false, radialHighlight: false, dropShadow: false),
    Style(filename: "AppIcon-Tinted-1024.png", bgTop: 0x000000, bgBottom: 0x000000,
          bellTop: 0xF2F2F2, bellBottom: 0xC8C8C8, badge: 0xFFFFFF,
          diagonalBg: false, radialHighlight: false, dropShadow: false),
]

for style in styles {
    let dest = outDir.appendingPathComponent(style.filename)
    try render(style, bell: bell).write(to: dest)
}
