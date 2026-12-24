import AppKit

let directory = URL(fileURLWithPath: ".build/Meld.iconset")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

func paint() {
    func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }
    func gradient(_ colors: [NSColor], _ path: NSBezierPath, _ angle: CGFloat) {
        NSGradient(colors: colors)?.draw(in: path, angle: angle)
    }
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 198, yRadius: 198)
    let shadow = NSShadow()
    NSGraphicsContext.saveGraphicsState()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.23)
    shadow.shadowBlurRadius = 32
    shadow.shadowOffset = NSSize(width: 0, height: -19)
    shadow.set()
    rgb(76, 45, 214).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient([rgb(151, 142, 255), rgb(102, 80, 248), rgb(70, 39, 200)], tile, -68)
    NSColor.white.withAlphaComponent(0.25).setStroke()
    tile.lineWidth = 4
    tile.stroke()

    func pane(_ points: [NSPoint], radius: CGFloat, colors: [NSColor]) {
        let path = NSBezierPath()
        let a = points[0], b = points[3]
        path.move(to: NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
        for i in 0..<4 {
            path.appendArc(from: points[i], to: points[(i + 1) % 4], radius: radius)
        }
        path.close()
        NSGraphicsContext.saveGraphicsState()
        shadow.shadowColor = rgb(29, 13, 134).withAlphaComponent(0.39)
        shadow.shadowBlurRadius = 34
        shadow.shadowOffset = NSSize(width: 0, height: -16)
        shadow.set()
        colors[1].setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        gradient(colors, path, -71)
        NSColor.white.withAlphaComponent(0.48).setStroke()
        path.lineWidth = 4
        path.stroke()
    }
    pane([.init(x: 236, y: 698), .init(x: 492, y: 788), .init(x: 492, y: 329), .init(x: 236, y: 239)],
         radius: 54, colors: [.white, rgb(212, 232, 255)])
    pane([.init(x: 536, y: 786), .init(x: 788, y: 698), .init(x: 788, y: 506), .init(x: 536, y: 594)],
         radius: 47, colors: [rgb(251, 250, 255), rgb(198, 187, 255)])
    pane([.init(x: 536, y: 548), .init(x: 788, y: 460), .init(x: 788, y: 239), .init(x: 536, y: 327)],
         radius: 48, colors: [rgb(199, 211, 255), rgb(151, 140, 253)])
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = base * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.cgContext.scaleBy(x: CGFloat(size)/1024, y: CGFloat(size)/1024)
        paint()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
    }
}
