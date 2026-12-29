// Draws the app icons. Run from the repo: swift art/icon.swift
import AppKit

func draw(_ side: Int, mac: Bool) -> Data {
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: (mac ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    c.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    let ink = color(0.12, 0.10, 0.09), cream = color(0.955, 0.93, 0.885)
    if mac {
        // Mac icons are a rounded square with air around it.
        c.translateBy(x: 100, y: 100); c.scaleBy(x: 824.0 / 1024, y: 824.0 / 1024)
        c.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 1024, height: 1024), cornerWidth: 230, cornerHeight: 230, transform: nil)); c.clip()
    }
    let sky = CGGradient(colorsSpace: c.colorSpace, colors: [color(0.88, 0.36, 0.17), color(0.97, 0.55, 0.32)] as CFArray, locations: nil)!
    c.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: 1024), options: [])
    // The screen, with a hole where the ball was.
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -26), blur: 60, color: color(0.35, 0.08, 0, 0.45))
    c.setFillColor(cream)
    c.addPath(CGPath(roundedRect: CGRect(x: 150, y: 200, width: 724, height: 500), cornerWidth: 72, cornerHeight: 72, transform: nil)); c.fillPath()
    c.restoreGState()
    c.setFillColor(color(0.80, 0.76, 0.70)); c.fillEllipse(in: CGRect(x: 290, y: 290, width: 300, height: 300))
    // The ball, out in front and closer.
    c.saveGState()
    c.setShadow(offset: CGSize(width: -22, height: -54), blur: 70, color: color(0.2, 0.05, 0, 0.6))
    c.setFillColor(ink); c.fillEllipse(in: CGRect(x: 430, y: 420, width: 420, height: 420))
    c.restoreGState()
    c.addEllipse(in: CGRect(x: 430, y: 420, width: 420, height: 420)); c.clip()
    let shine = CGGradient(colorsSpace: c.colorSpace, colors: [color(1, 0.93, 0.85, 0.55), color(1, 0.8, 0.6, 0.0)] as CFArray, locations: nil)!
    c.drawRadialGradient(shine, startCenter: CGPoint(x: 720, y: 745), startRadius: 0, endCenter: CGPoint(x: 700, y: 720), endRadius: 250, options: [])
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}
try draw(1024, mac: false).write(to: URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset/icon.png"))
for s in [16, 32, 64, 128, 256, 512, 1024] { try draw(s, mac: true).write(to: URL(fileURLWithPath: "Mac/Assets.xcassets/AppIcon.appiconset/icon-\(s).png")) }
