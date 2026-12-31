import AVFoundation
import Darwin

/// Inspect compressed descriptions, not CGImage or the 24-bit QuickTime
/// sample-entry depth. No decoding, conversion or frame sampling is needed.
enum VideoPrecision {
    static func depth(_ d: CMFormatDescription) -> Int? {
        layout(d)?.depth
    }

    // ISO chroma_format_idc. Unknown and unequal plane depths stay distinct.
    static func layout(_ d: CMFormatDescription) -> (depth:Int, chroma:Int)? {
        switch d.mediaSubType {
        case .proRes422, .proRes422HQ, .proRes422LT, .proRes422Proxy: return (10,2)
        case .proRes4444, .proRes4444XQ: return (12,3)
        default: break
        }
        let ext = CMFormatDescriptionGetExtensions(d) as? JSON ?? [:]
        let atoms = ext["SampleDescriptionExtensionAtoms"] as? JSON
        if let data = atoms?["hvcC"] as? Data, data.count >= 19, data[0] == 1 {
            let y=data[17] & 7, c=data[18] & 7
            return (8 + Int(max(y,c)),y==c ? Int(data[16] & 3) : -1)
        }
        if let data = atoms?["avcC"] as? Data, data.count >= 12, data[0] == 1 {
            if [66,77,88].contains(data[1]) { return (8,1) }
            // First AVC sequence parameter set: profile, constraints, level,
            // seq_parameter_set_id, chroma_format_idc, bit_depth_*_minus8.
            guard [100,110,122,244,44,83,86,118,128,138,139,134,135,144].contains(data[1]),
                  data[5] & 31 > 0, data[8] & 31 == 7 else { return nil }
            let end = 8 + Int(data[6])*256 + Int(data[7])
            guard end > 12, end <= data.count else { return nil }
            var bytes=[UInt8](), zeros=0
            for byte in data[9..<min(end,41)] {
                if zeros==2 && byte==3 { zeros=0; continue }
                zeros = byte==0 ? zeros+1 : 0
                bytes.append(byte)
            }
            var index=24
            func bit() -> Int? {
                guard index < bytes.count*8 else { return nil }
                defer { index+=1 }
                return Int((bytes[index/8] >> (7-index%8)) & 1)
            }
            func ue() -> Int? {
                var n=0, value=1
                while true {
                    guard let b=bit(), n<=8 else { return nil }
                    if b==1 { break }
                    n+=1
                }
                for _ in 0..<n {
                    guard let b=bit() else { return nil }
                    value=value*2+b
                }
                return value-1
            }
            guard ue() != nil, let chroma=ue(), chroma<=3 else { return nil }
            if chroma==3 { _=bit() }
            guard let y=ue(), let c=ue(), max(y,c)<=6 else { return nil }
            return (8+max(y,c),y==c && data[5] & 31 == 1 ? chroma : -1)
        }
        if let depth=ext["BitsPerComponent"] as? Int, (8...16).contains(depth) { return (depth,-1) }
        return nil
    }

    static func needsConsent(_ format: CMFormatDescription) -> Bool {
        let ext=CMFormatDescriptionGetExtensions(format) as? JSON
        let transfer=ext?[kCMFormatDescriptionExtension_TransferFunction as String] as? String ?? ""
        return depth(format) != 8 || transfer.contains("2084") || transfer.contains("HLG")
    }

    // LocalMedia.query runs in the synchronous MCP tools dispatcher.
    static func validateContainer(_ url:URL) throws {
        let fd=Darwin.open(url.path,O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW)
        guard fd>=0 else { throw Failure("Cannot open video") }
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var s=stat()
        guard fstat(fd,&s)==0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink==1,
              let bytes=try handle.read(upToCount:8), bytes.count==8,
              ["ftyp","moov","wide","mdat","free","skip","pnot"].contains(String(decoding:bytes.suffix(4),as:UTF8.self))
        else { throw Failure("Expected a local movie container") }
    }

    static func describe(_ url:URL) throws -> JSON {
        try validateContainer(url)
        let asset=AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
        var result:JSON=["audio_tracks":asset.tracks(withMediaType:.audio).count]
        guard let track=asset.tracks(withMediaType:.video).first,
              let f=(track.formatDescriptions as? [CMFormatDescription])?.first else { return result }
        let size=CMVideoFormatDescriptionGetDimensions(f)
        let ext=CMFormatDescriptionGetExtensions(f) as? JSON
        result["encoded_width"]=size.width
        result["encoded_height"]=size.height
        result["bit_depth"]=depth(f)
        if let layout=layout(f) {
            result["chroma"]=[1:"4:2:0",2:"4:2:2",3:"4:4:4"][layout.chroma]
        }
        result["full_range"]=(ext?[kCMFormatDescriptionExtension_FullRangeVideo as String] as? Bool) ?? false
        result["transfer"]=ext?[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        result["primaries"]=ext?[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
        result["matrix"]=ext?[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
        result["video_frame_requires_8bit_consent"]=needsConsent(f)
        return result
    }
}
