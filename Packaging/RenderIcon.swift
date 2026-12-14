import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draw at each iconset resolution, so Finder has a native-size rendition.
let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let svg = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
let tinted = svg.replacingOccurrences(of: "<path ", with: "<path fill=\"#F5F4FC\" ")
guard let mark = NSImage(data: Data(tinted.utf8)) else { throw CocoaError(.fileReadCorruptFile) }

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

    let tile = CGRect(x: 87, y: 107, width: 850, height: 830)
    let outline = CGPath(roundedRect: tile, cornerWidth: 196, cornerHeight: 196, transform: nil)
    canvas.saveGState()
    canvas.setShadow(offset: CGSize(width: 0, height: -24 * scale), blur: 45 * scale,
                     color: color(0x17162C).copy(alpha: 0.32))
    canvas.setFillColor(color(0x242336))
    canvas.addPath(outline)
    canvas.fillPath()
    canvas.restoreGState()

    canvas.saveGState()
    canvas.addPath(outline)
    canvas.clip()
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [color(0x45435C), color(0x242336)] as CFArray,
                              locations: [0, 0.78])!
    canvas.drawLinearGradient(gradient, start: CGPoint(x: 350, y: tile.maxY),
                              end: CGPoint(x: 690, y: tile.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    canvas.setStrokeColor(color(0x77748D))
    canvas.setLineWidth(4)
    canvas.addPath(outline)
    canvas.strokePath()
    canvas.restoreGState()

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
    mark.draw(in: CGRect(x: 325, y: 398, width: 374, height: 380))
    NSGraphicsContext.restoreGraphicsState()

    // The four cells are a static quota motif.
    for index in 0..<4 {
        plate(x: 325 + 97 * CGFloat(index), y: 286, width: 83, height: 25, radius: 12.5,
              fill: index < 3 ? 0xB7C7E4 : 0x605F79)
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
