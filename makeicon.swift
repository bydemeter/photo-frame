import AppKit
func draw(_ s: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let u = s / 1024
    // squircle background
    let bgRect = CGRect(x: 100*u, y: 100*u, width: 824*u, height: 824*u)
    let bg = NSBezierPath(roundedRect: bgRect, xRadius: 185*u, yRadius: 185*u)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12*u), blur: 24*u, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); bg.fill()
    ctx.restoreGState()
    bg.addClip()
    NSGradient(colors: [NSColor(red: 0.16, green: 0.17, blue: 0.20, alpha: 1), NSColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1)])!.draw(in: bgRect, angle: -90)
    // frame (mat)
    let fr = CGRect(x: 232*u, y: 292*u, width: 560*u, height: 440*u)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14*u), blur: 30*u, color: NSColor.black.withAlphaComponent(0.5).cgColor)
    NSColor(white: 0.96, alpha: 1).setFill()
    NSBezierPath(roundedRect: fr, xRadius: 22*u, yRadius: 22*u).fill()
    ctx.restoreGState()
    // photo
    let ph = fr.insetBy(dx: 38*u, dy: 38*u)
    let clip = NSBezierPath(roundedRect: ph, xRadius: 8*u, yRadius: 8*u)
    ctx.saveGState(); clip.addClip()
    NSGradient(colors: [NSColor(red: 1.0, green: 0.78, blue: 0.52, alpha: 1), NSColor(red: 0.96, green: 0.45, blue: 0.45, alpha: 1)])!.draw(in: ph, angle: -90)
    // sun
    NSColor(white: 1, alpha: 0.9).setFill()
    NSBezierPath(ovalIn: CGRect(x: ph.midX + 40*u, y: ph.midY + 20*u, width: 80*u, height: 80*u)).fill()
    // hills
    func hill(_ c: NSColor, _ y: CGFloat, _ peak: CGFloat, _ x0: CGFloat) {
        let p = NSBezierPath()
        p.move(to: CGPoint(x: ph.minX, y: ph.minY))
        p.line(to: CGPoint(x: ph.minX, y: ph.minY + y))
        p.curve(to: CGPoint(x: ph.maxX, y: ph.minY + y*0.6), controlPoint1: CGPoint(x: ph.minX + x0, y: ph.minY + peak), controlPoint2: CGPoint(x: ph.midX + x0, y: ph.minY + peak*0.8))
        p.line(to: CGPoint(x: ph.maxX, y: ph.minY)); p.close()
        c.setFill(); p.fill()
    }
    hill(NSColor(red: 0.55, green: 0.28, blue: 0.40, alpha: 1), 130*u, 250*u, 120*u)
    hill(NSColor(red: 0.28, green: 0.17, blue: 0.32, alpha: 1), 70*u, 150*u, 260*u)
    ctx.restoreGState()
    // heart-ish dot indicator: small slideshow dots under frame
    for i in 0..<3 {
        (i == 1 ? NSColor(white: 1, alpha: 0.95) : NSColor(white: 1, alpha: 0.3)).setFill()
        NSBezierPath(ovalIn: CGRect(x: s/2 - 50*u + CGFloat(i)*40*u, y: 215*u, width: 20*u, height: 20*u)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
let dir = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (n, px) in [("16",16),("16@2x",32),("32",32),("32@2x",64),("128",128),("128@2x",256),("256",256),("256@2x",512),("512",512),("512@2x",1024)] {
    let d = draw(CGFloat(px)).representation(using: .png, properties: [:])!
    try! d.write(to: URL(fileURLWithPath: "\(dir)/icon_\(n.replacingOccurrences(of: "@2x", with: ""))\(n.contains("@2x") ? "@2x" : "").png".replacingOccurrences(of: "icon_\(n.replacingOccurrences(of: "@2x", with: ""))", with: "icon_\(n.replacingOccurrences(of: "@2x", with: ""))x\(n.replacingOccurrences(of: "@2x", with: ""))")))
}
