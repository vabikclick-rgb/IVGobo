import Foundation
import WebKit
import Metal
import Accelerate

/// Direct native output or a one-use, frame-local RGBA transfer to WebKit.
@MainActor
final class NativeLayers: NSObject, WKScriptMessageHandlerWithReply, WKURLSchemeHandler {
    struct Request: Decodable {
        let metal: MetalLayer.Input?
        let reality: RealityInput?
    }
    let width, height: Int
    private var device: MTLDevice?
    private var shader: MetalLayer?
    private var world: AnyObject?
    private let inputs = NativeInputs()
    private var fragments = 0, kernels = 0, realityDraws = 0
    var allocatedBytes:Int? { device?.currentAllocatedSize }
    var stats: JSON {
        var result:JSON = ["fragment_passes":fragments, "compute_passes":kernels, "reality_draws":realityDraws,
         "static_textures":inputs.retainedCount, "static_texture_bytes":inputs.retainedBytes,
         "texture_reuses":inputs.reused, "texture_write_ms":inputs.uploadMS,
         "texture_uploads":inputs.uploads, "mesh_uploads":inputs.importedMeshes,
         "upload_bytes":inputs.uploadedBytes, "gpu_snapshots":inputs.snapshots, "peak_input_bytes":inputs.peak]
        if #available(macOS 15.0,*),let layer=world as? RealityLayer {
            result["material_maps_created"]=layer.mapPool.created
            result["material_maps_reused"]=layer.mapPool.reused
            result["material_map_payload_bytes"]=layer.mapPool.retained
        }
        return result
    }
    private var generation = 0
    private var busy = false
    // The worker awaits all appends before starting another frame. Once
    // borrowed by the movie, the shared target must not be drawn into again.
    private var handedOff = false
    private var pending: (URL, Data)?
    var frame: (index: Int, fps: Int)? {
        didSet {
            if frame != nil { handedOff = false }
            pending = nil
            inputs.reset(completed:frame == nil && !busy)
            generation &+= 1
        }
    }

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, frame != nil, !busy else {
            replyHandler(nil,"Render native layers sequentially inside the frame event")
            return
        }
        if let upload = message.body as? [String:Any], let kind = upload["upload"] as? String,
           let shape = upload["shape"] as? [Int] {
            do {
                let url = try inputs.issue(kind,shape:shape,
                    persistent:upload["persistent"] as? Bool == true,
                    striped:upload["striped"] as? Bool == true)
                replyHandler(url,nil)
            }
            catch { replyHandler(nil,String(describing:error)) }
            return
        }
        let request = message.body as? [String:String]
        guard let body = request?["surface"] ?? message.body as? String else {
            replyHandler(nil, "Invalid native surface request")
            return
        }
        let expected = generation
        Task { @MainActor in
            do {
                guard expected == generation else { throw Failure("Expired native frame") }
                if request?["transfer"] == "texture" || request?["transfer"] == "staticTexture" {
                    let surface = try await texture(body)
                    guard expected == generation else { throw Failure("Expired native frame") }
                    replyHandler(try inputs.snapshot(surface,persistent:request?["transfer"] == "staticTexture"),nil)
                } else if request?["transfer"] == "rgba" {
                    guard pending == nil, let url = URL(string:"ivsurface://local/"+UUID().uuidString)
                    else { throw Failure("Await the previous native transfer") }
                    let surface = try await texture(body)
                    guard expected == generation else { throw Failure("Expired native frame") }
                    pending = (url, try Self.rgba(surface))
                    replyHandler(["url":url.absoluteString,"width":width,"height":height],nil)
                } else {
                    guard let frame = try await render(body) else { throw Failure("Missing native frame") }
                    let data = try frame.pngBytes()
                    replyHandler("data:image/png;base64," + data.base64EncodedString(), nil)
                }
            } catch {
                replyHandler(nil, String(String(describing: error).prefix(1600)))
            }
        }
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        // WKURLSchemeTask.request can materialize a full RGBA body. Read it
        // once and drain temporary Foundation objects after each upload.
        autoreleasepool { transfer(task, request:task.request) }
    }

    private func transfer(_ task: WKURLSchemeTask, request: URLRequest) {
        if request.httpMethod == "POST", let url = request.url, frame != nil, !busy,
           let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:[
               "Content-Type":"text/plain","Access-Control-Allow-Origin":"*","Cache-Control":"no-store"]) {
            do {
                let key = try inputs.upload(device:gpu(),url:url,data:request.httpBody)
                task.didReceive(response)
                task.didReceive(Data(key.utf8))
            } catch {
                task.didReceive(response)
                task.didReceive(Data("error: \(error)".utf8))
            }
            task.didFinish()
            return
        }
        guard let (url, data) = pending, request.url == url, request.httpMethod == "GET",
              let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:[
                "Content-Type":"application/octet-stream","Content-Length":String(data.count),
                "Access-Control-Allow-Origin":"*","Cache-Control":"no-store"])
        else { task.didFailWithError(URLError(.resourceUnavailable)); return }
        pending = nil
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        inputs.cancel(task.request.url)
        if pending?.0 == task.request.url { pending = nil }
    }

    private func gpu() throws -> MTLDevice {
        guard let gpu = device ?? MTLCreateSystemDefaultDevice() else { throw Failure("Metal device unavailable") }
        device = gpu
        return gpu
    }

    private static func rgba(_ texture:MTLTexture) throws -> Data {
        let w = texture.width, h = texture.height
        var pixels = Data(count:w*h*4)
        try pixels.withUnsafeMutableBytes { (buffer:UnsafeMutableRawBufferPointer) in
            texture.getBytes(buffer.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
            var src = vImage_Buffer(data:buffer.baseAddress!,height:vImagePixelCount(h),width:vImagePixelCount(w),rowBytes:w*4)
            var dst = src
            guard vImagePermuteChannels_ARGB8888(&src,&dst,[2,1,0,3],vImage_Flags(kvImageDoNotTile)) == kvImageNoError
            else { throw Failure("Native pixel conversion failed") }
        }
        return pixels
    }

    func render(_ body: String, capture: Bool = true, direct: Bool = false) async throws -> RenderedFrame? {
        let surface = try await texture(body)
        if capture && direct && surface.pixelFormat == .bgra8Unorm && surface.storageMode == .shared {
            handedOff = true
            return .metal(surface)
        }
        return capture ? try autoreleasepool { .pixels(try Self.image(surface)) } : nil
    }

    private func texture(_ body: String) async throws -> MTLTexture {
        guard let frame, !busy, !handedOff else { throw Failure("Render native layers sequentially inside the frame event") }
        guard body.utf8.count <= 2 * 1024 * 1024,
              let request = try? JSONDecoder().decode(Request.self, from: Data(body.utf8)),
              (request.metal == nil) != (request.reality == nil) else {
            throw Failure("Invalid Metal or RealityKit layer. Check fields, vector sizes and the 2 MiB request limit.")
        }
        let gpu = try gpu()
        busy = true
        defer { busy = false }
        let texture: MTLTexture
        if let input = request.metal {
            if shader == nil { shader = try MetalLayer(device: gpu, width: width, height: height) }
            guard let shader else { throw Failure("Metal initialization failed") }
            texture = try shader.draw(input,index:frame.index,fps:frame.fps,textures:inputs.textures)
            if let passes = input.passes {
                let count = passes.filter { $0.stage == .compute }.count
                kernels += count
                fragments += passes.count-count
            } else if input.stage == .compute { kernels += 1 }
            else { fragments += 1 }
        } else if #available(macOS 15.0, *), let input = request.reality {
            if world == nil { world = try RealityLayer(device: gpu, width: width, height: height) }
            guard let renderer = world as? RealityLayer else { throw Failure("RealityKit initialization failed") }
            texture = try await renderer.draw(input,fps:frame.fps,inputs:inputs)
            realityDraws += 1
        } else {
            throw Failure("RealityRenderer requires macOS 15 or newer")
        }
        return texture
    }

    static func surface(_ device: MTLDevice, _ width: Int, _ height: Int, srgb: Bool) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: srgb ? .bgra8Unorm_srgb : .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget,.shaderRead,.pixelFormatView]
        if !srgb { descriptor.usage.insert(.shaderWrite) }
        guard let result = device.makeTexture(descriptor: descriptor) else { throw Failure("Cannot allocate Metal output") }
        return result
    }

    nonisolated static func image(_ texture: MTLTexture) throws -> CGImage {
        let w = texture.width, h = texture.height
        var pixels = Data(count: w*h*4)
        pixels.withUnsafeMutableBytes { buffer in
            texture.getBytes(buffer.baseAddress!, bytesPerRow: w*4,
                             from: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0)
        }
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.first.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: w*4, space: space, bitmapInfo: CGBitmapInfo(rawValue: flags),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw Failure("Cannot create native frame") }
        return image
    }
}
