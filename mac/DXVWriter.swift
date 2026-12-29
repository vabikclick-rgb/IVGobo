import Foundation
import CoreGraphics
import simd

/// A DXV3 texture stream. BC1 chooses four RGB colors per 4x4 block.
/// Each block starts with a long color-axis candidate, then refits the endpoints.
final class DXVWriter {
    private let file: FileHandle
    private let layout: DXVLayout
    private let surface: CGContext
    private var written = 0

    init(url: URL, layout: DXVLayout) throws {
        self.layout = layout
        let fmt = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space = CGColorSpace(name:CGColorSpace.sRGB),
              let ctx = CGContext(data:nil,width:layout.width,height:layout.height,bitsPerComponent:8,
                                  bytesPerRow:layout.width*4,space:space,bitmapInfo:fmt)
        else { throw Failure("Cannot allocate DXV3 frame") }
        surface = ctx
        try layout.header.write(to:url,options:.withoutOverwriting)
        file = try FileHandle(forWritingTo:url)
        try file.seekToEnd()
    }

    func append(_ image: CGImage) throws {
        let w = layout.width, h = layout.height
        let area = CGRect(x:0,y:0,width:w,height:h)
        surface.setFillColor(CGColor(gray:0,alpha:1))
        surface.fill(area)
        surface.draw(image,in:area)
        guard let raw = surface.data else { throw Failure("Missing DXV3 pixels") }
        let pixels = raw.assumingMemoryBound(to:UInt8.self)
        var bytes = Data(count:layout.textureBytes)
        bytes.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            withUnsafeTemporaryAllocation(of: SIMD3<Float>.self, capacity:16) { colors in
                var offset = 0
                for by in Swift.stride(from:0, to:layout.rows, by:4) {
                    for bx in Swift.stride(from:0, to:layout.stride, by:4) {
                        for dy in 0..<4 {
                            let row = min(by+dy,h-1)*w
                            for dx in 0..<4 {
                                let p = (row + min(bx+dx,w-1))*4
                                colors[4*dy+dx] = SIMD3(Float(pixels[p+2]),Float(pixels[p+1]),Float(pixels[p]))
                            }
                        }
                        let bits = Self.block(colors)
                        out.storeBytes(of:bits.littleEndian,toByteOffset:offset,as:UInt64.self)
                        offset += 8
                    }
                }
            }
        }
        try file.write(contentsOf:layout.samplePrefix)
        try file.write(contentsOf:bytes)
        written += 1
    }

    func finish() throws {
        guard written == layout.frames,
              try file.offset() == UInt64(layout.header.count + written * layout.sampleBytes)
        else { throw Failure("Incomplete DXV3 movie") }
        try file.close()
    }

    private typealias RGB = SIMD3<Float>
    private static func pack(_ c: RGB) -> Int {
        let q = simd_clamp(c, .zero, RGB(repeating:255)) * RGB(31,63,31) / 255 + 0.5
        return (Int(q.x) << 11) | (Int(q.y) << 5) | Int(q.z)
    }
    private static func expand(_ n: Int) -> RGB {
        let r = n >> 11, g = (n >> 5) & 63, b = n & 31
        return RGB(Float(r*8+r/4),Float(g*4+g/16),Float(b*8+b/4))
    }
    private static func block(_ c: UnsafeMutableBufferPointer<RGB>) -> UInt64 {
        var sum = RGB.zero
        for p in c { sum += p }
        let mean = sum / 16
        var a = c[0], b = c[0], span: Float = -1
        for p in c {
            let d = simd_distance_squared(p,mean)
            if d > span { span = d; a = p }
        }
        span = -1
        for p in c {
            let d = simd_distance_squared(p,a)
            if d > span { span = d; b = p }
        }
        var best = UInt64(0), bestError = Float.infinity
        for pass in 0...1 {
            var hi = pack(a), lo = pack(b)
            if hi < lo { swap(&hi,&lo) }
            if hi == lo {
                if lo == 0 { hi = 1 } else { lo -= 1 }
            }
            let x = expand(hi), v = (expand(lo)-x)/3
            let project = v / simd_dot(v,v)
            var weighted = RGB.zero, total:Float = 0, squares:Float = 0, error:Float = 0
            var bits = UInt64(hi | (lo<<16))
            for i in 0..<16 {
                let p = c[i] - x
                let k = max(0,min(3,Int(simd_dot(p,project)+0.5)))
                let selector = k == 0 ? 0 : k == 3 ? 1 : k+1
                bits |= UInt64(selector) << (32 + 2*i)
                let f = Float(k)
                error += simd_length_squared(p - v*f)
                weighted += c[i]*f
                total += f
                squares += f*f
            }
            if error < bestError { best = bits; bestError = error }
            let divisor = squares - total * total / 16
            if pass == 1 || divisor < 0.001 || error < 1 { break }
            let slope = (weighted - mean*total) / divisor
            a = mean - slope*(total/16)
            b = a + slope*3
        }
        return best
    }
}
