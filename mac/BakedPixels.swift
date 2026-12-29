import Foundation
import Compression

/// RGBA8, row-major, straight alpha. Use a bounded LZ4 buffer and store literal
/// bytes when compression would make the record larger.
enum BakedPixels {
    static func pack(_ raw: Data) -> Data {
        var blob = Data(count: raw.count + 1)
        let count = raw.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            blob.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress! + 1, raw.count,
                    src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_LZ4)
            }
        }
        if count > 0 {
            blob[0] = 1
            blob.count = count + 1
            return blob
        }
        return Data([0]) + raw
    }

    static func unpack(_ blob: Data, length: Int) throws -> Data {
        if blob.first == 0, blob.count == length + 1 { return Data(blob.dropFirst()) }
        guard blob.first == 1, blob.count > 1 else { throw Failure("Invalid baked layer") }
        var raw = Data(count: length + 1)
        let count = blob.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            raw.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, length + 1,
                    src.bindMemory(to: UInt8.self).baseAddress! + 1, blob.count - 1, nil, COMPRESSION_LZ4)
            }
        }
        guard count == length else { throw Failure("Invalid baked layer dimensions") }
        raw.count = length
        return raw
    }
}
