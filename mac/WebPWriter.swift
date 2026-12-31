import Foundation
import CoreGraphics
import ImageIO

/// Stream a looping RIFF animation. Retain only the previous raw canvas and
/// this frame, even for long jobs. Each rectangle replaces its region, including
/// transparent pixels. Never depend on blending over a lossy previous frame.
final class WebPWriter {
    private let file: FileHandle
    private let width, height, fps, total: Int
    private var index = 0
    private var previous = [UInt32]()
    private var rgba = [UInt32]()
    private(set) var bytes: Int64 = 0

    private static func le(_ value: Int, _ count: Int = 3) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    init(url: URL, width: Int, height: Int, fps: Int, total: Int) throws {
        self.width = width
        self.height = height
        self.fps = fps
        self.total = total
        try Data().write(to:url,options:.withoutOverwriting)
        file = try FileHandle(forWritingTo:url)
        if total > 1 {
            var header = Data("RIFF".utf8)
            header += Self.le(0,4)
            header += Data("WEBPVP8X".utf8)
            header += Self.le(10,4)
            header += Self.le(0x12,4) // Alpha and animation.
            header += Self.le(width-1)
            header += Self.le(height-1)
            header += Data("ANIM".utf8)
            header += Self.le(6,4)
            header += Data(repeating:0,count:6) // Transparent background, endless loop.
            try write(header)
        }
    }

    private func write(_ data: Data) throws {
        guard bytes + Int64(data.count) <= Int64(UInt32.max)-1 else {
            throw Failure("WebP exceeds the RIFF size limit. Reduce duration or dimensions.")
        }
        try file.write(contentsOf:data)
        bytes += Int64(data.count)
    }

    func append(_ image: CGImage) throws {
        guard index < total, image.width == width, image.height == height else {
            throw Failure("Invalid WebP frame")
        }
        if rgba.isEmpty { rgba = [UInt32](repeating:0,count:width*height) }
        try rgba.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data:raw.baseAddress,width:width,height:height,bitsPerComponent:8,
                bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { throw Failure("Cannot prepare WebP pixels") }
            ctx.setBlendMode(.copy)
            ctx.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        }
        // libwebp expects straight RGBA. Align the crop to a 16-pixel VP8 block
        // so unchanged edges do not jump between different chroma grids.
        var x0=width, y0=height, x1=0, y1=0
        // Compare premultiplied rows first. A static row costs one vectorized
        // compare, independent of the number of translucent pixels on it.
        if index > 0 {
            previous.withUnsafeBufferPointer { old in
                rgba.withUnsafeBufferPointer { new in
                    let a = old.baseAddress!, b = new.baseAddress!
                    for y in 0..<height {
                        let start = y*width
                        if memcmp(a+start,b+start,width*4) == 0 { continue }
                        y0=min(y0,y); y1=y+1
                        var x=0
                        while x < x0 && a[start+x] == b[start+x] { x += 1 }
                        x0=min(x0,x)
                        x=width
                        while x > x1 && a[start+x-1] == b[start+x-1] { x -= 1 }
                        x1=max(x1,x)
                    }
                }
            }
        }
        let same = index > 0 && x1 == 0
        if index == 0 { x0=0; y0=0; x1=width; y1=height }
        if same { x0=0; y0=0; x1=1; y1=1; rgba[0]=0 }
        x0 &= ~15; y0 &= ~15
        let w=x1-x0, h=y1-y0
        if !same {
            if total > 1 {
                if previous.isEmpty { previous = [UInt32](repeating:0,count:width*height) }
                // Preserve the raw canvas before straightening the changed area.
                previous.withUnsafeMutableBufferPointer { old in
                    rgba.withUnsafeBufferPointer { new in
                        for y in y0..<y1 {
                            let start=y*width+x0
                            old.baseAddress!.advanced(by:start).update(from:new.baseAddress!+start,count:w)
                        }
                    }
                }
            }
            rgba.withUnsafeMutableBufferPointer { pixels in
                for y in y0..<y1 {
                    for i in (y*width+x0)..<(y*width+x1) {
                        let v=pixels[i], a=v >> 24
                        if a == 0 || a == 255 { continue }
                        let r=((v & 255)*255 + a/2)/a
                        let g=(((v >> 8) & 255)*255 + a/2)/a
                        let b=(((v >> 16) & 255)*255 + a/2)/a
                        pixels[i] = min(r,255) | (min(g,255)<<8) | (min(b,255)<<16) | (a<<24)
                    }
                }
            }
        }
        var out: UnsafeMutablePointer<UInt8>?
        let length = rgba.withUnsafeBytes { buffer in
            WebPEncodeRGBA(buffer.bindMemory(to:UInt8.self).baseAddress! + (y0*width+x0)*4,
                           Int32(w), Int32(h), Int32(width*4), 86, &out)
        }
        guard let out, length > 20 else { throw Failure("WebP encoding failed") }
        defer { WebPFree(out) }
        let encoded = Data(bytesNoCopy:out,count:length,deallocator:.none)
        if total == 1 {
            try write(encoded)
        } else {
            // A standalone alpha image includes VP8X. ANMF accepts only the
            // inner ALPH and VP8 chunks, including their even-byte padding.
            let start = encoded[12..<16].elementsEqual("VP8X".utf8) ? 30 : 12
            guard length >= start+8, length%2 == 0 else { throw Failure("Invalid WebP chunk") }
            var frame = Data("ANMF".utf8)
            frame += Self.le(16+length-start,4)
            for n in [x0/2,y0/2,w-1,h-1] { frame += Self.le(n) }
            // Round absolute timestamps to prevent accumulating frame-rate drift.
            func ms(_ n: Int) -> Int { (n*1000+fps/2)/fps }
            frame += Self.le(ms(index+1)-ms(index))
            frame.append(same ? 0 : 2)
            try write(frame)
            try write(encoded[start...])
        }
        index += 1
    }

    func finish() throws {
        guard index == total, bytes > 20 else { throw Failure("Incomplete WebP animation") }
        if total > 1 {
            try file.seek(toOffset:4)
            try file.write(contentsOf:Self.le(Int(bytes)-8,4))
        }
        try file.close()
    }
}
