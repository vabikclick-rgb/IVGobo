import Foundation

/// QuickTime, one video track. All frames are independent and have the same byte count.
/// The file can be streamed to disk in order, including when mdat exceeds 4 GiB.
struct DXVLayout: Sendable {
    let width, height, fps, frames: Int
    var stride: Int { (width + 15) & ~15 }
    var rows: Int { (height + 15) & ~15 }
    var textureBytes: Int { stride * rows / 2 }
    var sampleBytes: Int { 12 + textureBytes }
    // DXV3 DXT1, little-endian tag, version 3.0, native BC1 payload without secondary packing.
    var samplePrefix: Data {
        var data = Data([0x31,0x54,0x58,0x44, 4,0,1,0])
        data.be(UInt32(textureBytes).byteSwapped)
        return data
    }

    var header: Data {
        var data = Data()
        data.atom("ftyp") { $0.code("qt  "); $0.be(0x200); $0.code("qt  ") }
        var chunkAddress = 0
        data.atom("moov") { movie in
            movie.atom("mvhd") { a in
                a.zeros(12); a.be(fps); a.be(frames); a.be(65536)
                a.short(256); a.zeros(10); a.identity(); a.zeros(24); a.be(2)
            }
            movie.atom("trak") { track in
                track.atom("tkhd") { a in
                    a.be(7); a.zeros(8); a.be(1); a.be(0); a.be(frames)
                    a.zeros(16); a.identity(); a.be(width << 16); a.be(height << 16)
                }
                track.atom("mdia") { media in
                    media.atom("mdhd") { a in
                        a.zeros(12); a.be(fps); a.be(frames); a.be(0)
                    }
                    media.handler("mhlr", "vide", "Video")
                    media.atom("minf") { info in
                        info.atom("vmhd") { a in a.be(1); a.zeros(8) }
                        info.handler("dhlr", "alis", "Data")
                        info.atom("dinf") { d in
                            d.atom("dref") { a in
                                a.be(0); a.be(1); a.atom("alis") { $0.be(1) }
                            }
                        }
                        info.atom("stbl") { table in
                            table.atom("stsd") { entries in
                                entries.be(0); entries.be(1)
                                entries.atom("DXD3") { a in
                                    a.zeros(6); a.short(1); a.zeros(8)
                                    a.be(0); a.be(512); a.short(width); a.short(height)
                                    a.be(72 << 16); a.be(72 << 16); a.be(0); a.short(1)
                                    let name = "DXV 3 Normal Quality"
                                    a.pascal(name); a.zeros(31 - name.utf8.count)
                                    a.short(24); a.short(65535)
                                    a.atom("colr") { b in
                                        b.code("nclc"); b.short(1); b.short(1); b.short(1)
                                    }
                                }
                            }
                            table.atom("stts") { a in a.be(0); a.be(1); a.be(frames); a.be(1) }
                            table.atom("stsc") { a in a.be(0); a.be(1); a.be(1); a.be(frames); a.be(1) }
                            table.atom("stsz") { a in a.be(0); a.be(sampleBytes); a.be(frames) }
                            table.atom("stco") { a in
                                a.be(0); a.be(1); chunkAddress = a.count; a.be(0)
                            }
                        }
                    }
                }
            }
        }
        data.be(1); data.code("mdat")
        let size = UInt64(16 + frames * sampleBytes)
        data.be(UInt32(size >> 32)); data.be(UInt32(truncatingIfNeeded:size))
        data.patch(chunkAddress, data.count)
        return data
    }

    /// Recognize exactly our own muxer layout for the in-app viewer.
    /// Unrelated MOV files go through the system player.
    static func recognize(_ bytes: Data, length: UInt64) -> DXVLayout? {
        guard bytes.count >= 96, let tag = bytes.range(of:Data("DXD3".utf8))?.lowerBound,
              tag + 32 <= bytes.count else { return nil }
        func int(_ i: Int, _ n: Int) -> Int {
            bytes[i..<(i+n)].reduce(0) { $0 << 8 | Int($1) }
        }
        let v = VideoSettings(width:int(tag+28,2), height:int(tag+30,2),
                              fps:int(48,4), frames:int(52,4))
        guard v.valid else { return nil }
        let layout = DXVLayout(width:v.width,height:v.height,fps:v.fps,frames:v.frames)
        let head = layout.header
        guard bytes.starts(with:head), UInt64(head.count + v.frames * layout.sampleBytes) == length
        else { return nil }
        return layout
    }
}

private extension Data {
    mutating func be(_ n: UInt32) {
        var value = n.bigEndian
        Swift.withUnsafeBytes(of:&value) { append(contentsOf:$0) }
    }
    mutating func be(_ n: Int) { be(UInt32(n)) }
    mutating func short(_ n: Int) {
        append(UInt8(n >> 8)); append(UInt8(truncatingIfNeeded:n))
    }
    mutating func zeros(_ n: Int) { append(Data(count:n)) }
    mutating func identity() {
        for n in [65536,0,0,0,65536,0,0,0,1<<30] { be(n) }
    }
    mutating func code(_ s: String) { append(contentsOf:s.utf8) }
    mutating func pascal(_ s: String) { append(UInt8(s.utf8.count)); code(s) }
    mutating func patch(_ i: Int, _ n: Int) {
        var value = UInt32(n).bigEndian
        Swift.withUnsafeBytes(of:&value) { replaceSubrange(i..<(i+4), with:$0) }
    }
    mutating func atom(_ type: String, _ write: (inout Data) -> Void) {
        let start = count
        be(0); code(type); write(&self)
        patch(start, count - start)
    }
    mutating func handler(_ group: String, _ type: String, _ label: String) {
        atom("hdlr") { a in
            a.be(0); a.code(group); a.code(type); a.zeros(12); a.pascal(label)
        }
    }
}
