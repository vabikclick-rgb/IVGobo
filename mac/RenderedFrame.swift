import Foundation
import Metal
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import WebKit

enum RenderedFrame {
    case png(Data)
    case pixels(CGImage)
    case metal(MTLTexture)

    func image() throws -> CGImage {
        switch self {
        case .pixels(let image): return image
        case .metal(let texture): return try NativeLayers.image(texture)
        case .png(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw Failure("Invalid PNG from renderer") }
            return image
        }
    }

    func pngBytes() throws -> Data {
        switch self {
        case .png(let data): return data
        case .metal(let texture): return try RenderedFrame.pixels(NativeLayers.image(texture)).pngBytes()
        case .pixels(let image):
            guard let bytes = CFDataCreateMutable(nil, 0),
                  let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
            else { throw Failure("Cannot create native frame") }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw Failure("Cannot encode native frame") }
            return bytes as Data
        }
    }
}

/// One frame at a time. A local WebKit URL scheme carries tightly packed,
/// straight sRGB pixels without sending a PNG string through JavaScriptCore.
@MainActor
final class PixelTransfer: NSObject, WKURLSchemeHandler {
    private let width, height: Int
    private var slots = [String:Data]()
    var layers = 0
    var accepting = false
    init(_ w: Int, _ h: Int) { width = w; height = h }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let request = task.request
        guard let url = request.url, url.host == "local", url.scheme == "ivframe",
              url.path == "/output" || (0..<layers).contains(where:{url.path == "/layer\($0)"}),
              request.httpMethod == "POST", accepting, slots[url.path] == nil,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Access-Control-Allow-Origin":"*", "Content-Type":"text/plain", "Cache-Control":"no-store"])
        else { task.didFailWithError(URLError(.badURL)); return }
        if let body = request.httpBody, body.count == width * height * 4 { slots[url.path] = body }
        task.didReceive(response)
        task.didReceive(Data((slots[url.path] == nil ? "fallback" : "accepted").utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    func reset() { accepting = false; slots.removeAll(); layers = 0 }

    func take(_ slot:String = "/output") throws -> CGImage {
        guard let bytes = slots.removeValue(forKey:slot), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw Failure("Incomplete canvas pixel transfer") }
        return image
    }
}
