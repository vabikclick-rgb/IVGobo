import AVFoundation
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MovieFrame {
    // ProjectTools is synchronous. Only the decoder writes this one-shot reply
    // and the caller reads it only after the semaphore has been signalled.
    private final class Reply: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var value: Result<(CGImage, Double), Error>?
    }

    private static func decode(_ url: URL, _ index: Int) async throws -> (CGImage, Double) {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, let track = tracks.first,
              let format = try await track.load(.formatDescriptions).first else {
            throw Failure("Expected a local movie with one supported video track")
        }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        let w = Int(dimensions.width), h = Int(dimensions.height)
        guard (1...8192).contains(w), (1...8192).contains(h), w*h <= 16_777_216 else {
            throw Failure("Unsupported movie dimensions")
        }
        // Use sample presentation order, not decode order or a rounded FPS.
        let range = try await track.load(.timeRange)
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: range.start) else {
            throw Failure("Unsupported movie sample index")
        }
        guard index == 0 || cursor.stepInPresentationOrder(byCount: Int64(index)) == Int64(index) else {
            throw Failure("Frame outside the movie")
        }
        let time = cursor.presentationTimeStamp
        guard time.isNumeric, range.containsTime(time) else { throw Failure("Invalid movie frame timestamp") }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.apertureMode = .encodedPixels
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 8192, height: 8192)
        let decoded = try await generator.image(at: time)
        let image = decoded.image
        guard decoded.actualTime == time,
              (image.width == w && image.height == h) || (image.width == h && image.height == w)
        else { throw Failure("Cannot decode the exact movie frame at native resolution") }
        return (image, time.seconds)
    }

    static func extract(_ directory: URL, _ args: JSON) throws -> JSON {
        guard let file = args["file"] as? String, let index = integer(args["frame"]),
              (0...999999).contains(index) else { throw Failure("Expected a movie and frame number") }
        try BatchFiles.validate(file, extensions: LocalMedia.video)
        let keys = ["x","y","width","height"]
        let crop = keys.compactMap { integer(args[$0]) }
        guard keys.allSatisfy({ args[$0] == nil }) || crop.count == 4 else {
            throw Failure("Provide x, y, width and height together")
        }
        let url = directory.appendingPathComponent(file)
        let revision = try LocalMedia.stamp(url)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("Cannot open local movie") }
        defer { Darwin.close(fd) }
        var header = [UInt8](repeating: 0, count: 8)
        guard Darwin.read(fd, &header, 8) == 8,
              ["ftyp","moov","wide","mdat","free","skip","pnot"].contains(String(decoding: header.suffix(4), as: UTF8.self)),
              try LocalMedia.stamp(url) == revision else { throw Failure("Unsupported or changed movie container") }
        // Reuse the viewer's decoder only for our exact DXV3 layout. Hold the
        // already opened file even if the caller times out while a task exits.
        let copy = fcntl(fd,F_DUPFD_CLOEXEC,0)
        guard copy >= 0 else { throw Failure("Cannot retain the movie for decoding") }
        let input = FileHandle(fileDescriptor:copy,closeOnDealloc:true)
        let reply = Reply()
        let task = Task.detached {
            do {
                if let dxv = DXVPreview(url,opened:input) {
                    let layout = dxv.layout
                    guard layout.width * layout.height <= 16_777_216 else { throw Failure("Unsupported movie dimensions") }
                    reply.value = .success((try await dxv.frame(index),Double(index)/Double(layout.fps)))
                } else {
                    reply.value = .success(try await decode(url, index))
                }
            }
            catch let error as Failure { reply.value = .failure(error) }
            catch { reply.value = .failure(Failure("Unsupported or unreadable movie. AVFoundation could not decode the exact frame.")) }
            reply.ready.signal()
        }
        guard reply.ready.wait(timeout: .now() + 10) == .success, let value = reply.value else {
            task.cancel()
            throw Failure("Movie frame decoding timed out")
        }
        let (image, seconds) = try value.get()
        guard try LocalMedia.stamp(url) == revision else { throw Failure("Movie changed during decoding") }
        let x = crop.isEmpty ? 0 : crop[0], y = crop.isEmpty ? 0 : crop[1]
        let w = crop.isEmpty ? image.width : crop[2], h = crop.isEmpty ? image.height : crop[3]
        guard (1...image.width).contains(w), (1...image.height).contains(h),
              (0...image.width-w).contains(x), (0...image.height-h).contains(y),
              let region = image.cropping(to: CGRect(x:x, y:y, width:w, height:h)),
              let data = CFDataCreateMutable(nil, 0),
              let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure("Invalid movie frame crop") }
        CGImageDestinationAddImage(dest, region, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure("Frame PNG encoding failed") }
        guard CFDataGetLength(data) <= 2 * 1024 * 1024 else { throw Failure("PNG exceeds 2 MiB. Request a smaller crop.") }
        return try result(["file":file,"frame":index,"time_seconds":seconds,"source_width":image.width,
                           "source_height":image.height,"x":x,"y":y,"width":w,"height":h], image:data as Data)
    }
}
