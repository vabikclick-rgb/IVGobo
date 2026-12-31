import WebKit
import AVFoundation
import ImageIO
import Accelerate
import UniformTypeIdentifiers

@MainActor
final class MediaBridge: NSObject, WKScriptMessageHandlerWithReply, WKURLSchemeHandler {
    let directory:URL?
    let revisions:[String:String]
    private var readers=[String:AudioAnalysis]()
    var allow8Bit=false
    var underlay:String?
    private(set) var underlayReadAsImage=false
    private var videos=[String:AVAssetImageGenerator]()
    private var active=0
    private var pending=[URL:Data]()
    private(set) var transfers=0, bytesSent=0
    private(set) var preparationSeconds=0.0

    // A one-use URL carries a tightly packed sRGB pixel buffer. This avoids
    // PNG compression, Base64 and a second image decode on every video frame.
    private func raster(_ image:CGImage) throws -> URL {
        let start=ProcessInfo.processInfo.systemUptime
        let w=image.width,h=image.height
        let length=w*h*4
        guard pending.count<8, pending.values.reduce(length,{$0+$1.count}) <= 128<<20,
              let space=CGColorSpace(name:CGColorSpace.sRGB),
              let url=URL(string:"ivmedia://local/"+UUID().uuidString)
        else { throw Failure("Await outstanding media requests") }
        var rgba=Data(count:length)
        try rgba.withUnsafeMutableBytes { (ptr:UnsafeMutableRawBufferPointer) in
            guard let base=ptr.baseAddress, let context=CGContext(data:base,width:w,height:h,
                bitsPerComponent:8,bytesPerRow:w*4,space:space,
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { throw Failure("Cannot prepare input pixels") }
            context.setBlendMode(.copy)
            context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
            switch image.alphaInfo {
            case .none,.noneSkipLast,.noneSkipFirst: break
            default:
                var input=vImage_Buffer(data:base,height:vImagePixelCount(h),width:vImagePixelCount(w),rowBytes:w*4)
                var output=input
                guard vImageUnpremultiplyData_RGBA8888(&input,&output,vImage_Flags(kvImageDoNotTile))==kvImageNoError
                else { throw Failure("Cannot restore input alpha") }
            }
        }
        pending[url]=rgba
        preparationSeconds+=ProcessInfo.processInfo.systemUptime-start
        return url
    }

    func webView(_ webView:WKWebView,start task:WKURLSchemeTask) {
        guard task.request.httpMethod=="GET",let url=task.request.url,
              let data=pending.removeValue(forKey:url),
              let response=HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",
                  headerFields:["Access-Control-Allow-Origin":"*","Cache-Control":"no-store",
                                "Content-Type":"application/octet-stream","Content-Length":String(data.count)])
        else { task.didFailWithError(URLError(.badURL)); return }
        transfers+=1
        bytesSent+=data.count
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }
    func webView(_ webView:WKWebView,stop task:WKURLSchemeTask) {
        if let url=task.request.url { pending.removeValue(forKey:url) }
    }

    init(directory:URL?, revisions:[String:String]) {
        self.directory=directory
        self.revisions=revisions
    }

    func userContentController(_ controller:WKUserContentController, didReceive message:WKScriptMessage,
                               replyHandler:@escaping (Any?,String?)->Void) {
        guard message.frameInfo.isMainFrame, let dir=directory, let args=message.body as? JSON,
              let name=args["file"] as? String, let revision=revisions[name], active<8 else {
            replyHandler(nil,"Select this local input in media and await outstanding requests.")
            return
        }
        active+=1
        Task { @MainActor in
            defer { active-=1 }
            do {
                let url=dir.appendingPathComponent(name)
                guard try LocalMedia.stamp(url)==revision, let kind=LocalMedia.kind(name),
                      kind==args["kind"] as? String else { throw Failure("Unexpected media type or file changed") }
                if kind == "font" || kind == "lut" {
                    let start = ProcessInfo.processInfo.systemUptime
                    let data = try LocalMedia.resource(url,kind:kind,revision:revision)
                    guard pending.count < 8, pending.values.reduce(data.count,{$0+$1.count}) <= 128<<20,
                          let token = URL(string:"ivmedia://local/"+UUID().uuidString)
                    else { throw Failure("Await outstanding media requests") }
                    pending[token] = data
                    preparationSeconds += ProcessInfo.processInfo.systemUptime - start
                    replyHandler(["url":token.absoluteString],nil)
                    return
                }
                guard let seconds=args["time"] as? Double, seconds.isFinite, (0...8640000).contains(seconds)
                else { throw Failure("Invalid media time") }
                if kind=="audio" {
                    let reader=try readers[name] ?? AudioAnalysis(url)
                    readers[name]=reader
                    guard let n=integer(args["samples"]),let bands=integer(args["bands"]) else { throw Failure("Expected integer samples and bands") }
                    replyHandler(try reader.measure(time:seconds,size:n,bands:bands),nil)
                    return
                }
                let image:CGImage
                var actual=0.0
                if kind=="image" {
                    if name == underlay { underlayReadAsImage = true }
                    guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
                          let type=CGImageSourceGetType(source) as String?,
                          [UTType.png,.jpeg,.heic,.heif,.tiff].contains(where:{ $0.identifier==type }),
                          let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                          let width=props[kCGImagePropertyPixelWidth] as? Int,
                          let height=props[kCGImagePropertyPixelHeight] as? Int,
                          (1...8192).contains(width), (1...8192).contains(height), width*height<=16_777_216,
                          let decoded=CGImageSourceCreateThumbnailAtIndex(source,0,[
                            kCGImageSourceCreateThumbnailFromImageAlways:true,
                            kCGImageSourceCreateThumbnailWithTransform:true,
                            kCGImageSourceThumbnailMaxPixelSize:max(width,height)] as CFDictionary)
                    else { throw Failure("Unsupported image or image too large") }
                    image=decoded
                } else {
                    if videos[name]==nil {
                        // Reject playlists and other documents disguised as local movies.
                        let stream=try FileHandle(forReadingFrom:url)
                        defer { try? stream.close() }
                        guard let header=try stream.read(upToCount:8),header.count==8,
                              ["ftyp","moov","wide","mdat","free","skip","pnot"].contains(String(decoding:header.suffix(4),as:UTF8.self))
                        else { throw Failure("Expected a local movie container") }
                        let asset=AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
                        guard name != underlay else { throw Failure("The underlay is already composited by Metal. Draw only the overlay.") }
                        if !allow8Bit {
                            let tracks=try await asset.loadTracks(withMediaType:.video)
                            guard tracks.count==1 else { throw Failure("Choose a single video track for videoFrame") }
                            let formats=try await tracks[0].load(.formatDescriptions)
                            guard !formats.isEmpty, !formats.contains(where:VideoPrecision.needsConsent) else {
                                throw Failure("videoFrame uses 8-bit sRGB. For 10-bit BT.709 use a transparent scene and underlay, or explicitly set allow_8bit for a reduced-precision render.")
                            }
                        }
                        let generator=AVAssetImageGenerator(asset:asset)
                        generator.appliesPreferredTrackTransform=true
                        generator.requestedTimeToleranceAfter = .zero
                        generator.requestedTimeToleranceBefore = .zero
                        generator.maximumSize=CGSize(width:8192,height:8192)
                        videos[name]=generator
                    }
                    let requested=CMTime(seconds:seconds,preferredTimescale:60_000_000)
                    let result=try await videos[name]!.image(at:requested)
                    image=result.image
                    actual=result.actualTime.seconds
                    guard actual.isFinite, image.width*image.height<=16_777_216 else { throw Failure("Unsupported video frame size or time") }
                }
                let pixelURL=try raster(image)
                replyHandler(["url":pixelURL.absoluteString,"width":image.width,"height":image.height,"time":actual],nil)
            } catch {
                replyHandler(nil,"Media \(name): \(error)")
            }
        }
    }
}
