import AVFoundation
import Metal
import Accelerate
import CoreGraphics
import ImageIO

/// One decoded frame in flight. The launcher and batch coordinator own publication.
@MainActor
final class Movie {
    private let precision: PrecisionMovie?
    private let system: SystemMovie?
    private let webp: WebPWriter?
    private let dxv: DXVWriter?
    private let width, height: Int
    private(set) var waitSeconds = 0.0
    private(set) var imageSeconds = 0.0
    private(set) var appendSeconds = 0.0
    private let fixedBytes: Int64?
    var videoBytes: Int64? { precision?.videoBytes ?? system?.videoBytes ?? webp?.bytes ?? fixedBytes }
    var verifySeconds: Double { precision?.verifySeconds ?? system?.verifySeconds ?? 0 }
    var prepareSeconds: Double { precision?.prepareSeconds ?? system?.prepareSeconds ?? 0 }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(url:URL,width:Int,height:Int,rate:Int,frames:Int,format:ExportFormat,bitrate:Int? = nil,source:URL? = nil,transfer:String = "bt709",native4444:Bool = false,cube:InputCube? = nil) throws {
        self.width = width
        self.height = height
        let layout = DXVLayout(width:width,height:height,fps:rate,frames:frames)
        fixedBytes = format == .dxv3 ? Int64(layout.sampleBytes) * Int64(frames) : nil
        let folder = url.deletingLastPathComponent()
        let available = try folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
        // Only DXV3 has a fixed size. For variable-rate codecs reject an
        // impossible sample count and let AVAssetWriter report actual I/O failures.
        let minimum = format == .dxv3 ? layout.header.count + layout.sampleBytes * frames : frames
        if let available, available < minimum {
            throw Failure("Not enough disk space for this export. Need at least \(minimum) bytes.")
        }
        precision = (format == .hevc10 || format.is422 || (native4444 && format == .prores4444) || source != nil || transfer != "bt709") ? try PrecisionMovie(url:url,width:width,height:height,rate:rate,
            frames:frames,source:source,bitrate:bitrate,format:format,transfer:transfer,cube:cube) : nil
        webp = format == .webp ? try WebPWriter(url:url,width:width,height:height,fps:rate,total:frames) : nil
        if precision != nil || webp != nil {
            dxv=nil
            system=nil
        } else if format == .dxv3 {
            dxv = try DXVWriter(url:url,layout:layout)
            system = nil
        } else {
            system = try SystemMovie(url:url,width:width,height:height,rate:rate,alpha:format == .prores4444,frames:frames,bitrate:bitrate)
            dxv = nil
        }
    }

    func append(_ frame:RenderedFrame,sourceIndex:Int = 0) async throws {
        if let precision {
            try await precision.append(frame,sourceIndex:sourceIndex)
            waitSeconds=precision.waitSeconds
            imageSeconds=precision.imageSeconds
            appendSeconds=precision.appendSeconds
            return
        }
        let start = now
        if let system { try await system.ready() }
        let ready = now
        waitSeconds += ready - start
        try autoreleasepool {
            if case .metal(let texture) = frame, let system {
                guard texture.width == width, texture.height == height else { throw Failure("Invalid native texture size") }
                defer { appendSeconds += now - ready }
                try system.append(frame)
                return
            }
            let image = try frame.image()
            guard image.width == width, image.height == height else {
                throw Failure("Invalid frame dimensions from renderer")
            }
            let converted = now
            imageSeconds += converted - ready
            defer { appendSeconds += now - converted }
            if let webp { try webp.append(image) }
            else if let dxv { try dxv.append(image) }
            else if let system { try system.append(.pixels(image)) }
        }
    }

    func finish() async throws {
        if let precision { try await precision.finish() }
        else if let webp { try webp.finish() }
        else if let dxv { try dxv.finish() }
        else if let system { try await system.finish() }
    }

    func cancel() { precision?.cancel(); system?.cancel() }
}

@MainActor
final class SystemMovie {
    private let alpha: Bool
    private let tagInputColor: Bool
    private let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let width: Int
    private let height: Int
    private let fps: CMTimeScale
    private(set) var videoBytes: Int64?
    private(set) var verifySeconds = 0.0
    private(set) var prepareSeconds = 0.0
    private let singleFrame: Bool
    private var next: Int64 = 0
    private var alphaReference: (index:Int64, plane:Data)?

    init(url: URL, width: Int, height: Int, rate: Int, alpha: Bool, frames: Int, bitrate: Int?) throws {
        singleFrame = frames == 1
        self.alpha = alpha
        if #available(macOS 15.0, *) { tagInputColor = true } else { tagInputColor = alpha }
        self.url = url
        self.width = width
        self.height = height
        fps = CMTimeScale(rate)
        writer = try AVAssetWriter(outputURL: url, fileType: alpha ? .mov : .mp4)
        writer.movieTimeScale = fps
        var settings: [String: Any] = alpha ? [
            AVVideoCodecKey: AVVideoCodecType.proRes4444,
            AVVideoWidthKey: width, AVVideoHeightKey: height
        ] : [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate ?? H264Rate.automatic(width,height),
                AVVideoAllowFrameReorderingKey: false,
                AVVideoExpectedSourceFrameRateKey: rate
            ]
        ]
        // Both encoders receive sRGB pixels. Describe the source and output
        // explicitly so the H.264 writer does not infer a different color space.
        if #available(macOS 15.0, *) {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        }
        guard writer.canApply(outputSettings:settings, forMediaType:.video) else {
            throw Failure(alpha ? "ProRes 4444 is unavailable for these settings" : "H.264 settings rejected")
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = fps
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ])
        guard writer.canAdd(input) else { throw Failure("Cannot add the requested video track") }
        writer.add(input)
        guard writer.startWriting() else { throw issue() }
        writer.startSession(atSourceTime: .zero)
    }

    private func issue() -> Failure {
        var cause = writer.error as NSError?
        for _ in 0..<6 {
            guard let error = cause else { break }
            if (error.domain == AVFoundationErrorDomain && error.code == AVError.Code.diskFull.rawValue)
                || (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError)
                || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC)) {
                return Failure("Not enough disk space to write this movie. Free space and retry.")
            }
            cause = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return Failure("AVAssetWriter: \(writer.error.map { String(describing: $0) } ?? "status \(writer.status.rawValue)")")
    }

    func ready() async throws {
        while true {
            guard writer.status == .writing else { throw issue() }
            if input.isReadyForMoreMediaData { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func append(_ frame:RenderedFrame) throws {
        let start = ProcessInfo.processInfo.systemUptime
        var pixel: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
              let buffer = pixel else {
            if writer.status != .writing || writer.error != nil { throw issue() }
            throw Failure("No pixel buffer")
        }
        try draw(frame, into: buffer)
        prepareSeconds += ProcessInfo.processInfo.systemUptime - start
        let pts = CMTime(value: next, timescale: fps)
        if singleFrame {
            // No second timestamp to infer sample length from. Without an
            // explicit duration the container can report half the chosen fps.
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: fps),
                                            presentationTimeStamp: pts, decodeTimeStamp: .invalid)
            let description = try CMVideoFormatDescription(imageBuffer: buffer)
            let sample = try CMSampleBuffer(imageBuffer: buffer, formatDescription: description,
                                            sampleTiming: timing)
            guard input.append(sample) else { throw issue() }
        } else if !adaptor.append(buffer, withPresentationTime: pts) {
            throw issue()
        }
        next += 1
    }

    private func draw(_ frame: RenderedFrame, into buffer: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw Failure("Cannot lock pixel buffer")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        if tagInputColor {
            CVBufferSetAttachment(buffer,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_ITU_R_709_2,.shouldPropagate)
            CVBufferSetAttachment(buffer,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_sRGB,.shouldPropagate)
        }
        // Only H.264 composites on black. The alpha byte comes last in
        // little-endian BGRA, so the RGBA routine scales B, G, R equally.
        if case .metal(let texture) = frame, !alpha,
           CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
           CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
           CVPixelBufferGetBytesPerRow(buffer) >= width * 4,
           let base = CVPixelBufferGetBaseAddress(buffer) {
            let stride=CVPixelBufferGetBytesPerRow(buffer)
            texture.getBytes(base,bytesPerRow:stride,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0)
            var mask=UInt32.max
            for y in 0..<height {
                let p=base.advanced(by:y*stride).assumingMemoryBound(to:UInt32.self)
                for x in 0..<width { mask &= p[x] }
            }
            if mask >> 24 == 255 { return }
            var src=vImage_Buffer(data:base,height:UInt(height),width:UInt(width),rowBytes:stride)
            var dst=src
            if vImagePremultiplyData_RGBA8888(&src,&dst,vImage_Flags(kvImageNoFlags)) == kvImageNoError {
                for y in 0..<height {
                    let p=base.advanced(by:y*stride).assumingMemoryBound(to:UInt32.self)
                    for x in 0..<width { p[x] |= 0xff000000 }
                }
                return
            }
        }
        let image = try frame.image()
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space, bitmapInfo: info)
            else { throw Failure("Cannot map BGRA surface") }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        if alpha {
            context.clear(bounds)
            CVBufferSetAttachment(buffer, kCVImageBufferAlphaChannelModeKey,
                                  kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate)
        } else {
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(bounds)
        }
        context.draw(image, in: bounds)
        if alpha && alphaReference == nil {
            context.flush()
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            let p = base.assumingMemoryBound(to:UInt8.self)
            let transparent = (0..<height).contains { y in
                let row = p.advanced(by:y*stride)
                return (0..<width).contains { row[4*$0+3] != 255 }
            }
            if transparent {
                var plane = Data(count:width*height)
                plane.withUnsafeMutableBytes { (out:UnsafeMutableRawBufferPointer) in
                    for y in 0..<height {
                        for x in 0..<width { out[y*width+x] = p[y*stride+4*x+3] }
                    }
                }
                alphaReference = (next,plane)
            }
        }
    }

    func finish() async throws {
        writer.endSession(atSourceTime: CMTime(value: next, timescale: fps))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw issue() }
        let verifyStart = ProcessInfo.processInfo.systemUptime
        defer { verifySeconds = ProcessInfo.processInfo.systemUptime - verifyStart }
        let asset = AVURLAsset(url:url)
        guard let track = try await asset.loadTracks(withMediaType:.video).first,
              let desc = try await track.load(.formatDescriptions).first,
              desc.mediaSubType == (alpha ? .proRes4444 : .h264),
              try await asset.load(.duration) == CMTime(value:next,timescale:fps)
        else { throw Failure("The video codec or duration did not match the requested export") }
        // Encoded samples exclude the MP4/MOV container. This reads track
        // metadata without decoding the movie a second time.
        if let bytes = try? await track.load(.totalSampleDataLength), bytes > 0 {
            videoBytes = bytes
        }
        try Self.verifyAlpha(alphaReference,asset:asset,track:track,width:width,height:height,fps:fps)
    }

    static func verifyAlpha(_ alphaReference:(index:Int64,plane:Data)?,asset:AVAsset,track:AVAssetTrack,
                            width:Int,height:Int,fps:Int32) throws {
        // AVFoundation can omit containsAlphaChannel for opaque content.
        // Verify pixels of the first frame that actually contains transparency.
        if let ref = alphaReference {
            let reader = try AVAssetReader(asset:asset)
            let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
                kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
            let time = CMTime(value:ref.index,timescale:fps)
            reader.timeRange = CMTimeRange(start:time,duration:CMTime(value:1,timescale:fps))
            guard reader.canAdd(output) else { throw Failure("Cannot verify the ProRes track") }
            reader.add(output)
            guard reader.startReading(), let sample = output.copyNextSampleBuffer(),
                  sample.presentationTimeStamp == time, let image = sample.imageBuffer,
                  CVPixelBufferGetWidth(image) == width, CVPixelBufferGetHeight(image) == height,
                  CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess
            else { throw Failure("Cannot decode ProRes alpha for verification") }
            defer { CVPixelBufferUnlockBaseAddress(image,.readOnly); reader.cancelReading() }
            guard let p = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to:UInt8.self)
            else { throw Failure("Cannot read the decoded ProRes frame") }
            let stride = CVPixelBufferGetBytesPerRow(image)
            try ref.plane.withUnsafeBytes { (plane:UnsafeRawBufferPointer) in
                for y in 0..<height {
                    for x in 0..<width {
                        if abs(Int(plane[y*width+x])-Int(p[y*stride+4*x+3])) > 1 {
                            throw Failure("Decoded alpha differs at frame \(ref.index), x \(x), y \(y)")
                        }
                    }
                }
            }
        }
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
    }
}
