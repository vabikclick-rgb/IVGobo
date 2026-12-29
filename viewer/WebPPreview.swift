import Foundation
import ImageIO

/// A preview uses the system decoder. Keep one decoded frame on screen and
/// derive the playback rate from the rounded WebP millisecond timeline.
actor WebPPreview {
    private let source: CGImageSource
    let count: Int
    let rate: Double
    let dimensions: String

    init?(_ url: URL) {
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetType(source) as String? == "org.webmproject.webp",
              let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height),
              width*height <= 16_777_216 else { return nil }
        count = CGImageSourceGetCount(source)
        guard (1...1_000_000).contains(count) else { return nil }
        self.source = source
        dimensions = "\(width) × \(height)"
        let samples = min(count,240)
        var ms = 0.0
        for i in 0..<samples {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source,i,nil) as? [CFString:Any],
                  let webp = props[kCGImagePropertyWebPDictionary] as? [CFString:Any],
                  let delay = (webp[kCGImagePropertyWebPUnclampedDelayTime] ?? webp[kCGImagePropertyWebPDelayTime]) as? Double,
                  delay.isFinite,delay > 0 else { break }
            ms += delay * 1000
        }
        rate = count == 1 ? 1 : (ms > 0 ? min(240,max(1,(Double(samples)*1000/ms).rounded())) : 24)
    }

    func frame(_ i: Int) throws -> CGImage {
        try Task.checkCancellation()
        guard i >= 0, i < count, let image = CGImageSourceCreateImageAtIndex(source,i,nil) else {
            throw Failure("Cannot read the WebP frame")
        }
        return image
    }
}
