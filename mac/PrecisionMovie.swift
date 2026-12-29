import AVFoundation
import CoreGraphics
import Metal
import VideoToolbox

/// The reference video stays in its own 10-bit plane pair. It never goes through
/// WebKit's 8-bit ImageData. The scene provides only the sRGB overlay.
@MainActor
final class PrecisionMovie {
    private static let kernel = """
    #include <metal_stdlib>
    using namespace metal;

    float3 linear709(float3 v) {
        return select(v / 4.5f, pow(max((v + .099f) / 1.099f, 0.f), float3(1.f/.45f)), v >= .081f);
    }
    float3 linearSRGB(float3 v) {
        return select(v / 12.92f, pow((v + .055f) / 1.055f, float3(2.4f)), v > .04045f);
    }
    float3 encode709(float3 v) {
        return select(4.5f*v, 1.099f*pow(max(v,0.f),float3(.45f))-.099f, v >= .018f);
    }
    // Core Video x420 uses the most significant ten bits in each 16-bit word.
    float pack10(float code) { return clamp(round(code),0.f,1023.f)*(64.f/65535.f); }

    kernel void overlay709(texture2d<float,access::read> srcY [[texture(0)]],
                           texture2d<float,access::read> srcUV [[texture(1)]],
                           texture2d<float,access::read> graphic [[texture(2)]],
                           texture2d<float,access::write> dstY [[texture(3)]],
                           texture2d<float,access::write> dstUV [[texture(4)]],
                           constant uint &hasVideo [[buffer(0)]],
                           uint2 block [[thread_position_in_grid]]) {
        if (block.x >= dstUV.get_width() || block.y >= dstUV.get_height()) return;
        float2 uv = hasVideo ? round(srcUV.read(block).rg*(65535.f/64.f)) : float2(512.f);
        float2 c = (uv - 512.f)/896.f;
        float3 chroma = float3(1.5748f*c.y,-.18732427f*c.x-.46812427f*c.y,1.8556f*c.x);
        float2 delta = 0.f;
        for (uint i=0;i<4;i++) {
            uint2 p=block*2+uint2(i&1,i>>1);
            float4 g=graphic.read(p);
            float y=hasVideo ? round(srcY.read(p).r*(65535.f/64.f)) : 64.f;
            if (g.a>0.f) {
                // Linear-light blend, FP16 layer values, FP32 matrix and quantization.
                half3 back=half3(linear709((y-64.f)/876.f + chroma));
                half3 front=half3(linearSRGB(clamp(g.rgb/g.a,0.f,1.f)));
                float3 v=encode709(mix(float3(back),float3(front),g.a));
                float l=dot(v,float3(.2126f,.7152f,.0722f));
                y=64.f+876.f*l;
                delta+=float2((v.b-l)/1.8556f,(v.r-l)/1.5748f)-c;
            }
            dstY.write(float4(pack10(y)),p);
        }
        // Each invocation owns one chroma block. Outside the overlay all
        // three source codes are copied without an RGB round trip.
        uv += (896.f/4.f)*delta;
        dstUV.write(float4(pack10(uv.x),pack10(uv.y),0.f,1.f),block);
    }
    """

    private static let p010 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    private static let color: [String:String] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
    ]
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let overlay: MTLTexture
    private let cache: CVMetalTextureCache
    private let context: CGContext
    private let url: URL
    private let width, height, frames: Int
    private let fps: Int32
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let source: AVURLAsset?
    private var reader: AVAssetReader?
    private var track: AVAssetTrack?
    private var output: AVAssetReaderTrackOutput?
    private var expectedSource: Int?
    private var next = 0
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private(set) var waitSeconds = 0.0
    private(set) var imageSeconds = 0.0
    private(set) var appendSeconds = 0.0
    private(set) var verifySeconds = 0.0
    private(set) var prepareSeconds = 0.0
    private(set) var videoBytes: Int64?

    init(url:URL,width:Int,height:Int,rate:Int,frames:Int,source:URL?,bitrate:Int? = nil) throws {
        guard width > 0, height > 0, width % 2 == 0, height % 2 == 0,
              frames > 0, rate > 0, let fps = Int32(exactly:rate)
        else { throw Failure("HEVC Main 10 requires even dimensions and a positive frame rate") }
        self.url=url
        self.width=width
        self.height=height
        self.frames=frames
        self.fps=fps
        self.source=source.map { AVURLAsset(url:$0,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true,AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue]) }

        var cache: CVMetalTextureCache?
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:width,height:height,mipmapped:false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let device=MTLCreateSystemDefaultDevice(), let queue=device.makeCommandQueue(),
              let overlay=device.makeTexture(descriptor:desc),
              CVMetalTextureCacheCreate(nil,nil,device,nil,&cache) == kCVReturnSuccess, let cache,
              let space=CGColorSpace(name:CGColorSpace.sRGB),
              let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                  space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw Failure("HEVC Main 10 needs Metal and an sRGB overlay surface") }
        self.device=device
        self.queue=queue
        self.overlay=overlay
        self.cache=cache
        self.context=context
        context.setBlendMode(.copy)
        let lib=try device.makeLibrary(source:Self.kernel,options:nil)
        guard let function=lib.makeFunction(name:"overlay709") else { throw Failure("Cannot prepare the precision compositor") }
        pipeline=try device.makeComputePipelineState(function:function)

        writer=try AVAssetWriter(outputURL:url,fileType:.mp4)
        writer.movieTimeScale=fps
        let settings:[String:Any]=[
            AVVideoCodecKey:AVVideoCodecType.hevc,
            AVVideoWidthKey:width, AVVideoHeightKey:height,
            AVVideoColorPropertiesKey:Self.color,
            AVVideoCompressionPropertiesKey:[
                AVVideoProfileLevelKey:kVTProfileLevel_HEVC_Main10_AutoLevel,
                AVVideoAverageBitRateKey:bitrate ?? H264Rate.automatic(width,height),
                AVVideoAllowFrameReorderingKey:false,
                AVVideoExpectedSourceFrameRateKey:rate
            ] as [String:Any]
        ]
        guard writer.canApply(outputSettings:settings,forMediaType:.video) else {
            throw Failure("HEVC Main 10 is unavailable for these settings")
        }
        input=AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        input.mediaTimeScale=fps
        input.expectsMediaDataInRealTime=false
        adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:Self.p010,
            kCVPixelBufferWidthKey as String:width,
            kCVPixelBufferHeightKey as String:height,
            kCVPixelBufferMetalCompatibilityKey as String:true,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]
        ])
        guard writer.canAdd(input) else { throw Failure("Cannot add HEVC Main 10 track") }
        writer.add(input)
        guard writer.startWriting() else { throw issue() }
        writer.startSession(atSourceTime:.zero)
    }

    private func issue() -> Failure {
        Failure("HEVC Main 10 encoding failed. " + (writer.error?.localizedDescription ?? "Check disk space and encoder support."))
    }

    private func validate(_ desc:CMFormatDescription) throws {
        let ext=CMFormatDescriptionGetExtensions(desc) as NSDictionary? ?? [:]
        let size=CMVideoFormatDescriptionGetDimensions(desc)
        guard size.width == width, size.height == height,
              ext[kCMFormatDescriptionExtension_ColorPrimaries] as? String == AVVideoColorPrimaries_ITU_R_709_2,
              ext[kCMFormatDescriptionExtension_TransferFunction] as? String == AVVideoTransferFunction_ITU_R_709_2,
              ext[kCMFormatDescriptionExtension_YCbCrMatrix] as? String == AVVideoYCbCrMatrix_ITU_R_709_2,
              ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool != true,
              (ext[kCMFormatDescriptionExtension_FieldCount] as? Int ?? 1) == 1
        else { throw Failure("Precision video requires progressive, video-range BT.709 SDR at the requested dimensions") }
    }

    private func startReader(_ source: AVURLAsset, index:Int) async throws {
        reader?.cancelReading()
        if track == nil {
            let tracks=try await source.loadTracks(withMediaType:.video)
            guard tracks.count == 1, let video=tracks.first,
                  try await video.load(.preferredTransform).isIdentity,
                  try await video.load(.naturalSize) == CGSize(width:width,height:height),
                  try await video.load(.timeRange).start == .zero,
                  try await video.load(.nominalFrameRate) == Float(fps)
            else { throw Failure("The precision source must have one unrotated video track at matching size and frame rate, starting at zero") }
            let descriptions=try await video.load(.formatDescriptions)
            guard descriptions.count == 1 else { throw Failure("Expected one constant video format") }
            guard let layout=VideoPrecision.layout(descriptions[0]), layout.is420, [8,10].contains(layout.depth)
            else { throw Failure("Use an AVC or HEVC 4:2:0 source with 8-bit or 10-bit samples. Other formats could lose precision.") }
            try validate(descriptions[0])
            track=video
        }
        guard let track else { throw Failure("Missing precision video track") }
        let r=try AVAssetReader(asset:source)
        let o=AVAssetReaderTrackOutput(track:track,outputSettings:[
            kCVPixelBufferPixelFormatTypeKey as String:Self.p010,
            kCVPixelBufferMetalCompatibilityKey as String:true,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]
        ])
        o.alwaysCopiesSampleData=false
        guard r.canAdd(o) else { throw Failure("Cannot decode this video to 10-bit 4:2:0") }
        r.add(o)
        r.timeRange=CMTimeRange(start:CMTime(value:Int64(index),timescale:fps),duration:.positiveInfinity)
        guard r.startReading() else { throw Failure("Cannot start 10-bit decoder. " + (r.error?.localizedDescription ?? "")) }
        output=o
        reader=r
        expectedSource=index
    }

    private func decode(_ index:Int) throws -> CVPixelBuffer? {
        guard source != nil else { return nil }
        guard let sample=output?.copyNextSampleBuffer(),
              sample.presentationTimeStamp == CMTime(value:Int64(index),timescale:fps),
              let buffer=sample.imageBuffer else {
            throw Failure("Cannot match precision video frame \(index). Check frame rate, range and decoder support.")
        }
        expectedSource=index+1
        return buffer
    }

    private func planes(_ pixel:CVPixelBuffer) throws -> [CVMetalTexture] {
        guard CVPixelBufferGetPixelFormatType(pixel) == Self.p010,
              CVPixelBufferGetPlaneCount(pixel)==2,
              CVPixelBufferGetWidth(pixel)==width, CVPixelBufferGetHeight(pixel)==height
        else { throw Failure("10-bit surface format changed") }
        return try [MTLPixelFormat.r16Unorm,.rg16Unorm].enumerated().map { i,format in
            var plane:CVMetalTexture?
            guard CVMetalTextureCacheCreateTextureFromImage(nil,cache,pixel,nil,format,width>>i,height>>i,i,&plane)==kCVReturnSuccess,
                  let plane, CVMetalTextureGetTexture(plane) != nil
            else { throw Failure("Cannot bind the 10-bit surface to Metal") }
            return plane
        }
    }

    private func composite(_ frame:RenderedFrame,sourceIndex:Int) throws -> CVPixelBuffer {
        let image=try frame.image()
        guard image.width==width, image.height==height, let bytes=context.data else { throw Failure("Invalid precision overlay") }
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        overlay.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:bytes,bytesPerRow:context.bytesPerRow)

        let original=try decode(sourceIndex)
        var outputBuffer:CVPixelBuffer?
        guard let pool=adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil,pool,&outputBuffer)==kCVReturnSuccess,
              let result=outputBuffer, let command=queue.makeCommandBuffer(),
              let encoder=command.makeComputeCommandEncoder()
        else { throw issue() }
        let dst=try planes(result)
        let src=try original.map { try planes($0) }
        var hasVideo:UInt32=src == nil ? 0 : 1
        encoder.setComputePipelineState(pipeline)
        // The kernel does not read the input bindings in graphics-only mode.
        encoder.setTexture(src.map { CVMetalTextureGetTexture($0[0]) } ?? overlay,index:0)
        encoder.setTexture(src.map { CVMetalTextureGetTexture($0[1]) } ?? overlay,index:1)
        encoder.setTexture(overlay,index:2)
        encoder.setTexture(CVMetalTextureGetTexture(dst[0]),index:3)
        encoder.setTexture(CVMetalTextureGetTexture(dst[1]),index:4)
        encoder.setBytes(&hasVideo,length:4,index:0)
        let group=MTLSize(width:8,height:8,depth:1)
        encoder.dispatchThreadgroups(MTLSize(width:(width+15)/16,height:(height+15)/16,depth:1),threadsPerThreadgroup:group)
        encoder.endEncoding()
        withExtendedLifetime((original,src,dst)) {
            command.commit()
            command.waitUntilCompleted()
        }
        guard command.status == .completed else { throw Failure("Metal 10-bit compositing failed") }
        CVBufferSetAttachment(result,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_ITU_R_709_2,.shouldPropagate)
        CVBufferSetAttachment(result,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_ITU_R_709_2,.shouldPropagate)
        CVBufferSetAttachment(result,kCVImageBufferYCbCrMatrixKey,kCVImageBufferYCbCrMatrix_ITU_R_709_2,.shouldPropagate)
        return result
    }

    func append(_ frame:RenderedFrame,sourceIndex:Int) async throws {
        guard next < frames, sourceIndex >= 0 else { throw Failure("Unexpected precision frame") }
        let start=now
        if let source, expectedSource != sourceIndex { try await startReader(source,index:sourceIndex) }
        let wait=now
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw issue() }
            try await Task.sleep(nanoseconds:2_000_000)
        }
        try Task.checkCancellation()
        let ready=now
        waitSeconds+=ready-wait
        try autoreleasepool {
            let buffer=try composite(frame,sourceIndex:sourceIndex)
            let converted=now
            imageSeconds+=wait-start
            prepareSeconds+=converted-ready
            let pts=CMTime(value:Int64(next),timescale:fps)
            if frames == 1 {
                let timing=CMSampleTimingInfo(duration:CMTime(value:1,timescale:fps),presentationTimeStamp:pts,decodeTimeStamp:.invalid)
                let desc=try CMVideoFormatDescription(imageBuffer:buffer)
                let sample=try CMSampleBuffer(imageBuffer:buffer,formatDescription:desc,sampleTiming:timing)
                guard input.append(sample) else { throw issue() }
            } else if !adaptor.append(buffer,withPresentationTime:pts) { throw issue() }
            next+=1
            // Worker reports submit time as append minus preparation.
            appendSeconds+=now-ready
        }
    }

    func finish() async throws {
        reader?.cancelReading()
        guard next == frames else { throw Failure("Incomplete HEVC Main 10 export") }
        let end=CMTime(value:Int64(next),timescale:fps)
        writer.endSession(atSourceTime:end)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw issue() }
        let start=now
        defer { verifySeconds=now-start }
        let asset=AVURLAsset(url:url)
        guard let track=try await asset.loadTracks(withMediaType:.video).first,
              let desc=try await track.load(.formatDescriptions).first,
              desc.mediaSubType == .hevc, try await asset.load(.duration)==end
        else { throw Failure("Expected an hvc1 MP4 with the requested duration") }
        try validate(desc)
        let ext=CMFormatDescriptionGetExtensions(desc) as NSDictionary? ?? [:]
        // ISO/IEC 14496-15 HEVCDecoderConfigurationRecord: Main 10 profile,
        // 4:2:0, bitDepthLumaMinus8 and bitDepthChromaMinus8. Never publish Main 8.
        guard let atoms=ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? NSDictionary,
              let hvcc=atoms["hvcC"] as? Data, hvcc.count>=23, hvcc[0]==1,
              hvcc[1]&31==2, hvcc[16]&3==1, hvcc[17]&7==2, hvcc[18]&7==2
        else { throw Failure("The encoder did not deliver HEVC Main 10 with 10-bit luma and chroma") }
        videoBytes=try? await track.load(.totalSampleDataLength)
    }

    func cancel() {
        reader?.cancelReading()
        if writer.status == .writing { writer.cancelWriting() }
    }
}
