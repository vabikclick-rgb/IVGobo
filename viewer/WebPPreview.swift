import Foundation
import ImageIO

/// A preview uses the system decoder. Keep one decoded frame on screen and
/// derive the playback rate from the rounded WebP millisecond timeline.
actor WebPPreview {
    private let source: CGImageSource
    let count: Int
    let rate: Double
    let dimensions: String
    let ends: [Double]
    nonisolated var duration: Double { ends.last ?? 0 }

    nonisolated func index(at time: Double) -> Int {
        var left = 0, right = count
        while left < right {
            let mid = (left + right) / 2
            if time + 1e-9 < ends[mid] { right = mid } else { left = mid + 1 }
        }
        return min(count - 1, left)
    }
    nonisolated func start(of frame: Int) -> Double {
        frame <= 0 ? 0 : ends[min(frame,count)-1]
    }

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
        var times = [Double]()
        var ms = 0
        for i in 0..<count {
            let props = CGImageSourceCopyPropertiesAtIndex(source,i,nil) as? [CFString:Any]
            let webp = props?[kCGImagePropertyWebPDictionary] as? [CFString:Any]
            let interval = (webp?[kCGImagePropertyWebPUnclampedDelayTime] ?? webp?[kCGImagePropertyWebPDelayTime]) as? Double
            let delay = interval.flatMap { $0.isFinite && $0 > 0 && $0 < 16778 ? $0 : nil }
            ms += count == 1 ? 1000 : max(1,Int(((delay ?? 1/24) * 1000).rounded()))
            times.append(Double(ms)/1000)
        }
        ends = times
        rate = min(240,max(1,(Double(count)*1000/Double(ms)).rounded()))
    }

    func frame(_ i: Int) throws -> CGImage {
        try Task.checkCancellation()
        guard i >= 0, i < count, let image = CGImageSourceCreateImageAtIndex(source,i,nil) else {
            throw Failure("Cannot read the WebP frame")
        }
        return image
    }
}
