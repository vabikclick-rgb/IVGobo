import Foundation
import AVFoundation
import Darwin

// Operates solely on private staging files. All video samples stay compressed.
// A single unedited AAC track at unity uses passthrough; timeline edits use PCM.
// Otherwise a 48 kHz stereo mix is encoded once before the final stream copy.
@MainActor
enum AudioMux {
    private static func localAsset(_ url:URL) -> AVURLAsset {
        AVURLAsset(url:url,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true,
            AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
    }

    // Do not hand a disguised playlist or external-reference document to AVFoundation.
    private static func validateHeader(_ url:URL) throws {
        let fd = Darwin.open(url.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("Cannot open audio source") }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var s = stat()
        guard fstat(fd,&s)==0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink==1,
              let data = try handle.read(upToCount:12), data.count==12
        else { throw Failure("Unsafe or incomplete audio source") }
        let type = String(decoding:data[4..<8],as:UTF8.self)
        switch url.pathExtension.lowercased() {
        case "mp4","m4v","mov","m4a":
            if ["ftyp","moov","wide","mdat","free","skip","pnot"].contains(type) { return }
        case "wav":
            if ["RIFF","RF64","BW64"].contains(String(decoding:data.prefix(4),as:UTF8.self)),
               data.suffix(4).elementsEqual("WAVE".utf8) { return }
        case "aiff","aif":
            if data.starts(with:"FORM".utf8), ["AIFF","AIFC"].contains(String(decoding:data.suffix(4),as:UTF8.self)) { return }
        case "caf": if data.starts(with:"caff".utf8) { return }
        case "mp3": if data.starts(with:"ID3".utf8) || (data[0]==255 && data[1] & 0xe0 == 0xe0) { return }
        default: break
        }
        throw Failure("Unexpected local audio or movie header")
    }

    private struct Source {
        let config: AudioOptions.Track
        let asset: AVURLAsset
        let track: AVAssetTrack
        let time: CMTimeRange
        let aac: Bool
    }

    static func apply(files:[URL], options:RenderOptions, directory:URL?,
                      revisions:[String:String], fps:Int) async throws {
        guard !options.audio.isEmpty else { return }
        guard let directory, fps > 0, files.count == options.groups * (1 + options.layers.count)
        else { throw Failure("Invalid project audio plan") }
        var sources = [Source]()
        for entry in options.audio {
            let url = directory.appendingPathComponent(entry.file)
            guard try LocalMedia.stamp(url) == revisions[entry.file] else {
                throw Failure("Audio input changed: \(entry.file)")
            }
            try validateHeader(url)
            let asset = localAsset(url)
            let tracks = try await asset.loadTracks(withMediaType:.audio)
            guard tracks.indices.contains(entry.track) else {
                throw Failure("\(entry.file) has \(tracks.count) audio tracks. Track numbers start at zero.")
            }
            let track = tracks[entry.track]
            let time = try await track.load(.timeRange)
            let descriptions = try await track.load(.formatDescriptions)
            guard time.isValid, time.start.isNumeric, time.duration.isNumeric, time.duration > .zero,
                  !descriptions.isEmpty else { throw Failure("Invalid audio in \(entry.file)") }
            sources.append(Source(config:entry,asset:asset,track:track,time:time,
                                  aac:descriptions.allSatisfy { $0.mediaSubType.rawValue == kAudioFormatMPEG4AAC }))
        }

        for group in 0..<options.groups {
            try Task.checkCancellation()
            let video = files[group * (options.layers.count + 1)]
            let spans = options.ranges(group:group)
            let clock = CMTimeScale(fps)
            let duration = CMTime(value:Int64(spans.reduce(0){ $0+$1.length }),timescale:clock)
            let base = video.deletingLastPathComponent().appendingPathComponent(".audio-"+UUID().uuidString)
            let temp = base.appendingPathExtension(video.pathExtension)
            // Use a MOV intermediate so edit lists preserve the AAC encoder delay.
            let sound = base.appendingPathExtension("mix.mov")
            defer {
                try? FileManager.default.removeItem(at:temp)
                try? FileManager.default.removeItem(at:sound)
            }
            let asset = localAsset(video)
            guard let track = try await asset.loadTracks(withMediaType:.video).first,
                  let desc = try await track.load(.formatDescriptions).first else {
                throw Failure("Missing staged video")
            }
            let movie = AVMutableComposition()
            guard let main = movie.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid)
            else { throw Failure("Cannot create video track") }
            try main.insertTimeRange(CMTimeRange(start:.zero,duration:duration),of:track,at:.zero)
            let copy = sources.count == 1 && sources[0].config.gain == 1 && sources[0].aac &&
                sources[0].config.offset == 0 && spans.count == 1 && spans[0].start == 0 &&
                sources[0].time.start == .zero && sources[0].time.duration <= duration
            let target = copy ? movie : AVMutableComposition()
            var parameters = [AVMutableAudioMixInputParameters]()
            var used = [AVMutableCompositionTrack]()
            // AVAudioMix only guarantees 0...1. Keep relative gains in that
            // range and restore the common factor on interleaved float PCM.
            let scale = max(1.0, sources.map { $0.config.gain }.max() ?? 1.0)
            for source in sources {
                let offset = CMTime(seconds:source.config.offset,preferredTimescale:48_000)
                var cursor = CMTime.zero
                var destination: AVMutableCompositionTrack?
                for span in spans {
                    let start = CMTime(value:Int64(span.start),timescale:clock)
                    let length = CMTime(value:Int64(span.length),timescale:clock)
                    let request = CMTimeRange(start:start-offset,duration:length)
                    let range = CMTimeRangeGetIntersection(request,otherRange:source.time)
                    if range.isValid, range.duration > .zero {
                        if destination == nil {
                            destination = target.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid)
                        }
                        guard let destination else { throw Failure("Cannot create audio track") }
                        let at = cursor + (range.start - request.start)
                        try destination.insertTimeRange(range,of:source.track,at:at)
                    }
                    cursor = cursor + length
                }
                if let destination {
                    let param = AVMutableAudioMixInputParameters(track:destination)
                    param.setVolume(Float(source.config.gain / scale),at:.zero)
                    parameters.append(param)
                    used.append(destination)
                }
            }
            guard !used.isEmpty else { throw Failure("No audio overlaps the selected frames. Check the audio offset.") }
            if !copy {
                let mix = AVMutableAudioMix()
                mix.inputParameters = parameters
                try await encodeMix(target,tracks:used,mix:mix,scale:Float(scale),to:sound)
                let audio = localAsset(sound)
                guard let audioTrack = try await audio.loadTracks(withMediaType:.audio).first,
                      let out = movie.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid)
                else { throw Failure("Missing audio mix") }
                let available = try await audioTrack.load(.timeRange)
                try out.insertTimeRange(CMTimeRange(start:available.start,duration:min(duration,available.duration)),
                                        of:audioTrack,at:.zero)
            }
            let type: AVFileType = video.pathExtension.lowercased()=="mp4" ? .mp4 : .mov
            guard let mux = AVAssetExportSession(asset:movie,presetName:AVAssetExportPresetPassthrough),
                  mux.supportedFileTypes.contains(type) else { throw Failure("Cannot combine this audio and video") }
            mux.timeRange = CMTimeRange(start:.zero,duration:duration)
            if #available(macOS 15.0, *) {
                try await mux.export(to:temp,as:type)
            } else {
                mux.outputURL = temp
                mux.outputFileType = type
                await mux.export()
                guard mux.status == .completed else { throw mux.error ?? Failure("Cannot mux audio") }
            }
            let check = localAsset(temp)
            guard let stream = try await check.loadTracks(withMediaType:.video).first,
                  let result = try await stream.load(.formatDescriptions).first,
                  result.mediaSubType == desc.mediaSubType,
                  try await stream.load(.timeRange).duration == duration,
                  let audioTrack = try await check.loadTracks(withMediaType:.audio).first,
                  try await audioTrack.load(.timeRange).duration > .zero
            else { throw Failure("Audio mux verification failed") }
            try Task.checkCancellation()
            guard rename(temp.path,video.path) == 0 else { throw Failure("Cannot stage combined audio and video") }
        }
    }

    private static func encodeMix(_ asset:AVMutableComposition, tracks:[AVMutableCompositionTrack],
                                  mix:AVAudioMix, scale:Float, to url:URL) async throws {
        let reader = try AVAssetReader(asset:asset)
        let samples = AVAssetReaderAudioMixOutput(audioTracks:tracks,audioSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48000,AVNumberOfChannelsKey:2,
            AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsNonInterleaved:false])
        samples.alwaysCopiesSampleData = true
        samples.audioMix = mix
        let writer = try AVAssetWriter(outputURL:url,fileType:.mov)
        let encoder = AVAssetWriterInput(mediaType:.audio,outputSettings:[
            AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:48000,AVNumberOfChannelsKey:2,
            AVEncoderBitRateKey:320000])
        guard reader.canAdd(samples) else { throw Failure("Cannot read audio mix") }
        guard writer.canAdd(encoder) else { throw Failure("Cannot write AAC") }
        reader.add(samples)
        writer.add(encoder)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? Failure("Cannot start audio mix")
        }
        writer.startSession(atSourceTime:.zero)
        while let sample = samples.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let deadline = ProcessInfo.processInfo.systemUptime + 30
            while !encoder.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline
                else { throw writer.error ?? Failure("Audio encoder stalled") }
                try await Task.sleep(nanoseconds:2_000_000)
            }
            if scale > 1 {
                guard let block = CMSampleBufferGetDataBuffer(sample),
                      let desc = CMSampleBufferGetFormatDescription(sample),
                      let pcm = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
                      pcm.mFormatID == kAudioFormatLinearPCM, pcm.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      pcm.mBitsPerChannel == 32, pcm.mChannelsPerFrame == 2, pcm.mBytesPerFrame == 8,
                      sample.numSamples > 0, CMBlockBufferGetDataLength(block) == sample.numSamples * 8
                else { throw Failure("Unexpected audio mixer format") }
                var values = [Float](repeating:0,count:sample.numSamples * 2)
                let copied = values.withUnsafeMutableBytes { bytes in
                    CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:bytes.count,destination:bytes.baseAddress!)
                }
                guard copied == noErr else { throw Failure("Cannot read audio samples") }
                for i in values.indices { values[i] = max(-1,min(1,values[i] * scale)) }
                let replaced = values.withUnsafeBytes { bytes in
                    CMBlockBufferReplaceDataBytes(with:bytes.baseAddress!,blockBuffer:block,offsetIntoDestination:0,dataLength:bytes.count)
                }
                guard replaced == noErr else { throw Failure("Cannot apply audio gain") }
            }
            guard encoder.append(sample) else { throw writer.error ?? Failure("Cannot encode audio") }
        }
        guard reader.status == .completed else { throw reader.error ?? Failure("Cannot read audio mix") }
        encoder.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure("Cannot finish audio mix") }
    }
}
