import AppKit

let image = NSImage(contentsOfFile: "Design/Icon.png")!
let output = URL(fileURLWithPath: CommandLine.arguments[1])
for width in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = width * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let size = CGFloat(side)
    let box = NSRect(x: size * 0.095, y: size * 0.095, width: size * 0.81, height: size * 0.81)
    let path = NSBezierPath(roundedRect: box, xRadius: size * 0.18, yRadius: size * 0.18)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = size * 0.026
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.018)
    shadow.set()
    NSColor.blue.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
    path.addClip()
    image.draw(in: box)
    NSColor.white.withAlphaComponent(0.38).setStroke()
    path.lineWidth = size * 0.009
    path.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(width)x\(width)" + (scale == 2 ? "@2x" : "") + ".png"
    try rep.representation(using: .png, properties: [:])!.write(
      to: output.appendingPathComponent(name))
  }
}
