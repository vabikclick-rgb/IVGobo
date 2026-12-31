import Foundation
import AVFoundation
import ImageIO
import Accelerate
import Darwin

/// The agent explicitly selects inputs. A scene never enumerates a directory.
enum LocalMedia {
    static let images = ["jpg","jpeg","png","heic","tif","tiff"]
    static let video = ["mp4","mov","m4v"]
    static let audio = ["wav","aif","aiff","m4a","mp3","caf"]
    static func kind(_ name:String) -> String? {
        let ext=(name as NSString).pathExtension.lowercased()
        if images.contains(ext) { return "image" }
        if video.contains(ext) { return "video" }
        if audio.contains(ext) { return "audio" }
        if ["otf","ttf"].contains(ext) { return "font" }
        if ["cube","3dl"].contains(ext) { return "lut" }
        return nil
    }
    static func validate(_ name:String) throws {
        guard name.utf8.count <= 220, !name.hasPrefix("."), !name.contains("/"),
              !name.contains("\\"), !name.contains(":"), name.rangeOfCharacter(from:.controlCharacters)==nil,
              kind(name) != nil else { throw Failure("Expected a visible project image, video, audio, font or LUT filename") }
    }

    // These inputs have no external references. Open only an explicitly named
    // regular file and compare the opened descriptor with the job's snapshot.
    static func resource(_ url: URL, kind type: String, revision: String) throws -> Data {
        guard ["font","lut"].contains(type), kind(url.lastPathComponent) == type,
              try stamp(url) == revision else { throw Failure("Wrong or changed project resource") }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("Cannot open project resource") }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var s = stat()
        let limit = (type == "font" ? 32 : 64) << 20
        guard fstat(fd,&s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
              "\(s.st_dev):\(s.st_ino):"+ClipOrigin.stamp(s) == revision,
              s.st_size > 0, s.st_size <= limit,
              let data = try stream.read(upToCount: Int(s.st_size)), data.count == s.st_size,
              try stamp(url) == revision else { throw Failure("Unsafe, changed or oversized project resource") }
        if type == "font" {
            guard data.count >= 12, data.starts(with:[0,1,0,0]) || data.starts(with:"OTTO".utf8)
                || data.starts(with:"true".utf8) else { throw Failure("Expected a single TTF or OTF font") }
        } else {
            guard !data.contains(0), String(data:data,encoding:.utf8) != nil
            else { throw Failure("Expected a UTF-8 text LUT") }
        }
        return data
    }
    static func stamp(_ url:URL) throws -> String {
        try validate(url.lastPathComponent)
        var s=stat()
        guard lstat(url.path,&s)==0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink==1, s.st_size>0 else {
            throw Failure("Missing or unsafe media: \(url.lastPathComponent)")
        }
        return "\(s.st_dev):\(s.st_ino):"+ClipOrigin.stamp(s)
    }
    static func stamps(_ files:[String],in directory:URL?) throws -> [String:String] {
        var values=[String:String]()
        for file in files {
            try validate(file)
            guard let directory else { throw Failure("Use a project for local media") }
            values[file]=try stamp(directory.appendingPathComponent(file))
        }
        return values
    }
    static let maxPageSize = 512
    static let maxOffset = Int(Int32.max)

    private static func page(_ dir:URL, _ args:JSON) throws -> JSON {
        guard args.keys.allSatisfy({ $0 == "offset" || $0 == "limit" }) else {
            throw Failure("Choose an audio file")
        }
        guard let offset=integer(args["offset"] ?? 0), (0...maxOffset).contains(offset),
              let limit=integer(args["limit"] ?? maxPageSize), (1...maxPageSize).contains(limit) else {
            throw Failure("Invalid media offset or limit")
        }

        var names=try FileManager.default.contentsOfDirectory(atPath:dir.path)
        var items=[JSON]()
        guard offset < names.count else { return ["items":items,"has_more":false] }
        names.sort()
        var skip=offset
        for name in names {
            guard let type=kind(name), (try? validate(name)) != nil,
                  (try? stamp(dir.appendingPathComponent(name))) != nil else { continue }
            // Count only eligible entries. One extra match proves another page exists.
            if skip > 0 { skip -= 1; continue }
            if items.count == limit {
                guard offset <= maxOffset - limit else { throw Failure("Too many media files to continue") }
                return ["items":items,"has_more":true,"next_offset":offset + limit]
            }
            items.append(["file":name,"kind":type])
        }
        return ["items":items,"has_more":false]
    }

    static func query(_ dir:URL,_ args:JSON) throws -> JSON {
        guard let file=args["file"] as? String else { return try page(dir,args) }
        guard args["offset"] == nil, args["limit"] == nil else {
            throw Failure("Use offset and limit only when listing media without file")
        }
        try validate(file)
        let url=dir.appendingPathComponent(file)
        let identity=try stamp(url)
        var out: JSON=["file":file,"kind":kind(file)!,"revision":identity]
        if kind(file)=="audio" {
            let reader=try AudioAnalysis(url)
            out["sample_rate"]=reader.rate
            out["duration"]=Double(reader.file.length)/reader.rate
            if args["time_ms"] != nil {
                let stats=try reader.measure(time:Double(integer(args["time_ms"])!)/1000,
                    size:integer(args["samples"]) ?? 2048,bands:integer(args["bands"]) ?? 32)
                out.merge(stats) { _,x in x }
            } else if args["samples"] != nil || args["bands"] != nil { throw Failure("Set time_ms to analyze audio") }
        } else if args.count != 1 { throw Failure("Choose an audio file for analysis") }
        if kind(file)=="image", let source=CGImageSourceCreateWithURL(url as CFURL,nil),
           let info=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any] {
            out["bit_depth"]=info[kCGImagePropertyDepth] as? Int
            out["profile"]=info[kCGImagePropertyProfileName] as? String
            out["encoded_width"]=info[kCGImagePropertyPixelWidth] as? Int
            out["encoded_height"]=info[kCGImagePropertyPixelHeight] as? Int
            out["image_bridge_bits"]=8
            if (info[kCGImagePropertyDepth] as? Int ?? 8)>8 { out["precision_path"]="underlay" }
            guard try stamp(url)==identity else { throw Failure("Image changed during inspection") }
        }
        if kind(file)=="video" {
            out.merge(try VideoPrecision.describe(url)) { current,_ in current }
            guard try stamp(url)==identity else { throw Failure("Video changed during inspection") }
        }
        return out
    }
}

/// Analyze actual PCM in a forward window. The frequency axis runs from DC to
/// Nyquist. The amplitude and peak measurements are independent of the FFT taper.
final class AudioAnalysis {
    let file:AVAudioFile
    let rate:Double
    init(_ url:URL) throws {
        guard LocalMedia.kind(url.lastPathComponent)=="audio" else { throw Failure("Expected a local audio file") }
        file=try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        rate=file.processingFormat.sampleRate
        guard (1...32).contains(file.processingFormat.channelCount), rate>0, rate<=768000, file.length>0 else {
            throw Failure("Unsupported audio format")
        }
    }
    func measure(time:Double,size:Int,bands:Int) throws -> JSON {
        guard time.isFinite, time>=0, time<=8640000, size.nonzeroBitCount==1, (256...16384).contains(size),
              (1...min(128,size/2)).contains(bands) else { throw Failure("Choose a nonnegative time, power-of-two samples 256–16384 and 1–128 bands") }
        let pos=Int64((time*rate).rounded())
        guard let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(size)) else { throw Failure("No PCM buffer") }
        if pos < file.length {
            file.framePosition=pos
            try file.read(into:buffer,frameCount:AVAudioFrameCount(size))
        }
        guard let channels=buffer.floatChannelData else { throw Failure("No audio channels") }
        let count=Int(buffer.frameLength), n=Int(file.processingFormat.channelCount)
        var real=[Float](repeating:0,count:size), imag=real
        var peak:Double=0, sum:Double=0
        for i in 0..<count {
            for ch in 0..<n {
                let value=Double(channels[ch][i])
                guard value.isFinite else { throw Failure("Invalid audio sample") }
                sum += value*value
                peak=max(abs(value),peak)
                real[i]+=Float(value/Double(n))
            }
            real[i] *= Float(0.5-0.5*cos(2*Double.pi*Double(i)/Double(size)))
        }
        let order=vDSP_Length(size.trailingZeroBitCount)
        guard let fft=vDSP_create_fftsetup(order,FFTRadix(kFFTRadix2)) else { throw Failure("FFT unavailable") }
        defer { vDSP_destroy_fftsetup(fft) }
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { j in
                var z=DSPSplitComplex(realp:r.baseAddress!,imagp:j.baseAddress!)
                vDSP_fft_zip(fft,&z,1,order,FFTDirection(FFT_FORWARD))
            }
        }
        var spectrum=[Double](repeating:0,count:bands)
        for i in 0..<(size/2) {
            let scale = (i==0 ? 2.0 : 4.0)/Double(size)
            let bin = i*bands/(size/2)
            spectrum[bin]=max(spectrum[bin],hypot(Double(real[i]),Double(imag[i]))*scale)
        }
        return ["sample_rate":rate,"sample":pos,"samples":size,"available":count,
                "rms":sqrt(sum/Double(max(1,count*n))),"peak":peak,"bands":spectrum,
                "band_hz":rate/Double(2*bands),"time":Double(pos)/rate]
    }
}
