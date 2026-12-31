import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import Metal

/// Camera LUTs live alongside media, outside the application bundle.
struct InputCube {
    let side: Int
    let rgb: [SIMD4<Float>]

    init(_ data: Data) throws {
        let bad = Failure("Expected a 3D .cube LUT with normalized input, red changing fastest")
        guard let text = String(data:data,encoding:.utf8) else { throw bad }
        var n = 0, values = [SIMD4<Float>]()
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let row = line.prefix(while: { $0 != "#" }).split(maxSplits:4,whereSeparator:{ $0.isWhitespace })
            guard let key = row.first else { continue }
            switch key {
            case "TITLE": continue
            case "LUT_3D_SIZE":
                guard n == 0, row.count == 2, let size = Int(row[1]), (2...129).contains(size) else { throw bad }
                n = size
                values.reserveCapacity(n*n*n)
            case "LUT_3D_INPUT_RANGE":
                guard row.count == 3, Float(row[1]) == 0, Float(row[2]) == 1 else { throw bad }
            case "DOMAIN_MIN","DOMAIN_MAX":
                guard row.count == 4, row.dropFirst().allSatisfy({ Float($0) == (key == "DOMAIN_MIN" ? 0 : 1) }) else { throw bad }
            default:
                guard row.count == 3, values.count < n*n*n,
                      let r=Float(key), let g=Float(row[1]), let b=Float(row[2]),
                      r.isFinite, g.isFinite, b.isFinite, max(abs(r),abs(g),abs(b)) <= 64 else { throw bad }
                values.append(.init(r,g,b,1))
            }
        }
        guard n > 0, values.count == n*n*n else { throw bad }
        side=n
        rgb=values
    }
}

enum PrecisionInput {
    static func still(_ url:URL, device:MTLDevice, width:Int, height:Int) throws -> MTLTexture {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
              let type=CGImageSourceGetType(source) as String?,
              [UTType.png,.jpeg,.heic,.heif,.tiff].contains(where: { $0.identifier==type }),
              CGImageSourceGetCount(source)==1,
              let info=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              info[kCGImagePropertyPixelWidth] as? Int == width,
              info[kCGImagePropertyPixelHeight] as? Int == height,
              (info[kCGImagePropertyOrientation] as? Int ?? 1)==1,
              let image=CGImageSourceCreateImageAtIndex(source,0,nil),
              let space=CGColorSpace(name:CGColorSpace.sRGB),
              let ctx=CGContext(data:nil,width:width,height:height,bitsPerComponent:16,bytesPerRow:width*8,
                    space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
              let bytes=ctx.data else { throw Failure("Use one upright sRGB image at the render dimensions") }
        ctx.setBlendMode(.copy)
        ctx.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Unorm,width:width,height:height,mipmapped:false)
        desc.storageMode = .shared
        guard let texture=device.makeTexture(descriptor:desc) else { throw Failure("Cannot create 16-bit still texture") }
        texture.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:bytes,bytesPerRow:width*8)
        return texture
    }
}
