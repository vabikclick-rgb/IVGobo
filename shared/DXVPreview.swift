import CoreGraphics
import Foundation

/// AVPlayer does not provide a DXV decoder. Read only this app's fixed-size DXV3
/// samples. Never interpret a general QuickTime sample table as a local seek offset.
actor DXVPreview {
    let layout: DXVLayout
    private let file: FileHandle
    private let start: Int

    init?(_ url: URL, opened: FileHandle? = nil) {
        guard url.pathExtension.lowercased() == "mov", url.isFileURL,
              let props = try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              props.isRegularFile == true, let size = props.fileSize, size > 0,
              let file = opened ?? (try? FileHandle(forReadingFrom:url)),
              (try? file.seek(toOffset:0)) != nil,
              let bytes = try? file.read(upToCount:1024),
              let layout = DXVLayout.recognize(bytes,length:UInt64(size))
        else { return nil }
        self.file = file
        self.layout = layout
        start = layout.header.count
    }

    private func endpoint(_ n:Int) -> SIMD3<Int32> {
        let r = n >> 11, g = (n >> 5) & 63, b = n & 31
        return SIMD3(Int32(r*8+r/4),Int32(g*4+g/16),Int32(b*8+b/4))
    }
    private func pixel(_ color:SIMD3<Int32>) -> UInt32 {
        (UInt32(color.x) << 16) | (UInt32(color.y) << 8) | UInt32(color.z) | 0xff000000
    }
    func frame(_ index:Int) throws -> CGImage {
        guard (0..<layout.frames).contains(index) else { throw Failure("Invalid DXV3 frame") }
        try Task.checkCancellation()
        try file.seek(toOffset:UInt64(start + index * layout.sampleBytes))
        guard let sample = try file.read(upToCount:layout.sampleBytes),
              sample.count == layout.sampleBytes, sample.starts(with:layout.samplePrefix)
        else { throw Failure("Incomplete DXV3 texture") }
        let w = layout.width, h = layout.height
        var data = Data(count:w*h*4)
        try data.withUnsafeMutableBytes { (out:UnsafeMutableRawBufferPointer) in
            try sample.withUnsafeBytes { (input:UnsafeRawBufferPointer) in
                for y in Swift.stride(from:0,to:h,by:4) {
                    try Task.checkCancellation()
                    for x in Swift.stride(from:0,to:w,by:4) {
                        let offset = 12 + (y/4*layout.stride + x)*2
                        let block = UInt64(littleEndian:input.loadUnaligned(fromByteOffset:offset,as:UInt64.self))
                        let a = endpoint(Int(block & 65535))
                        let b = endpoint(Int((block>>16) & 65535))
                        let palette = SIMD4(pixel(a),pixel(b),pixel((a &+ a &+ b)/3),pixel((b &+ b &+ a)/3))
                        var selectors = block>>32
                        for dy in 0..<min(4,h-y) {
                            for dx in 0..<4 {
                                if x+dx < w {
                                    let color = palette[Int(selectors & 3)]
                                    out.storeBytes(of:color.littleEndian,toByteOffset:((y+dy)*w+x+dx)*4,as:UInt32.self)
                                }
                                selectors >>= 2
                            }
                        }
                    }
                }
            }
        }
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let src = CGDataProvider(data:data as CFData), let space = CGColorSpace(name:CGColorSpace.sRGB),
              let image = CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,
                                  space:space,bitmapInfo:CGBitmapInfo(rawValue:flags),provider:src,
                                  decode:nil,shouldInterpolate:true,intent:.defaultIntent)
        else { throw Failure("Cannot display DXV3") }
        return image
    }
}
