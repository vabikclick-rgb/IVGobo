import AppKit
import WebKit
import Darwin

@main
struct Worker {
    #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
    @MainActor private static var workerLease: UpdateLease?
    #endif
    private struct ReplayRequired: Error {}
    @MainActor
    static func main() {
        useEnglish()
        let args = CommandLine.arguments
        #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
        #if IVGOBO_UPDATE_LAB
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath(),
           executable.path.hasSuffix("/host/IVGobo.app/Contents/Helpers/ivgobo-mac") {
            let base = (0..<5).reduce(executable) { url, _ in url.deletingLastPathComponent() }
            setenv("IVGOBO_UPDATE_LAB_ROOT",base.appendingPathComponent("Application Support/IVGobo/Updates").path,1)
        }
        #endif
        if args.count > 1 && args[1] != "mcp" && args[1] != "info" {
            do { workerLease = try UpdateLease.work(URL(fileURLWithPath:args[0])) }
            catch { FileHandle.standardError.write(Data("IVGobo: \(error)\n".utf8)); exit(1) }
        }
        #endif
        if (4...5).contains(args.count) && args[1] == "mcp" {
            do {
                try ProtocolServer(engine: args[3], version: args[2], document: args.count == 5 ? args[4] : nil).serve()
            } catch {
                FileHandle.standardError.write(Data("IVGobo MCP: \(error)\n".utf8))
                exit(1)
            }
            return
        }
        if args.count == 2 && args[1] == "info" {
            let system = ProcessInfo.processInfo
            let webkit = Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion")
            print("macOS \(system.operatingSystemVersionString) / RAM \(system.physicalMemory >> 30) GiB")
            do {
                let catalog = try ModuleCatalog(engine: URL(fileURLWithPath: args[0]))
                let names = catalog.labels.isEmpty ? "none" : catalog.labels.joined(separator: ", ")
                print("WebKit \(webkit as? String ?? "unknown") / AVFoundation / external modules: \(names)")
            } catch {
                FileHandle.standardError.write(Data("IVGobo modules: \(error)\n".utf8))
                exit(1)
            }
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await run(args)
                exit(0)
            } catch is ReplayRequired {
                // The Rust launcher discards all staged data and retries once.
                exit(75)
            } catch {
                FileHandle.standardError.write(Data("IVGobo Mac: \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    @MainActor
    static func run(_ args: [String]) async throws {
        let movieJob = args.count >= 9 && args[1] == "render"
        let flags = args.dropFirst(movieJob ? 9 : 7)
        let models = flags.contains("--project-models")
        guard args.count >= 7, args[1] == "frame" || movieJob,
              let format = ExportFormat(rawValue: movieJob ? args[7] : "h264"),
              flags.allSatisfy({ ["--project-models","--svg","--replay"].contains($0) }),
              let width = Int(args[3]), let height = Int(args[4]), let rate = Int(args[5]),
              let count = Int(args[6]), (1...8192).contains(width), (1...8192).contains(height),
              width * height <= 16_777_216, (1...240).contains(rate), (1...1_000_000).contains(count),
              let offset = Int(movieJob ? args[8] : "0"), (0...(1_000_000-count)).contains(offset),
              let html = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)
            else { throw Failure("Invalid worker arguments") }
        let url = URL(fileURLWithPath: args[2])
        if movieJob {
            if let error = format.validationError(width:width) { throw Failure(error) }
            guard url.pathExtension.lowercased() == format.ext, width % 2 == 0, height % 2 == 0
            else { throw Failure("Check container and video dimensions") }
        }
        let clock = { ProcessInfo.processInfo.systemUptime }
        let begin=clock()
        let env=ProcessInfo.processInfo.environment
        let target = env["IVGOBO_H264_BPS"].flatMap(Int.init)
        if let target, !movieJob || !format.supportsBitrate || !(1...Int(Int32.max)).contains(target) {
            throw Failure("Invalid video bitrate")
        }
        let payload=Data((env["IVGOBO_JOB_OPTIONS"] ?? "{}").utf8)
        guard payload.count <= 48*1024, var settings=try JSONSerialization.jsonObject(with:payload) as? JSON,
              Set(settings.keys).isSubset(of:RenderOptions.keys) else { throw Failure("Invalid render options") }
        if movieJob { settings["format"]=format.rawValue }
        if settings["ranges"] == nil {
            if movieJob { settings["frames"]=count; settings["start_frame"]=offset }
            else { settings["frame"]=count-1 }
        }
        let options=try RenderOptions(settings)
        guard (movieJob && options.start==offset && options.total==count) ||
                (!movieJob && options.start==count-1 && options.total==1),
              options.suffixes.dropFirst().joined(separator:",")==env["IVGOBO_SUFFIXES"] ?? ""
        else { throw Failure("Inconsistent worker output plan") }
        let directory = models ? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true) : nil
        let media=try LocalMedia.stamps(options.media,in:directory)
        // Preserve the historical sRGB path for ordinary SDR overlays. When
        // explicitly requested, use the same precision encoding on all layers.
        let native4444 = format == .prores4444 && (settings["color"] != nil || options.underlay != nil)
        let outputColor = format == .prores4444 && !native4444 ? "srgb" : options.color
        let plate = options.underlay.flatMap { directory?.appendingPathComponent($0) }
        if let plate, LocalMedia.kind(plate.lastPathComponent)=="video" { try VideoPrecision.validateContainer(plate) }
        let cube: InputCube? = try options.inputLUT.map { name in
            guard let directory, let revision=media[name] else { throw Failure("Missing LUT") }
            return try InputCube(LocalMedia.resource(directory.appendingPathComponent(name),kind:"lut",revision:revision))
        }
        let inputKey=try options.cacheKey(media)
        let catalog = try ModuleCatalog(engine: URL(fileURLWithPath: args[0]))
        let endFrame=options.end
        let firstOutput=options.start
        let folder=url.deletingLastPathComponent()
        let files=try options.names(url.lastPathComponent).map { folder.appendingPathComponent($0) }
        let channels=options.layers.count+1
        // DXV samples have fixed size. Check the entire set before creating the first movie.
        if movieJob && format == .dxv3 {
            var need = 0
            for group in 0..<options.groups {
                let length = options.split ? options.spans[group].length : count
                let layout = DXVLayout(width:width,height:height,fps:rate,frames:length)
                need += (layout.header.count + layout.sampleBytes * length) * channels
            }
            let free = try folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
            if let free, free < need {
                throw Failure("Not enough disk space for all \(options.outputs) DXV3 files. Need \(need) bytes.")
            }
        }
        var movies=[Movie]()
        var sampleSizes = [Int64?]()
        var encoderSetup = 0.0, wait = 0.0, pixels = 0.0, submit = 0.0, verify = 0.0
        defer { for movie in movies { movie.cancel() } }
        func openGroup(_ group:Int) throws {
            guard movieJob else { return }
            let start = clock()
            defer { encoderSetup += clock()-start }
            let length=options.split ? options.spans[group].length : count
            for index in 0..<channels {
                movies.append(try Movie(url:files[group*channels+index],width:width,height:height,rate:rate,frames:length,format:format,bitrate:target,source:index == 0 ? plate : nil,transfer:options.color,native4444:native4444,cube:index == 0 ? cube : nil))
            }
        }
        try openGroup(0)
        let bakes = BakeCache(project:directory,staging:folder,count:endFrame,catalog:catalog,width:width,
                              height:height,fps:rate,source:html,inputKey:inputKey)
        let webInitStart=clock()
        let scene = try WebScene(width:width,height:height,catalog:catalog,directory:directory,
                                 bakes:bakes,options:options,media:media)
        guard scene.verifyModels(options.modelHashes) else { throw Failure("Pinned GLB changed or missing") }
        bakes.verifyModels = { [weak scene] hashes in scene?.verifyModels(hashes) == true }
        let loadStart=clock()
        if flags.contains("--svg") {
            // A standalone SVG is an image, never executable HTML.
            let payload = Data(html.utf8).base64EncodedString()
            try await scene.load("""
                <canvas width="\(width)" height="\(height)"></canvas><script>
                const image = new Image();
                image.src = "data:image/svg+xml;base64,\(payload)";
                addEventListener("ivgobo:frame", ({detail}) => detail.waitUntil(image.decode().then(() => {
                    const c = document.querySelector("canvas");
                    const g = c.getContext("2d");
                    g.clearRect(0,0,c.width,c.height);
                    g.drawImage(image,0,0,c.width,c.height);
                })));
                </script>
                """)
        } else {
            try await scene.load(html)
        }
        let loadEnd=clock()
        // For PNG, the launcher passes frame index + 1 as count, with no
        // movie offset. RenderOptions resolves both paths to absolute time.
        var firstStep = 0
        var seek = "from_zero", reason = "none"
        if firstOutput > 0 {
            if flags.contains("--replay") {
                seek = "replay"
                switch env["IVGOBO_BAKE"] {
                case "off": reason = "cache_disabled"
                case "refresh": reason = "cache_refresh"
                default: reason = "bake_unavailable"
                }
            } else if try await scene.allowsSeek() || flags.contains("--svg") {
                firstStep = firstOutput
                bakes.seekStart = firstOutput
                seek = "direct"
            } else {
                seek = "sequential"
                reason = "scene_requires_history"
            }
        }
        var captureTime = 0.0, writeTime = 0.0
        var deviceFirst:Int?,deviceLast=0,deviceMax=0
        let setup=clock()-begin
        var warmup=0.0, gaps=0.0, finalize=0.0
        var slow=[(Int,Double,Double,Bool)]()
        var segment=0, written=0
        let report = ProcessInfo.processInfo.environment["IVGOBO_PROGRESS"] == "1"
        var lastReport = 0.0, lastStage = ""
        let total = options.total
        func update(_ stage: String, _ position: Int) {
            guard report, stage != lastStage || clock()-lastReport >= 0.1 else { return }
            var state = RenderProgress(position:position,done:written,total:total,stage:stage,
                                       seek:seek,reason:reason,warmup:firstOutput-firstStep)
            var libraries = Array(scene.loadedModules.keys.sorted().prefix(28))
            if flags.contains("--svg") { libraries.insert("SVG",at:0) }
            else if scene.transfers["rgba"] != nil || scene.transfers["png"] != nil { libraries.insert("Canvas",at:0) }
            let native = scene.nativeStats
            if format == .hevc10 || format.is422 || native4444 || plate != nil || options.color != "bt709" || (integer(native["compute_passes"]) ?? 0) + (integer(native["fragment_passes"]) ?? 0) > 0 { libraries.append("Metal") }
            if (integer(native["reality_draws"]) ?? 0) > 0 { libraries.append("RealityKit") }
            state.libraries = libraries
            if let payload = try? JSONEncoder().encode(state) {
                FileHandle.standardError.write(Data("IVGOBO_PROGRESS ".utf8) + payload + Data([10]))
            }
            lastReport = clock()
            lastStage = stage
        }
        for i in firstStep..<endFrame {
            do {
                let start = clock()
                if i == options.spans[segment].end { segment += 1 }
                let selected = i >= options.spans[segment].start
                update(selected ? "rendering" : i < firstOutput ? "warmup" : "gap", i)
                let frame = try await scene.advance(index:i, fps:rate, movie:movieJob, capture:selected, direct:movieJob && format == .h264)
                if bakes.needsReplay { throw ReplayRequired() }
                let ready=clock()
                let draw=ready-start
                if options.profile, let bytes=scene.allocatedBytes {
                    if deviceFirst==nil {deviceFirst=bytes}
                    deviceLast=bytes
                    deviceMax=max(deviceMax,bytes)
                }
                captureTime += draw
                if i < firstOutput { warmup+=draw } else if !selected { gaps+=draw }
                if let frame {
                    let frames=[frame]+scene.layerFrames
                    guard selected, frames.count==channels else { throw Failure("Incomplete layer group") }
                    if movieJob {
                        if movies.isEmpty { try openGroup(segment) }
                        for channel in frames.indices { try await movies[channel].append(frames[channel],sourceIndex:i) }
                    } else {
                        for channel in frames.indices {
                            try frames[channel].pngBytes().write(to:files[channel],options:.withoutOverwriting)
                        }
                    }
                    written+=1
                }
                let output=clock()-ready
                writeTime += output
                if options.profile && (slow.count<10 || draw+output>slow.last!.1+slow.last!.2) {
                    slow.append((i,draw,output,selected))
                    slow.sort { a,b in (a.1+a.2) > (b.1+b.2) }
                    if slow.count>10 { slow.removeLast() }
                }
                if movieJob && (i+1==endFrame || (options.split && i+1==options.spans[segment].end)) {
                    let before=clock()
                    update("finishing", i+1)
                    for movie in movies {
                        try await movie.finish()
                        sampleSizes.append(movie.videoBytes)
                        wait += movie.waitSeconds
                        pixels += movie.imageSeconds + movie.prepareSeconds
                        submit += max(0, movie.appendSeconds - movie.prepareSeconds)
                        verify += movie.verifySeconds
                    }
                    movies.removeAll()
                    finalize+=clock()-before
                }
            } catch {
                if bakes.needsReplay { throw ReplayRequired() }
                throw Failure("frame \(i): \(error)")
            }
        }
        if !options.audio.isEmpty {
            let start=clock()
            try await AudioMux.apply(files:files, options:options, directory:directory, revisions:media, fps:rate)
            finalize += clock()-start
        }
        guard written==options.total, try LocalMedia.stamps(options.media,in:directory)==media else {
            throw Failure("Incomplete render or changed input media")
        }
        update("publishing", endFrame)
        writeTime += finalize
        let digest=ModuleCatalog.digest(Data(html.utf8))
        let receiptKey=try options.receiptKey(inputKey,models:scene.modelRevisions)
        var fallbackOrigin: JSON?
        var saved=true
        var outputs=[JSON]()
        var rates = JSON()
        for index in files.indices {
            let group=index/channels, channel=index%channels
            let spans=options.ranges(group:group)
            let length=spans.reduce(0){ $0+$1.length }
            var row:JSON=["file":files[index].lastPathComponent,"frames":length,"part":group+1]
            if channel>0 { row["layer"]=options.layers[channel-1] }
            if movieJob {
                if format.supportsBitrate {
                    row["target_mbps"] = Double(target ?? H264Rate.automatic(width,height))/1_000_000
                }
                if let size = sampleSizes[index] {
                    row["video_bytes"] = size
                    row["actual_mbps"] = Double(size)*8*Double(rate)/Double(length)/1_000_000
                }
                if index == 0 {
                    rates = row.filter { ["target_mbps","actual_mbps","video_bytes"].contains($0.key) }
                }
            }
            if movieJob && format.precision {
                row["bit_depth"]=format == .prores4444 ? 12 : 10
                row["color"]=outputColor
                row["chroma"]=format.chroma
            }
            if channel == 0 {
                if !options.audio.isEmpty { row["audio_sources"]=options.audio.count }
                row["underlay"]=options.underlay
            }
            if options.custom { outputs.append(row) }
            row.removeValue(forKey:"file")
            row["source"]=env["IVGOBO_SOURCE_NAME"] ?? ""
            row["source_sha256"]=digest
            row["project_scope"]=env["IVGOBO_PROJECT_SCOPE"]
            row["fps"]=rate
            row["width"]=width
            row["height"]=height
            row["ranges"]=spans.map(\.json)
            row["modules"]=scene.loadedModules
            row["format"]=movieJob ? format.rawValue : "png"
            row["alpha"]=(!movieJob || format.hasAlpha)
            if !receiptKey.isEmpty { row["inputs_sha256"]=receiptKey }
            if !ClipOrigin.attach(row,to:files[index]) {
                saved = false
                if movieJob && index == 0 { fallbackOrigin = row }
            }
        }
        // RenderLog expects the module receipt on the first stdout line.
        print(try RenderLog.line(scene.loadedModules))
        if movieJob { print("format=\(format.rawValue) tag=\(format.tag) frames=\(count)") }
        let baking = bakes.finish(models:scene.modelRevisions)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        var metrics: JSON = ["sourceHash":digest,"originSaved":saved,"transfers":scene.transfers, "bakes":baking,
                             "startFrame":firstOutput, "warmupFrames":firstOutput - firstStep,
                             "steps":endFrame - firstStep, "replayedAfterMiss":flags.contains("--replay"),
                             "captureMs":Int(captureTime*1000), "outputMs":Int(writeTime*1000),
                             "workerPeakMiB":Int(usage.ru_maxrss)/1048576]
        if movieJob && format.precision {
            metrics["outputBitDepth"]=format == .prores4444 ? 12 : 10
            metrics["outputChroma"]=format.chroma
            metrics["outputTransfer"]=outputColor=="srgb" ? "sRGB" : options.color=="pq" ? "PQ" : options.color=="hlg" ? "HLG" : "BT.709"
            metrics["inputLUTSize"]=cube?.side
            metrics["nativeUnderlay"]=plate != nil
            if scene.underlayReadAsImage {
                metrics["underlayReadAsImage"]=true
                metrics["underlayNote"]="The scene also read the native still as 8-bit sRGB using detail.image."
            }
        }
        metrics["audioSources"]=options.audio.count
        // RSS also counts shared and reclaimable pages. Report the process
        // footprint separately without querying Mach during each frame.
        var resource = rusage_info_v4()
        let status = withUnsafeMutablePointer(to:&resource) { ptr in
            ptr.withMemoryRebound(to:rusage_info_t?.self,capacity:1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        if status == 0 {
            metrics["workerPeakFootprintMiB"] = Int(resource.ri_lifetime_max_phys_footprint / 1048576)
        }
        let stamps = files.compactMap { RenderLog.stamp($0) }
        guard stamps.count == files.count else { throw Failure("Incomplete renderer output") }
        metrics["fileStamps"] = stamps
        metrics["dimensions"] = [width,height,rate]
        metrics["frameCount"] = options.total
        metrics["still"] = !movieJob
        if !scene.modelRevisions.isEmpty { metrics["model_sha256"] = scene.modelRevisions }
        if !media.isEmpty { metrics["input_stamps"] = media }
        metrics["fallback_origin"] = fallbackOrigin
        metrics.merge(rates) { _, new in new }
        metrics["seek_mode"] = seek
        metrics["warmup_reason"] = reason
        if !outputs.isEmpty { metrics["outputs"]=outputs }
        if options.spans.count>1 { metrics["gapFrames"]=endFrame-firstOutput-written }
        if options.profile {
            let worst:[JSON]=slow.map { entry in
                ["frame":entry.0,"capture_ms":entry.1*1000,"write_ms":entry.2*1000,
                 "total_ms":(entry.1+entry.2)*1000,"selected":entry.3]
            }
            var native=scene.nativeStats
            if let deviceFirst {
                native["device_first_bytes"]=deviceFirst
                native["device_last_bytes"]=deviceLast
                native["device_peak_frame_bytes"]=deviceMax
            }
            let startup:JSON=["before_web_ms":(webInitStart-begin)*1000,
                              "web_init_ms":(loadStart-webInitStart)*1000,"web_load_ms":(loadEnd-loadStart)*1000,
                              "seek_ms":max(0,setup-(loadEnd-begin))*1000]
            metrics["profile"]=["setup_ms":setup*1000,"startup":startup,
                "worker_ms":(clock()-begin)*1000,"warmup_ms":warmup*1000,"gaps_ms":gaps*1000,
                "selected_ms":max(0,captureTime-warmup-gaps)*1000,"append_ms":max(0,writeTime-finalize)*1000,
                "finish_ms":finalize*1000,"slowest":worst,"models":scene.modelStats,"media":scene.inputStats,
                "native":native,"web":scene.webStats] as JSON
            if movieJob {
                metrics["encoder"] = ["setup_ms":encoderSetup*1000,"wait_ms":wait*1000,
                    "pixels_ms":pixels*1000,"submit_ms":submit*1000,
                    "finish_ms":max(0,finalize-verify)*1000,"verify_ms":verify*1000]
            }
        }
        let receipt = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        print("IVGOBO_RENDER " + String(decoding:receipt,as:UTF8.self))
        print(String(format: "steps=%d capture_s=%.3f output_s=%.3f worker_peak_MiB=%.1f",
            endFrame - firstStep, captureTime, writeTime, Double(usage.ru_maxrss) / 1048576))
    }
}
