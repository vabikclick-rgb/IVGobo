import SwiftUI
import AVKit

@MainActor
final class Playback: ObservableObject {
    let player = AVPlayer()
    private var clock: Any?
    private var generation = UUID()
    private var endObserver: NSObjectProtocol?
    private var stillTask: Task<Void,Never>?
    private var requestedStill = -1
    @Published private(set) var alphaMovie = false
    @Published private(set) var alphaStill: NSImage?
    private var texture: DXVPreview?
    var isDXV: Bool { texture != nil }
    private var webp: WebPPreview?
    private var playbackAnchor: Double?
    private var textureTask: Task<Void,Never>?
    @Published private(set) var usesImagePlayer = false
    @Published var poster: NSImage?
    @Published var position = 0.0
    @Published var duration = 0.0
    @Published var fps = 0.0
    @Published var playing = false
    @Published var failed = false
    @Published var looping = false
    @Published private(set) var dimensions = ""
    private var playRequested = false
    var watching: Bool { playing || playRequested }

    var frameIndex: Int {
        if let webp { return webp.index(at:position) }
        let last = max(0, Int((duration * fps).rounded()) - 1)
        return min(last, max(0, Int(floor(position * fps + 0.0001))))
    }

    func togglePlay() {
        if playing || playRequested { pause() } else { play() }
    }

    init() {
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1.0 / 24, preferredTimescale: 600),
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    deinit {
        if let clock { player.removeTimeObserver(clock) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    private func refresh() {
        guard let item = player.currentItem else { return }
        if item.duration.seconds.isFinite { duration = item.duration.seconds }
        let t = player.currentTime().seconds
        if t.isFinite { position = max(0, t) }
        playing = player.rate != 0 && (duration == 0 || position < duration)
        if item.status == .failed { failed = true }
        if !playing { updateStill() }
    }

    // A paused ProRes frame can be inspected against different mattes without
    // changing the encoded image or the real-time AVPlayer path.
    private func updateStill() {
        guard alphaMovie, !playing, fps > 0, duration > 0,
              let asset = player.currentItem?.asset else { return }
        let frame = frameIndex
        guard frame != requestedStill else { return }
        requestedStill = frame
        stillTask?.cancel()
        alphaStill = nil
        let id = generation
        let time = CMTime(seconds:Double(frame)/fps,preferredTimescale:60000)
        stillTask = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(45))
            guard !Task.isCancelled else { return }
            let generator = AVAssetImageGenerator(asset:asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = .init(width:1920,height:1200)
            generator.requestedTimeToleranceAfter = .zero
            generator.requestedTimeToleranceBefore = .zero
            guard let image = try? await generator.image(at:time).image, !Task.isCancelled,
                  let self, self.generation == id, self.requestedStill == frame else { return }
            self.alphaStill = NSImage(cgImage:image,size:.zero)
        }
    }

    func open(_ url: URL?) {
        pause()
        let id = UUID()
        generation = id
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        stillTask?.cancel()
        requestedStill = -1
        alphaStill = nil
        alphaMovie = false
        textureTask?.cancel()
        texture = nil
        webp = nil
        usesImagePlayer = false
        poster = nil
        dimensions = ""
        failed = false
        duration = 0
        position = 0
        fps = 0
        player.replaceCurrentItem(with: nil)
        guard let url else { return }
        if url.pathExtension.lowercased() == "webp" {
            guard let reader = WebPPreview(url) else { failed = true; return }
            webp = reader
            usesImagePlayer = true
            dimensions = reader.dimensions
            fps = reader.rate
            duration = reader.duration
            showTexture()
            return
        }
        if let reader = DXVPreview(url) {
            texture = reader
            usesImagePlayer = true
            dimensions = "\(reader.layout.width) × \(reader.layout.height)"
            fps = Double(reader.layout.fps)
            duration = Double(reader.layout.frames) / fps
            showTexture()
            return
        }
        let asset = AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
        let item = AVPlayerItem(asset:asset)
        endObserver = NotificationCenter.default.addObserver(forName:AVPlayerItem.didPlayToEndTimeNotification,
            object:item,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == id else { return }
                self.refresh()
                if self.looping && self.playRequested && !self.failed && self.duration > 0 {
                    self.seek(0)
                    self.play()
                } else {
                    self.playRequested = false
                    self.playing = false
                }
            }
        }
        player.replaceCurrentItem(with:item)
        Task {
            let track = try? await asset.loadTracks(withMediaType: .video).first
            let rate = try? await track?.load(.nominalFrameRate)
            let size = try? await track?.load(.naturalSize)
            let transform = try? await track?.load(.preferredTransform)
            let subtype = try? await track?.load(.formatDescriptions).first?.mediaSubType
            let time = try? await asset.load(.duration)
            guard generation == id else { return }
            guard track != nil else { failed = true; pause(); return }
            if let size {
                let display = CGRect(origin: .zero, size: size).applying(transform ?? .identity)
                dimensions = "\(Int(display.width.rounded())) × \(Int(display.height.rounded()))"
            }
            alphaMovie = subtype == .proRes4444
            fps = Double(rate ?? 0)
            if let time, time.seconds.isFinite { duration = time.seconds }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = .init(width: 1920, height: 1200)
            generator.requestedTimeToleranceAfter = .zero
            let frame = try? await generator.image(at: .zero)
            guard generation == id else { return }
            if let frame { poster = NSImage(cgImage: frame.image, size: .zero) }
            refresh()
        }
    }

    private func showTexture() {
        let dxv = texture, animation = webp
        guard let count = dxv?.layout.frames ?? animation?.count else { return }
        textureTask?.cancel()
        let id = generation, initial = position, start = ProcessInfo.processInfo.systemUptime
        playbackAnchor = playing ? start - initial : nil
        textureTask = Task { [weak self] in
            var last = -1
            do {
                while let self, !Task.isCancelled, self.generation == id {
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    let t = self.playing ? min(self.duration, initial + elapsed) : initial
                    let frame = animation?.index(at:t) ?? min(count-1, Int(t*self.fps + 1e-8))
                    if frame != last {
                        let image: CGImage
                        if let animation { image = try await animation.frame(frame) }
                        else if let dxv { image = try await dxv.frame(frame) }
                        else { return }
                        guard !Task.isCancelled, self.generation == id else { return }
                        self.poster = NSImage(cgImage:image,size:.zero)
                        self.position = t
                        last = frame
                    }
                    guard self.playing else { return }
                    if t >= self.duration {
                        if self.looping && self.playRequested {
                            self.position = 0
                            self.showTexture()
                            return
                        }
                        self.playing = false
                        self.playRequested = false
                        self.position = self.duration
                        return
                    }
                    let due = start + (animation?.ends[frame] ?? Double(frame+1)/self.fps) - initial
                    let delay = max(0.001,due - ProcessInfo.processInfo.systemUptime)
                    try await Task.sleep(nanoseconds:UInt64(delay * 1e9))
                }
            } catch {
                if !Task.isCancelled, self?.generation == id {
                    self?.failed = true
                    self?.playing = false
                }
            }
        }
    }

    func play() {
        guard !failed else { return }
        if position >= duration && duration > 0 { seek(0) }
        playRequested = true
        playing = true
        if usesImagePlayer { showTexture() } else { player.play() }
    }

    func pause() {
        playRequested = false
        player.pause()
        if usesImagePlayer && playing {
            if let playbackAnchor {
                position = min(duration,max(0,ProcessInfo.processInfo.systemUptime-playbackAnchor))
            }
            self.playbackAnchor = nil
            textureTask?.cancel()
        }
        playing = false
        updateStill()
    }

    func seek(_ t: Double) {
        position = min(max(0, t), duration)
        if usesImagePlayer { showTexture(); return }
        updateStill()
        player.seek(to: CMTime(seconds: position, preferredTimescale: 60000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ delta: Int) {
        pause()
        if (usesImagePlayer || alphaMovie) && fps > 0 {
            if let webp {
                let next = (position >= duration ? webp.count : frameIndex) + delta
                seek(webp.start(of: min(webp.count - 1, max(0,next))))
                return
            }
            let last = max(0, Int((duration * fps).rounded()) - 1)
            let current = position >= duration ? last + 1 : frameIndex
            seek(Double(min(last, max(0, current + delta))) / fps)
        } else { player.currentItem?.step(byCount: delta) }
    }
}

struct StagePlayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        view.videoGravity = .resizeAspect
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}
