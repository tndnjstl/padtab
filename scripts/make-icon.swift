// 앱 아이콘 그리기: swift scripts/make-icon.swift <출력 .iconset 폴더>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data? {
    let size = CGFloat(px)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = size * 0.09
    let body = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let path = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)
    NSGradient(colors: [NSColor(red: 0.36, green: 0.28, blue: 0.96, alpha: 1),
                        NSColor(red: 0.10, green: 0.62, blue: 0.98, alpha: 1)])?.draw(in: path, angle: -60)
    // 3x3 칸
    let pad = body.width * 0.2
    let gap = body.width * 0.07
    let cell = (body.width - pad * 2 - gap * 2) / 3
    for r in 0 ..< 3 {
        for c in 0 ..< 3 {
            let x = body.minX + pad + CGFloat(c) * (cell + gap)
            let y = body.minY + pad + CGFloat(r) * (cell + gap)
            let rect = NSRect(x: x, y: y, width: cell, height: cell)
            let alpha: CGFloat = (r == 1 && c == 1) ? 1.0 : 0.82
            NSColor.white.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: rect, xRadius: cell * 0.28, yRadius: cell * 0.28).fill()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    if let data = draw(px) { try? data.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png")) }
}
print("아이콘 생성: \(out)")
