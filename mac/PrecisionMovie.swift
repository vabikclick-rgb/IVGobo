import AVFoundation
import CoreGraphics
import Metal
import VideoToolbox

/// Metal combines the native plate with a separate sRGB graphics layer.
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

    // Light is relative to graphics white. PQ uses 203 nits. HLG uses 75% signal.
    float3 decode(float3 v, uint mode) {
        if (!mode) return linear709(v);
        v = max(0.f,v);
        if (mode == 1) {
            float3 p=pow(v,float3(32.f/2523.f));
            return (10000.f/203.f)*pow(max(0.f,p-.8359375f)/max(1e-6f,18.8515625f-18.6875f*p),float3(16384.f/2610.f));
        }
        return select(v*v/3.f,(exp((v-.55991073f)/.17883277f)+.28466892f)/12.f,v>.5f)/.26496256f;
    }
    float3 encode(float3 v,uint mode) {
        if (!mode) return encode709(v);
        v=max(0.f,v);
        if (mode == 1) {
            float3 p=pow(v*(203.f/10000.f),float3(2610.f/16384.f));
            return pow((.8359375f+18.8515625f*p)/(1.f+18.6875f*p),float3(2523.f/32.f));
        }
        v*=.26496256f;
        return select(sqrt(3.f*v),.17883277f*log(max(1e-6f,12.f*v-.28466892f))+.55991073f,v>1.f/12.f);
    }
    float3 graphicLight(float4 g, uint mode) {
        float3 v=linearSRGB(clamp(g.rgb/max(g.a,1e-6f),0.f,1.f));
        if (!mode) return v;
        return float3(dot(v,float3(.627404f,.329283f,.043313f)),
                      dot(v,float3(.069097f,.919540f,.011363f)),
                      dot(v,float3(.016392f,.088013f,.895595f)));
    }
    float3 cubeLookup(float3 v,device const float4 *cube,uint n) {
        float3 p=clamp(v,0.f,1.f)*float(n-1);
        uint3 cell=min(uint3(p),uint3(n-2));
        float3 f=p-float3(cell);
        uint j=cell.x+n*(cell.y+n*cell.z);
        // Tetrahedra share the neutral diagonal. Sort fractional channels
        // and carry their strides to visit just the four enclosing vertices.
        uint3 stride=uint3(1,n,n*n);
        if(f.x<f.y) { f.xy=f.yx; stride.xy=stride.yx; }
        if(f.y<f.z) { f.yz=f.zy; stride.yz=stride.zy; }
        if(f.x<f.y) { f.xy=f.yx; stride.xy=stride.yx; }
        return cube[j].xyz*(1.f-f.x)+cube[j+stride.x].xyz*(f.x-f.y)
             +cube[j+stride.x+stride.y].xyz*(f.y-f.z)+cube[j+1+n+n*n].xyz*f.z;
    }
    // One invocation owns the whole destination chroma sample. Keep original
    // luma and chroma codes outside graphics unless a transform is requested.
    kernel void overlay709(texture2d<float,access::read> srcY [[texture(0)]],
                           texture2d<float,access::read> srcUV [[texture(1)]],
                           texture2d<float,access::read> graphic [[texture(2)]],
                           texture2d<float,access::write> dstY [[texture(3)]],
                           texture2d<float,access::write> dstUV [[texture(4)]],
                           constant uint4 &flags [[buffer(0)]],
                           device const float4 *cube [[buffer(1)]],
                           uint2 block [[thread_position_in_grid]]) {
        uint kind=flags.x & 7, mode=flags.y, n=flags.z;
        bool straight=(flags.x & 8)!=0, srgb=(flags.x & 16)!=0;
        bool packed=flags.w==3;
        uint2 size=uint2(packed?1:2,flags.w==1?2:1);
        if(any(block*size>=uint2(dstY.get_width(),dstY.get_height()))) return;
        float3 weights = mode ? float3(.2627f,.678f,.0593f) : float3(.2126f,.7152f,.0722f);
        float2 scales=2.f*(1.f-weights.br);
        float2 sum=0.f;
        for (uint i=0;i<size.x*size.y;i++) {
            uint2 p=block*size+uint2(i%size.x,i/size.x);
            float4 g=graphic.read(p);
            float y=0.f, alpha=packed?0.f:1.f;
            float2 c=0.f;
            if(kind==1 || kind==4) {
                uint2 uvp=p/uint2(srcY.get_width()/srcUV.get_width(),srcY.get_height()/srcUV.get_height());
                y=(round(srcY.read(p).r*(65535.f/64.f))-(kind==4?0.f:64.f))/(kind==4?1023.f:876.f);
                c=(round(srcUV.read(uvp).rg*(65535.f/64.f))-512.f)/(kind==4?1023.f:896.f);
                alpha=1.f;
            } else if(kind==2) {
                float4 q=srcY.read(p)*65535.f;
                alpha=q.x/65535.f;
                y=(q.y-4096.f)/56064.f;
                c=(q.zw-32768.f)/57344.f;
            }
            if(g.a>0.f || n>0 || kind==3 || straight || srgb) {
                float3 back=0.f;
                if(kind==3) {
                    float4 still=srcY.read(p);
                    alpha=still.a;
                    back=graphicLight(still,mode)*alpha;
                } else if(kind!=0) {
                    float2 br=y+scales*c;
                    float3 v=float3(br.y,(y-dot(br,weights.br))/weights.g,br.x);
                    if(kind==2 && !straight) v=alpha>0.f ? v/alpha : float3(0.f);
                    if(n>0) v=cubeLookup(v,cube,n);
                    back=(srgb ? linearSRGB(max(v,0.f)) : decode(v,mode))*alpha;
                }
                float3 light=back*(1.f-g.a)+graphicLight(g,mode)*g.a;
                alpha=g.a+alpha*(1.f-g.a);
                // Encode straight light, then premultiply in the stored
                // transfer function. This also works for translucent HDR.
                float3 v=packed ? (alpha>0.f ? encode(light/alpha,mode)*alpha : float3(0.f))
                                : encode(light,mode);
                y=dot(v,weights);
                c=(v.br-y)/scales;
            }
            if(packed) {
                dstY.write(float4(alpha,(4096.f+56064.f*y)/65535.f,(32768.f+57344.f*c)/65535.f),p);
            } else {
                dstY.write(float4(pack10(64.f+876.f*y)),p);
                sum+=c;
            }
        }
        if(!packed) {
            float2 uv=512.f+896.f*sum/float(size.x*size.y);
            dstUV.write(float4(pack10(uv.x),pack10(uv.y),0.f,1.f),block);
        }
    }
    """

    private let pixelType: OSType
    private var decodedType: OSType = 0
    private var fullRange=false
    private var sourceSRGB=false
    private var sourceStraight=false
    private var alphaReference:(index:Int64,plane:Data)?
    private let codec: AVVideoCodecType
    private let mode, chroma: UInt32
    private let color: [String:String]
    private let still: MTLTexture?
    private let lut: MTLBuffer
    private let side: UInt32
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

    init(url:URL,width:Int,height:Int,rate:Int,frames:Int,source:URL?,bitrate:Int? = nil,format:ExportFormat = .hevc10,transfer:String = "bt709",cube:InputCube? = nil) throws {
        guard width > 0, height > 0, width % 2 == 0, height % 2 == 0,
              frames > 0, rate > 0, let fps = Int32(exactly:rate)
        else { throw Failure("Precision video requires even dimensions and a positive frame rate") }
        self.url=url
        self.width=width
        self.height=height
        self.frames=frames
        self.fps=fps
        codec = format == .hevc10 ? .hevc : format == .prores422 ? .proRes422 :
            format == .prores422hq ? .proRes422HQ : .proRes4444
        chroma = format == .hevc10 ? 1 : format.is422 ? 2 : 3
        pixelType = format == .hevc10 ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange :
            format.is422 ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_4444AYpCbCr16
        mode = transfer=="pq" ? 1 : transfer=="hlg" ? 2 : 0
        color = [
            AVVideoColorPrimariesKey:mode==0 ? AVVideoColorPrimaries_ITU_R_709_2 : AVVideoColorPrimaries_ITU_R_2020,
            AVVideoTransferFunctionKey:mode==0 ? AVVideoTransferFunction_ITU_R_709_2 :
                mode==1 ? AVVideoTransferFunction_SMPTE_ST_2084_PQ : AVVideoTransferFunction_ITU_R_2100_HLG,
            AVVideoYCbCrMatrixKey:mode==0 ? AVVideoYCbCrMatrix_ITU_R_709_2 : AVVideoYCbCrMatrix_ITU_R_2020
        ]
        let image = source.flatMap { LocalMedia.kind($0.lastPathComponent)=="image" ? $0 : nil }
        self.source=image != nil ? nil : source.map { AVURLAsset(url:$0,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true,AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue]) }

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
        else { throw Failure("Precision video needs Metal and an sRGB overlay surface") }
        still=try image.map { try PrecisionInput.still($0,device:device,width:width,height:height) }
        side=UInt32(cube?.side ?? 0)
        let values=cube?.rgb ?? [SIMD4<Float>.zero]
        guard let buffer=values.withUnsafeBytes({ data in
            device.makeBuffer(bytes:data.baseAddress!,length:data.count,options:.storageModeShared)
        }) else { throw Failure("Cannot prepare input LUT") }
        lut=buffer
        self.device=device
        self.queue=queue
        self.overlay=overlay
        self.cache=cache
        self.context=context
        context.setBlendMode(.copy)
        let lib=try device.makeLibrary(source:Self.kernel,options:nil)
        guard let function=lib.makeFunction(name:"overlay709") else { throw Failure("Cannot prepare the precision compositor") }
        pipeline=try device.makeComputePipelineState(function:function)

        writer=try AVAssetWriter(outputURL:url,fileType:format == .hevc10 ? .mp4 : .mov)
        writer.movieTimeScale=fps
        var settings:[String:Any]=[
            AVVideoCodecKey:codec, AVVideoWidthKey:width, AVVideoHeightKey:height,
            AVVideoColorPropertiesKey:color
        ]
        if format == .hevc10 {
            settings[AVVideoCompressionPropertiesKey]=[
                AVVideoProfileLevelKey:kVTProfileLevel_HEVC_Main10_AutoLevel,
                AVVideoAverageBitRateKey:bitrate ?? H264Rate.automatic(width,height),
                AVVideoAllowFrameReorderingKey:false,
                AVVideoExpectedSourceFrameRateKey:rate
            ] as [String:Any]
        }
        guard writer.canApply(outputSettings:settings,forMediaType:.video) else {
            throw Failure("Encoder unavailable for these settings")
        }
        input=AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        input.mediaTimeScale=fps
        input.expectsMediaDataInRealTime=false
        adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:pixelType,
            kCVPixelBufferWidthKey as String:width,
            kCVPixelBufferHeightKey as String:height,
            kCVPixelBufferMetalCompatibilityKey as String:true,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]
        ])
        guard writer.canAdd(input) else { throw Failure("Cannot add precision video track") }
        writer.add(input)
        guard writer.startWriting() else { throw issue() }
        writer.startSession(atSourceTime:.zero)
    }

    private func issue() -> Failure {
        Failure("Precision encoding failed. " + (writer.error?.localizedDescription ?? "Check disk space and encoder support."))
    }

    private func validate(_ desc:CMFormatDescription, input:Bool = false) throws {
        let ext=CMFormatDescriptionGetExtensions(desc) as NSDictionary? ?? [:]
        let size=CMVideoFormatDescriptionGetDimensions(desc)
        guard size.width == width, size.height == height,
              (ext[kCMFormatDescriptionExtension_FieldCount] as? Int ?? 1) == 1
        else { throw Failure("Expected progressive video matching the render dimensions") }
        if input {
            sourceStraight = ext[kCMFormatDescriptionExtension_AlphaChannelMode] as? String == (kCMFormatDescriptionAlphaChannelMode_StraightAlpha as String)
        }
        if input && side > 0 {
            let matrix=ext[kCMFormatDescriptionExtension_YCbCrMatrix] as? String
            guard matrix == nil || matrix == AVVideoYCbCrMatrix_ITU_R_709_2
            else { throw Failure("Camera LUT input requires a BT.709 YCbCr matrix") }
            return
        }
        let tr=ext[kCMFormatDescriptionExtension_TransferFunction] as? String
        if input {
            sourceSRGB = mode==0 && tr == AVVideoTransferFunction_IEC_sRGB
        }
        guard ext[kCMFormatDescriptionExtension_ColorPrimaries] as? String == color[AVVideoColorPrimariesKey],
              tr == color[AVVideoTransferFunctionKey] || (input && sourceSRGB),
              ext[kCMFormatDescriptionExtension_YCbCrMatrix] as? String == color[AVVideoYCbCrMatrixKey],
              input || ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool != true
        else { throw Failure("Color mismatch. Match BT.709 SDR, BT.2020 PQ or HLG, or provide an input LUT for Log footage.") }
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
            guard let layout=VideoPrecision.layout(descriptions[0]), layout.chroma >= 1,
                  layout.chroma <= Int(chroma), layout.depth <= (chroma==3 ? 12 : 10)
            else { throw Failure("Match source precision. Choose ProRes 422 or 422 HQ for 4:2:2 and ProRes 4444 for 4:4:4.") }
            try validate(descriptions[0],input:true)
            let ext=CMFormatDescriptionGetExtensions(descriptions[0]) as NSDictionary? ?? [:]
            fullRange=ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool == true
            if layout.depth>10 {
                guard !fullRange else { throw Failure("Unsupported full-range precision input") }
                decodedType=kCVPixelFormatType_4444AYpCbCr16
            } else if layout.chroma==3 {
                decodedType=fullRange ? kCVPixelFormatType_444YpCbCr10BiPlanarFullRange : kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
            } else if layout.chroma==2 {
                decodedType=fullRange ? kCVPixelFormatType_422YpCbCr10BiPlanarFullRange : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
            } else {
                decodedType=fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            }
            track=video
        }
        guard let track else { throw Failure("Missing precision video track") }
        let r=try AVAssetReader(asset:source)
        let o=AVAssetReaderTrackOutput(track:track,outputSettings:[
            kCVPixelBufferPixelFormatTypeKey as String:decodedType,
            kCVPixelBufferMetalCompatibilityKey as String:true,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]
        ])
        o.alwaysCopiesSampleData=false
        guard r.canAdd(o) else { throw Failure("Cannot decode the requested pixel format") }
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

    private func planes(_ pixel:CVPixelBuffer, input:Bool=false) throws -> [CVMetalTexture] {
        let pixelType=input ? decodedType : self.pixelType
        let packed=pixelType==kCVPixelFormatType_4444AYpCbCr16
        guard CVPixelBufferGetPixelFormatType(pixel) == pixelType,
              CVPixelBufferGetPlaneCount(pixel) == (packed ? 0 : 2),
              CVPixelBufferGetWidth(pixel)==width, CVPixelBufferGetHeight(pixel)==height
        else { throw Failure("Precision surface format changed") }
        let formats:[MTLPixelFormat] = packed ? [.rgba16Unorm] : [.r16Unorm,.rg16Unorm]
        return try formats.enumerated().map { i,format in
            var plane:CVMetalTexture?
            let w = packed ? width : CVPixelBufferGetWidthOfPlane(pixel,i)
            let h = packed ? height : CVPixelBufferGetHeightOfPlane(pixel,i)
            guard CVMetalTextureCacheCreateTextureFromImage(nil,cache,pixel,nil,format,w,h,i,&plane)==kCVReturnSuccess,
                  let plane, CVMetalTextureGetTexture(plane) != nil
            else { throw Failure("Cannot bind this video surface to Metal") }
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
        let src=try original.map { try planes($0,input:true) }
        var flags=SIMD4<UInt32>(still != nil ? 3 : src == nil ? 0 : decodedType == kCVPixelFormatType_4444AYpCbCr16 ? 2 : fullRange ? 4 : 1,mode,side,chroma)
        if flags.x == 2, let original {
            let attachment = CVBufferCopyAttachment(original,kCVImageBufferAlphaChannelModeKey,nil) as? String
            if attachment.map({ $0 == (kCVImageBufferAlphaChannelMode_StraightAlpha as String) }) ?? sourceStraight {
                flags.x |= 8
            }
        }
        if sourceSRGB { flags.x |= 16 }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(still ?? src.flatMap { CVMetalTextureGetTexture($0[0]) } ?? overlay,index:0)
        encoder.setTexture(src.flatMap { CVMetalTextureGetTexture($0.last!) } ?? overlay,index:1)
        encoder.setTexture(overlay,index:2)
        encoder.setTexture(CVMetalTextureGetTexture(dst[0]),index:3)
        encoder.setTexture(CVMetalTextureGetTexture(dst.last!),index:4)
        encoder.setBytes(&flags,length:16,index:0)
        encoder.setBuffer(lut,offset:0,index:1)
        let group=MTLSize(width:8,height:8,depth:1)
        let w=chroma==3 ? width : width/2, h=chroma==1 ? height/2 : height
        encoder.dispatchThreadgroups(MTLSize(width:(w+7)/8,height:(h+7)/8,depth:1),threadsPerThreadgroup:group)
        encoder.endEncoding()
        withExtendedLifetime((original,src,dst)) {
            command.commit()
            command.waitUntilCompleted()
        }
        guard command.status == .completed else { throw Failure("Metal 10-bit compositing failed") }
        CVBufferSetAttachment(result,kCVImageBufferColorPrimariesKey,color[AVVideoColorPrimariesKey]! as CFString,.shouldPropagate)
        CVBufferSetAttachment(result,kCVImageBufferTransferFunctionKey,color[AVVideoTransferFunctionKey]! as CFString,.shouldPropagate)
        CVBufferSetAttachment(result,kCVImageBufferYCbCrMatrixKey,color[AVVideoYCbCrMatrixKey]! as CFString,.shouldPropagate)
        if chroma == 3 {
            CVBufferSetAttachment(result,kCVImageBufferAlphaChannelModeKey,
                                  kCVImageBufferAlphaChannelMode_PremultipliedAlpha,.shouldPropagate)
            if alphaReference == nil {
                guard CVPixelBufferLockBaseAddress(result,.readOnly)==kCVReturnSuccess else { throw issue() }
                defer { CVPixelBufferUnlockBaseAddress(result,.readOnly) }
                guard let words=CVPixelBufferGetBaseAddress(result)?.assumingMemoryBound(to:UInt16.self)
                else { throw issue() }
                let stride=CVPixelBufferGetBytesPerRow(result)/2
                if (0..<height).contains(where:{ y in
                    (0..<width).contains { x in words[y*stride+x*4] < 65535 }
                }) {
                    var plane=Data(count:width*height)
                    plane.withUnsafeMutableBytes { (out:UnsafeMutableRawBufferPointer) in
                        for y in 0..<height {
                            for x in 0..<width { out[y*width+x]=UInt8((Int(words[y*stride+x*4])+128)/257) }
                        }
                    }
                    alphaReference=(Int64(next),plane)
                }
            }
        }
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
        guard next == frames else { throw Failure("Incomplete precision export") }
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
              desc.mediaSubType.rawValue == CMVideoCodecType(codec.rawValue.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }), try await asset.load(.duration)==end
        else { throw Failure("Video codec or duration changed during export") }
        try validate(desc)
        if chroma == 3 {
            try SystemMovie.verifyAlpha(alphaReference,asset:asset,track:track,width:width,height:height,fps:fps)
        }
        if chroma != 1 {
            guard VideoPrecision.layout(desc)?.chroma == Int(chroma) else { throw Failure("ProRes chroma mismatch") }
            videoBytes=try? await track.load(.totalSampleDataLength)
            return
        }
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
