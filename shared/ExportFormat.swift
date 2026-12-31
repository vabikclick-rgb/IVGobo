import Foundation

enum H264Rate {
    // AVVideoAverageBitRateKey expects a positive whole number of bits/sec.
    static let minimum = 0.000001
    static let maximum = Double(Int32.max) / 1_000_000
    static func valid(_ mbps: Double) -> Bool {
        (minimum...maximum).contains(mbps)
    }
    static func automatic(_ width: Int, _ height: Int) -> Int {
        min(50_000_000, max(800_000, width * height * 7))
    }
}

enum ExportFormat: String, Codable, CaseIterable {
    case h264, hevc10, prores422, prores422hq, prores4444, dxv3, webp

    var is422: Bool { self == .prores422 || self == .prores422hq }
    var precision: Bool { self == .hevc10 || is422 || self == .prores4444 }
    var chroma: String { is422 ? "4:2:2" : self == .prores4444 ? "4:4:4" : "4:2:0" }

    var supportsBitrate: Bool { self == .h264 || self == .hevc10 }
    var hasAlpha: Bool { self == .prores4444 || self == .webp }
    var ext: String { self == .webp ? "webp" : supportsBitrate ? "mp4" : "mov" }
    var tag: String {
        switch self {
        case .h264: "avc1"
        case .hevc10: "hvc1"
        case .prores422: "apcn"
        case .prores422hq: "apch"
        case .prores4444: "ap4h"
        case .webp: "WEBP"
        case .dxv3: "DXD3"
        }
    }
    var shortTitle: String {
        switch self {
        case .h264: "H.264 · MP4"
        case .hevc10: "HEVC 10 · MP4"
        case .prores422: "ProRes 422"
        case .prores422hq: "ProRes 422 HQ"
        case .prores4444: "ProRes 4444 + α"
        case .webp: "WebP + α"
        case .dxv3: "DXV3 · MOV"
        }
    }
    var title: String {
        switch self {
        case .h264: "MP4 · H.264"
        case .hevc10: "MP4 · HEVC Main 10"
        case .prores422: "MOV · ProRes 422"
        case .prores422hq: "MOV · ProRes 422 HQ"
        case .prores4444: "MOV · ProRes 4444 + Alpha"
        case .webp: "WebP · Animated + Alpha"
        case .dxv3: "MOV · Resolume DXV3"
        }
    }
    var note: String {
        switch self {
        case .h264: "H.264 with a black background"
        case .hevc10: "10-bit HEVC with BT.709, PQ or HLG"
        case .prores422: "10-bit ProRes 422 with Metal compositing"
        case .prores422hq: "10-bit ProRes 422 HQ with Metal compositing"
        case .prores4444: "Apple ProRes 4444 with premultiplied alpha"
        case .webp: "Looping WebP with alpha, no audio. One frame produces a still image."
        case .dxv3: "Resolume DXV3 • DXT1, no alpha, black background"
        }
    }
    func validationError(width: Int) -> String? {
        guard self == .dxv3 && width % 16 != 0 else { return nil }
        return "DXV3 needs a width divisible by 16. Choose a compatible width such as \(max(16,width / 16 * 16))."
    }
    var cli: [String] { ["--format", rawValue] }
    var metadata: [String: Any] {
        ["format": rawValue, "container": ext, "codecTag": tag, "alpha": hasAlpha, "widthMultiple": self == .dxv3 ? 16 : 2, "heightMultiple": 2, "description":note]
    }
}
