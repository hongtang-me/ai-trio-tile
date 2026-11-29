import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: make_icon <source_image> <output.iconset> [preview.png]\n", stderr)
    exit(1)
}

let sourcePath = CommandLine.arguments[1]
let iconsetPath = CommandLine.arguments[2]
let previewPath = CommandLine.arguments.count >= 4 ? CommandLine.arguments[3] : nil

guard let srcNSImage = NSImage(contentsOfFile: sourcePath),
      let srcCG = srcNSImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load source image: \(sourcePath)\n", stderr)
    exit(1)
}

try? FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

// Crop exact squircle body from the 1024x1024 source (excluding outer black background & bottom JPEG shadow)
let cropRect = CGRect(x: 88, y: 88, width: 846, height: 846)
guard let croppedCG = srcCG.cropping(to: cropRect) else {
    fputs("Failed to crop source image\n", stderr)
    exit(1)
}

// Apple-style continuous squircle path (superellipse n ≈ 4.6, matches macOS icon template)
func makeSquirclePath(in rect: CGRect, n: CGFloat = 4.6, steps: Int = 256) -> CGPath {
    let path = CGMutablePath()
    let cx = rect.midX
    let cy = rect.midY
    let rx = rect.width / 2.0
    let ry = rect.height / 2.0
    let exp = 2.0 / n

    for i in 0...steps {
        let theta = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
        let ct = cos(theta)
        let st = sin(theta)
        let x = cx + rx * (ct >= 0 ? 1 : -1) * pow(abs(ct), exp)
        let y = cy + ry * (st >= 0 ? 1 : -1) * pow(abs(st), exp)
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

func renderIconPNG(px: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let s = CGFloat(px)
    // Standard macOS Big Sur / Sonoma / Tahoe icon geometry: 824 / 1024 = 80.47% centered
    let inset = s * (100.0 / 1024.0)
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2.0, height: s - inset * 2.0)
    let squircle = makeSquirclePath(in: cardRect)

    // Subtle macOS icon drop shadow on transparent canvas
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.012),
        blur: s * 0.028,
        color: NSColor.black.withAlphaComponent(0.32).cgColor
    )
    ctx.addPath(squircle)
    ctx.setFillColor(NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.17, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle and draw cropped artwork crisp edge-to-edge
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    ctx.draw(croppedCG, in: cardRect)
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in specs {
    if let png = renderIconPNG(px: px) {
        let outURL = URL(fileURLWithPath: iconsetPath).appendingPathComponent(filename)
        try png.write(to: outURL)
        if px == 512, let pPath = previewPath, filename == "icon_512x512.png" {
            try png.write(to: URL(fileURLWithPath: pPath))
        }
    }
}
