import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Device-specific startup images cover the time before WebKit receives HTML.
// Include each orientation so the Home Screen app doesn't need to stretch one.
let screens = [
  (320, 568, 2), (375, 667, 2), (375, 812, 3), (390, 844, 3), (393, 852, 3), (402, 874, 3),
  (414, 736, 3), (414, 896, 2), (414, 896, 3), (420, 912, 3), (428, 926, 3), (430, 932, 3),
  (440, 956, 3),
  (744, 1133, 2), (768, 1024, 2), (810, 1080, 2), (820, 1180, 2), (834, 1112, 2), (834, 1194, 2),
  (834, 1210, 2), (1024, 1366, 2), (1032, 1376, 2),
]
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
var links = [String]()
for (w, h, dpr) in screens {
  for landscape in [false, true] {
    let width = (landscape ? h : w) * dpr
    let height = (landscape ? w : h) * dpr
    let name = "launch-\(width)x\(height).png"
    let direction = landscape ? "landscape" : "portrait"
    let media =
      "(device-width: \(w)px) and (device-height: \(h)px) and (-webkit-device-pixel-ratio: \(dpr)) and (orientation: \(direction))"
    links.append("<link rel=\"apple-touch-startup-image\" media=\"\(media)\" href=\"/\(name)\">")
    try autoreleasepool {
      guard
        let g = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { throw CocoaError(.fileWriteUnknown) }
      g.setFillColor(gray: 0, alpha: 1)
      g.fill(CGRect(x: 0, y: 0, width: width, height: height))
      let size = CGFloat(dpr) * 116
      g.translateBy(x: (CGFloat(width) - size) / 2, y: (CGFloat(height) + size) / 2)
      g.scaleBy(x: size / 1024, y: -size / 1024)
      g.setStrokeColor(gray: 1, alpha: 1)
      g.setLineWidth(68)
      g.strokeEllipse(in: CGRect(x: 205, y: 205, width: 614, height: 614))
      g.setFillColor(gray: 1, alpha: 1)
      g.move(to: CGPoint(x: 419, y: 381))
      g.addQuadCurve(to: CGPoint(x: 460, y: 357), control: CGPoint(x: 419, y: 335))
      g.addLine(to: CGPoint(x: 682, y: 485))
      g.addQuadCurve(to: CGPoint(x: 682, y: 538), control: CGPoint(x: 726, y: 511))
      g.addLine(to: CGPoint(x: 460, y: 667))
      g.addQuadCurve(to: CGPoint(x: 419, y: 642), control: CGPoint(x: 419, y: 689))
      g.closePath()
      g.fillPath()
      guard let image = g.makeImage(),
        let dest = CGImageDestinationCreateWithURL(
          folder.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)
      else { throw CocoaError(.fileWriteUnknown) }
      CGImageDestinationAddImage(dest, image, nil)
      guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
  }
}
try links.joined(separator: "\n").write(
  to: folder.appendingPathComponent("launch.links"), atomically: true, encoding: .utf8)
