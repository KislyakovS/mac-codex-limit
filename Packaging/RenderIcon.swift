import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draw «Два цикла» at each Finder resolution in the design's 256-point coordinate space.
let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

let tile = CGMutablePath()
tile.move(to: CGPoint(x: 91, y: 22))
tile.addLine(to: CGPoint(x: 165, y: 22))
tile.addCurve(to: CGPoint(x: 213, y: 31), control1: CGPoint(x: 188, y: 22), control2: CGPoint(x: 201, y: 23))
tile.addQuadCurve(to: CGPoint(x: 234, y: 82), control: CGPoint(x: 234, y: 44))
tile.addLine(to: CGPoint(x: 234, y: 174))
tile.addQuadCurve(to: CGPoint(x: 213, y: 225), control: CGPoint(x: 234, y: 212))
tile.addCurve(to: CGPoint(x: 165, y: 234), control1: CGPoint(x: 201, y: 233), control2: CGPoint(x: 188, y: 234))
tile.addLine(to: CGPoint(x: 91, y: 234))
tile.addCurve(to: CGPoint(x: 43, y: 225), control1: CGPoint(x: 68, y: 234), control2: CGPoint(x: 55, y: 233))
tile.addQuadCurve(to: CGPoint(x: 22, y: 174), control: CGPoint(x: 22, y: 212))
tile.addLine(to: CGPoint(x: 22, y: 82))
tile.addQuadCurve(to: CGPoint(x: 43, y: 31), control: CGPoint(x: 22, y: 44))
tile.addCurve(to: CGPoint(x: 91, y: 22), control1: CGPoint(x: 55, y: 23), control2: CGPoint(x: 68, y: 22))
tile.closeSubpath()

func cycle(radius: CGFloat, startDegrees: CGFloat, width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addArc(center: CGPoint(x: 128, y: 128), radius: radius, startAngle: startDegrees * .pi / 180,
                endAngle: .pi / 4, clockwise: true)
    return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
}

func render(name: String, pixels: Int) throws {
    let canvas = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                           bytesPerRow: 0, space: colorSpace,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 256
    canvas.translateBy(x: 0, y: CGFloat(pixels))
    canvas.scaleBy(x: scale, y: -scale)

    func fill(_ path: CGPath, _ colors: [CGColor], from start: CGPoint, to end: CGPoint) {
        let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)!
        canvas.saveGState()
        canvas.addPath(path)
        canvas.clip()
        canvas.drawLinearGradient(gradient, start: start, end: end,
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        canvas.restoreGState()
    }

    func shadow(offset: CGFloat, opacity: CGFloat, draw: () -> Void) {
        canvas.saveGState()
        canvas.setShadow(offset: CGSize(width: 0, height: -offset * scale), blur: 2 * offset * scale,
                         color: color(0x030924, alpha: opacity))
        canvas.beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        canvas.endTransparencyLayer()
        canvas.restoreGState()
    }

    let top = CGPoint(x: 128, y: 22), bottom = CGPoint(x: 128, y: 234)
    shadow(offset: 5, opacity: 0.23) {
        fill(tile, [color(0x343A46), color(0x202738), color(0x090C13)],
             from: CGPoint(x: 86, y: 22), to: CGPoint(x: 160, y: 234))
    }
    fill(tile, [color(0xFFFFFF, alpha: 0.16), color(0xFFFFFF, alpha: 0), color(0xFFFFFF, alpha: 0.02)],
         from: top, to: bottom)
    let rim = tile.copy(strokingWithWidth: 1.6, lineCap: .round, lineJoin: .round, miterLimit: 1)
    fill(rim, [color(0xFFFFFF, alpha: 0.65), color(0xFFFFFF, alpha: 0.07), color(0x090C13, alpha: 0.17)],
         from: top, to: bottom)

    shadow(offset: 3, opacity: 0.42) {
        fill(cycle(radius: 64, startDegrees: -28, width: 17.5),
             [color(0x98E9FF), color(0x51AEFF), color(0x1669FF)],
             from: CGPoint(x: 76, y: 64), to: CGPoint(x: 160, y: 192))
        fill(cycle(radius: 39, startDegrees: -45, width: 16.5),
             [color(0xFFFFFF), color(0xFFFFFF), color(0xE6E9F0)],
             from: CGPoint(x: 109, y: 89), to: CGPoint(x: 122, y: 167))
        canvas.setFillColor(color(0x51AEFF))
        canvas.fillEllipse(in: CGRect(x: 181.75, y: 124.25, width: 17.5, height: 17.5))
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
