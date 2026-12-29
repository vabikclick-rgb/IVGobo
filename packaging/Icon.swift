import CoreGraphics
import Foundation
import ImageIO

// Render the workspace's six iris loops at each native macOS icon size.
@main
struct Icon {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: space, components: [CGFloat(hex >> 16) / 255,
            CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255, alpha])!
    }

    static func draw(_ side: Int) -> CGImage {
        let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: CGFloat(side)/1024, y: CGFloat(side)/1024)
        c.translateBy(x: 512, y: 512)
        let shape = CGPath(roundedRect: CGRect(x: -414, y: -414, width: 828, height: 828),
                           cornerWidth: 188, cornerHeight: 188, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -CGFloat(side)/60), blur: CGFloat(side)/36,
                    color: color(0x00091b, 0.4))
        c.addPath(shape)
        c.setFillColor(color(0x101321))
        c.fillPath()
        c.restoreGState()
        c.addPath(shape)
        c.clip()
        let base = CGGradient(colorsSpace: space, colors: [color(0x235759),color(0x101c2d),color(0x201945)] as CFArray,
                              locations: [0,0.52,1])!
        c.drawLinearGradient(base, start: CGPoint(x:-320,y:414), end: CGPoint(x:330,y:-414),
                             options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
        c.addPath(shape)
        c.setStrokeColor(color(0xd3fff5,0.24))
        c.setLineWidth(9)
        c.strokePath()
        let iris = CGGradient(colorsSpace: space, colors: [color(0x8f7bf7),color(0x50bffa),
                  color(0x60eddb),color(0xc1ffe3)] as CFArray, locations: [0,0.34,0.74,1])!
        let loops = CGMutablePath()
        for i in 0..<6 {
            let angle = (CGFloat(i) * 60 - 25) * .pi / 180
            loops.addEllipse(in: CGRect(x: -46, y: -285, width: 320, height: 570),
                             transform: CGAffineTransform(rotationAngle: angle))
        }
        c.addPath(loops)
        c.setLineWidth(side <= 32 ? 48 : 36)
        c.replacePathWithStrokedPath()
        c.clip()
        c.drawLinearGradient(iris,start: CGPoint(x: 190,y: -293),end: CGPoint(x: -190,y: 295),
                             options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        return c.makeImage()!
    }

    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for size in [16,32,128,256,512] {
            for scale in [1,2] {
                let file = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                let url = folder.appendingPathComponent(file)
                let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
                CGImageDestinationAddImage(writer,draw(size * scale),nil)
                guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }
}
