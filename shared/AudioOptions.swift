import Foundation

// Times are in seconds on the same absolute clock as video frames. A positive
// offset delays the start of the source, a negative offset skips its head.
enum AudioOptions {
    struct Track {
        let file: String
        let track: Int
        let gain: Double
        let offset: Double
    }

    static func parse(_ value: Any?, media: [String]) throws -> [Track] {
        guard let value else { return [] }
        guard let rows = value as? [JSON], rows.count <= 16 else {
            throw Failure("Use up to 16 audio tracks")
        }
        return try rows.map { row in
            func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) throws -> Double {
                guard let n = (row[key] ?? fallback) as? NSNumber,
                      CFGetTypeID(n) != CFBooleanGetTypeID(), range.contains(n.doubleValue) else {
                    throw Failure("Invalid audio \(key), expected \(range.lowerBound)...\(range.upperBound)")
                }
                return n.doubleValue
            }
            guard row.keys.allSatisfy({ ["file","track","gain","offset"].contains($0) }),
                  let name = row["file"] as? String, media.contains(name),
                  let kind = LocalMedia.kind(name), kind == "audio" || kind == "video",
                  let track = integer(row["track"] ?? 0), (0...255).contains(track) else {
                throw Failure("Each audio entry needs a declared media file and an optional zero-based track, gain and offset")
            }
            try LocalMedia.validate(name)
            return Track(file:name,track:track,gain:try number("gain",1,0...4),
                         offset:try number("offset",0,-86400...86400))
        }
    }
}
