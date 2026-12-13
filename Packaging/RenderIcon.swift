import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draw at each iconset resolution, so Finder has a native-size rendition.
let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func render(name: String, pixels: Int) throws {
    let canvas = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                           bytesPerRow: 0, space: colorSpace,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    canvas.scaleBy(x: scale, y: scale)

    func plate(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, radius: CGFloat, fill: UInt32) {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        canvas.setFillColor(color(fill))
        canvas.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        canvas.fillPath()
    }

    plate(x: 80, y: 80, width: 864, height: 864, radius: 196, fill: 0x142C2D)

    // The >_ prompt evokes the CLI. The four cells read as a quota meter,
    // not as a live percentage (Finder icons are static).
    canvas.setStrokeColor(color(0xE9FCF4))
    canvas.setLineWidth(68)
    canvas.setLineCap(.round)
    canvas.setLineJoin(.round)
    canvas.move(to: CGPoint(x: 300, y: 696))
    canvas.addLine(to: CGPoint(x: 461, y: 584))
    canvas.addLine(to: CGPoint(x: 300, y: 472))
    canvas.move(to: CGPoint(x: 561, y: 472))
    canvas.addLine(to: CGPoint(x: 717, y: 472))
    canvas.strokePath()

    for index in 0..<4 {
        plate(x: 240 + 142 * CGFloat(index), y: 271, width: 118, height: 86, radius: 20,
              fill: index < 3 ? 0x83E8BB : 0x50736D)
    }

    let url = iconset.appendingPathComponent(name)
    guard let image = canvas.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

for size in [16, 32, 128, 256, 512] {
    try render(name: "icon_\(size)x\(size).png", pixels: size)
    try render(name: "icon_\(size)x\(size)@2x.png", pixels: size * 2)
}
