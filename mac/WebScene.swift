import Foundation
import WebKit

/// A fresh, ephemeral document for each job. The host provides a frame clock
/// but leaves the contents and structure of the scene entirely to its author.
@MainActor
final class WebScene: NSObject, WKNavigationDelegate {
    // Observe actual program use, not speculative compiles. Leave library
    // callbacks and the GL error queue alone. Recheck after each relink.
    private static let shaderDiagnostics = #"""
    (() => {
      function installDiagnostics() {
        // Never request another context or claim an uninitialized canvas.
        const gl = new WeakMap(), gpu = new WeakMap(), devices = new WeakMap();
        for (const type of [self.HTMLCanvasElement, self.OffscreenCanvas]) {
            const proto = type?.prototype;
            if (!proto?.getContext) continue;
            const getContext = proto.getContext;
            proto.getContext = function() {
                const context = getContext.apply(this,arguments);
                if (typeof context?.isContextLost === "function" && typeof context.useProgram === "function")
                    gl.set(this,context);
                return context;
            };
        }
        const proto = self.GPUCanvasContext?.prototype;
        if (proto?.configure && proto.unconfigure) {
            const {configure,unconfigure} = proto;
            proto.configure = function(config) {
                const result = configure.apply(this,arguments);
                const device = this.getConfiguration?.()?.device ?? config.device;
                let state = devices.get(device);
                if (!state) {
                    state = {};
                    devices.set(device,state);
                    device.lost.then(info => {
                        if (info.reason !== "destroyed")
                            state.lost = "WebGPU device lost: " + (info.message || info.reason || "unknown");
                    });
                    device.addEventListener("uncapturederror",event => {
                        // Allow author handlers and scoped validation probes.
                        queueMicrotask(() => {
                            if (!event.defaultPrevented)
                                state.error ||= "WebGPU uncaptured error: " + (event.error?.message || "unknown");
                        });
                    });
                }
                gpu.set(this.canvas,state);
                return result;
            };
            proto.unconfigure = function() {
                const result = unconfigure.apply(this,arguments);
                gpu.delete(this.canvas);
                return result;
            };
        }
        self.ivgoboCheckGPU = canvas => {
            if (self.__ivgoboShaderError) throw Error(self.__ivgoboShaderError);
            if (gl.get(canvas)?.isContextLost()) throw Error("WebGL context lost on captured canvas");
            const state = gpu.get(canvas);
            if (state?.lost || state?.error) throw Error((state.lost || state.error).slice(0,1200));
        };
        const linked = new WeakSet();
        for (const type of [self.WebGLRenderingContext, self.WebGL2RenderingContext]) {
            const proto = type?.prototype;
            if (!proto || !Object.hasOwn(proto,"useProgram")) continue;
            const {useProgram,linkProgram} = proto;
            proto.linkProgram = function(program) {
                linked.delete(program);
                return linkProgram.apply(this,arguments);
            };
            proto.useProgram = function(program) {
                const result = useProgram.apply(this,arguments);
                if (!program || linked.has(program) || self.__ivgoboShaderError) return result;
                if (this.getProgramParameter(program,this.LINK_STATUS) === true) {
                    linked.add(program);
                    return result;
                }
                if (this.isContextLost() || !this.isProgram(program)) return result;
                const messages = [];
                for (const shader of this.getAttachedShaders(program) || []) {
                    if (this.getShaderParameter(shader,this.COMPILE_STATUS) !== false) continue;
                    const stage = this.getShaderParameter(shader,this.SHADER_TYPE) === this.VERTEX_SHADER
                        ? "vertex" : "fragment";
                    const src = this.getShaderSource(shader) || "";
                    const name = src.match(/^\s*#define\s+SHADER_NAME[ \t]+([\w.-]{1,80})/m)?.[1];
                    const log = this.getShaderInfoLog(shader) || "Compilation failed";
                    messages.push(stage + (name ? " " + name : "") + ": " + log.slice(0,540));
                }
                const info = this.getProgramInfoLog(program);
                if (info || !messages.length) messages.push("link: " + (info || "Program is not linked").slice(0,300));
                self.__ivgoboShaderError = "WebGL shader error: " + messages.join(" | ");
                return result;
            };
        }
      }
      installDiagnostics();
      // Opt in at Blob construction. Keep Worker URLs, script type, imports,
      // execution order, message protocol and lifecycle under scene control.
      self.ivgoboWorkerDiagnostics = "(" + installDiagnostics.toString() + ")();\n";
    })();
    """#
    private let web: WKWebView
    private let models: ModelServer?
    func verifyModels(_ expected:[String:String]) -> Bool {
        expected.isEmpty || models?.verify(expected) == true
    }
    var modelRevisions: [String:String] { models?.digests ?? [:] }
    var modelStats:JSON { ["reads":models?.readCount ?? 0,"bytes":models?.byteCount ?? 0,"load_ms":(models?.seconds ?? 0)*1000] }
    private let inputs:MediaBridge?
    var underlayReadAsImage:Bool { inputs?.underlayReadAsImage ?? false }
    var inputStats:JSON {
        ["frames":inputs?.transfers ?? 0,"bytes":inputs?.bytesSent ?? 0,
         "prepare_ms":(inputs?.preparationSeconds ?? 0)*1000]
    }
    private let modules: ModuleServer
    var loadedModules: [String: String] { modules.loaded }
    private let layers: NativeLayers
    var nativeStats: JSON { layers.stats }
    private let pixels: PixelTransfer
    private let timing: Bool
    private var eventMS = 0.0, transferMS = 0.0
    private var readMS=0.0, submitMS=0.0, pngMS=0.0
    private var textureReadMS=0.0, textureSendMS=0.0
    var webStats: JSON {
        ["scene_ms":eventMS,"output_ms":transferMS,"rgba_read_ms":readMS,
         "texture_read_ms":textureReadMS,"texture_send_ms":textureSendMS,
         "rgba_send_ms":submitMS,"png_encode_ms":pngMS]
    }
    var allocatedBytes: Int? { layers.allocatedBytes }
    private let requestedLayers:[String]
    private let paramsJSON:String
    private(set) var layerFrames=[RenderedFrame]()
    let bakes: BakeCache
    private(set) var transfers = [String: Int]()
    private let imports: String
    private let documentURL = URL(string: "ivgobo://scene/")!
    private var navigation: CheckedContinuation<Void, Error>?
    private let width: Int
    private let height: Int

    init(width: Int, height: Int, catalog: ModuleCatalog, directory: URL?, bakes: BakeCache,
         options:RenderOptions, media:[String:String]) throws {
        timing=options.profile
        requestedLayers=options.layers
        paramsJSON=String(decoding:try JSONSerialization.data(withJSONObject:options.params,options:[.sortedKeys]),as:UTF8.self)
        self.bakes = bakes
        modules = ModuleServer(catalog: catalog)
        imports = try catalog.mapTag
        self.width = width
        self.height = height
        layers = NativeLayers(width:width,height:height)
        pixels = PixelTransfer(width, height)
        let config = WKWebViewConfiguration()
        inputs=media.isEmpty ? nil : MediaBridge(directory:directory,revisions:media)
        if let inputs {
            inputs.allow8Bit = options.allow8Bit
            inputs.underlay = options.underlay
            config.setURLSchemeHandler(inputs,forURLScheme:"ivmedia")
            config.userContentController.addScriptMessageHandler(inputs,contentWorld:.page,name:"ivMedia")
        }
        config.userContentController.addScriptMessageHandler(VectorBridge(directory:directory, selected:media), contentWorld: .page, name: "ivText")
        config.userContentController.addScriptMessageHandler(bakes, contentWorld: .page, name: "ivBake")
        config.setURLSchemeHandler(pixels, forURLScheme: "ivframe")
        config.setURLSchemeHandler(layers, forURLScheme: "ivsurface")
        config.setURLSchemeHandler(bakes, forURLScheme: "ivbake")
        config.userContentController.addScriptMessageHandler(layers,contentWorld:.page,name:"ivSurface")
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(modules, forURLScheme: "ivmodule")
        models = directory.map { ModelServer(directory: $0) }
        if let models {
            config.setURLSchemeHandler(models, forURLScheme: "ivasset")
        }
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let diagnostics = """
            \(NativeBridge.staging)
            \(Self.shaderDiagnostics)
            window.__ivgoboError = null;
            window.__ivgoboStills = new Map();
            window.__ivgoboFontURLs = new Map();
            window.addEventListener("error", event => {
                window.__ivgoboError ||= (event.message || "Resource error") +
                    " at " + (event.lineno || "?") + ":" + (event.colno || "?");
            }, true);
            window.addEventListener("unhandledrejection", event => {
                window.__ivgoboError ||= String(event.reason);
            });
            """
        config.userContentController.addUserScript(WKUserScript(
            source: diagnostics, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: height),
                        configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    func load(_ source: String) async throws {
        let policy = "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob: ivmodule:; " +
            "style-src 'unsafe-inline'; img-src data: blob:; font-src data: blob:; " +
            "connect-src ivmodule: ivmedia: ivasset: ivframe: ivbake: ivsurface: blob: data:; media-src data: blob:; worker-src blob:; base-uri 'none'; form-action 'none'"
        let header = "<!doctype html><meta charset=utf-8><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
        try await withCheckedThrowingContinuation { (pending: CheckedContinuation<Void, Error>) in
            navigation = pending
            if web.loadHTMLString(header + imports + source, baseURL: documentURL) == nil {
                complete(.failure(Failure("Cannot load the document")))
            }
        }
        // WKNavigationDelegate can report completion before an inline ES
        // module has finished importing. Even frame zero needs this barrier.
        _ = try await web.callAsyncJavaScript("""
            if (document.readyState !== "complete") {
                await new Promise(resolve => window.addEventListener("load", resolve, {once:true}));
            }
            """, arguments: [:], in: nil, contentWorld: .page)
        // A static HarfBuzz import uses top-level await for the local WASM.
        // Document load alone does not wait for its dependent scene to run.
        if modules.loaded["harfbuzzjs"] != nil {
            _ = try await web.callAsyncJavaScript("""
                const hb = await import("harfbuzzjs");
                await hb.ready;
                """, arguments: [:], in: nil, contentWorld: .page)
        }
    }

    func allowsSeek() async throws -> Bool {
        let result = try await web.callAsyncJavaScript("""
            await document.fonts.ready;
            return window.ivgoboSeek === true;
            """, arguments: [:], in: nil, contentWorld: .page)
        return result as? Bool == true
    }

    private func complete(_ result: Result<Void, Error>) {
        navigation?.resume(with: result)
        navigation = nil
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let initial = navigation != nil && (url == documentURL || url?.absoluteString == "about:blank")
        decisionHandler(initial ? .allow : .cancel)
        if !initial { complete(.failure(Failure("Unexpected document navigation"))) }
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        complete(.success(()))
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        complete(.failure(error))
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        complete(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        complete(.failure(Failure("WebKit process stopped")))
    }

    func advance(index: Int, fps: Int, movie: Bool, capture: Bool, direct: Bool = false) async throws -> RenderedFrame? {
        layers.frame = (index,fps)
        bakes.index = index
        layerFrames.removeAll()
        pixels.layers = requestedLayers.count
        pixels.accepting = (movie || !requestedLayers.isEmpty) && capture
        defer { layers.frame = nil; bakes.index = nil; pixels.reset() }
        let script = """
            try {
                if (window.__ivgoboShaderError || window.__ivgoboError) throw Error(window.__ivgoboShaderError || window.__ivgoboError);
                await document.fonts.ready;
                const pending = [];
                let output;
                const named = new Map();
                const media = async args => {
                    const api = window.webkit.messageHandlers.ivMedia;
                    if (!api) throw Error("Pass project filenames in the render media list");
                    return await api.postMessage(args);
                };
                const resource = async (kind,file) => {
                    const r = await media({kind,file});
                    const response = await fetch(r.url);
                    if (!response.ok) throw Error("Cannot load project resource");
                    return kind === "lut" ? response.text() : response.arrayBuffer();
                };
                const readSurface = async r => {
                    const response = await fetch(r.url);
                    if (!response.ok) throw Error("Cannot transfer pixels");
                    const rgba = new Uint8ClampedArray(await response.arrayBuffer());
                    const c = document.createElement("canvas");
                    c.width = r.width;
                    c.height = r.height;
                    c.getContext("2d").putImageData(new ImageData(rgba,r.width,r.height),0,0);
                    c.sourceTime = r.time;
                    return c;
                };
                const raster = async (kind,file,time) => readSurface(await media({kind,file,time}));
                const surfaces = new WeakMap();
                const toCanvas = async (url, w = width, h = height) => {
                    const img = new Image();
                    img.src = url;
                    await img.decode();
                    const c = document.createElement("canvas");
                    c.width = w;
                    c.height = h;
                    c.getContext("2d").drawImage(img,0,0,w,h);
                    return c;
                };
                const native = spec => {
                    const json = JSON.stringify(spec);
                    const layer = {
                        async canvas({transfer="rgba"}={}) {
                            if (transfer!=="rgba" && transfer!=="png") throw Error("Choose rgba or png transfer");
                            const result = await window.webkit.messageHandlers.ivSurface.postMessage({surface:json,transfer});
                            return transfer==="png" ? toCanvas(result) : readSurface(result);
                        }
                    };
                    surfaces.set(layer,json);
                    return layer;
                };
                \(VectorBridge.script)
                \(NativeBridge.script)
                const encode = value => JSON.stringify(value, (_, v) => {
                    if (typeof v === "number" && !Number.isFinite(v) ||
                        ["undefined","function","symbol","bigint"].includes(typeof v) ||
                        (v && typeof v === "object" && !Array.isArray(v) &&
                         ![Object.prototype,null].includes(Object.getPrototypeOf(v)))) {
                        throw Error("Use finite numbers, plain JSON objects and arrays for bakes");
                    }
                    return v;
                });
                const bake = async (kind, id, options, producer) => {
                    const isLayer = kind === "layer";
                    const allowed = isLayer ? ["shared","inputs","size","still"] : ["shared","inputs","resolutionIndependent"];
                    if (typeof producer !== "function" || typeof id !== "string" ||
                        options === null || typeof options !== "object" || Array.isArray(options) ||
                        Object.keys(options).some(k => !allowed.includes(k)) ||
                        ("shared" in options && typeof options.shared !== "boolean") ||
                        ("still" in options && typeof options.still !== "boolean") ||
                        ("resolutionIndependent" in options && typeof options.resolutionIndependent !== "boolean") ||
                        (options.shared && !("inputs" in options))) {
                        throw Error("Invalid bake options. Declare inputs for shared bakes. Use size and still only on layers, resolutionIndependent only on data.");
                    }
                    const size = isLayer && "size" in options ? options.size : [width,height];
                    if (!Array.isArray(size) || size.length !== 2 ||
                        ![size[0],size[1]].every(v=>Number.isInteger(v) && v>=1 && v<=8192) ||
                        size[0]*size[1]>16777216) throw Error("Invalid bake layer size. Use [width, height].");
                    const [w,h] = size;
                    const shared = options.shared === true, still = isLayer && options.still === true;
                    const independent = !isLayer && options.resolutionIndependent === true;
                    const keys = [Function.prototype.toString.call(producer), "inputs" in options ? options.inputs : null];
                    if (still || w !== width || h !== height) keys.push([w,h,still]);
                    const recipe = encode(keys);
                    const stored = window.__ivgoboStills.get(id);
                    if (stored) {
                        if (!still || stored.recipe !== recipe || stored.shared !== shared)
                            throw Error("Use stable inputs and a unique ID for a still layer");
                        return stored.value;
                    }
                    const value = bakeSample({kind,id,recipe,shared,still,independent,w,h},producer);
                    if (still) window.__ivgoboStills.set(id,{recipe,shared,value});
                    return value;
                };
                const bakeSample = async (spec, producer) => {
                    const {kind,id,w,h} = spec;
                    const request = payload => window.webkit.messageHandlers.ivBake.postMessage({index,id,...payload});
                    const entry = await request(spec);
                    if (entry.hit !== undefined) return JSON.parse(entry.hit);
                    if (entry.download) {
                        const data = await (await fetch(entry.download)).arrayBuffer();
                        if (kind === "buffer") return data;
                        const surface = document.createElement("canvas");
                        surface.width = w;
                        surface.height = h;
                        surface.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(data),w,h),0,0);
                        return surface;
                    }
                    let value = await producer();
                    if (kind === "data") {
                        const text = encode(value);
                        if (entry.save) await request({save:text});
                        return JSON.parse(text);
                    }
                    if (kind === "buffer") {
                        const bytes = ArrayBuffer.isView(value)
                            ? new Uint8Array(value.buffer,value.byteOffset,value.byteLength)
                            : value instanceof ArrayBuffer ? new Uint8Array(value) : null;
                        if (!bytes) throw Error("Return an ArrayBuffer, DataView or typed array for bakeBuffer");
                        if (!entry.upload) return bytes.slice().buffer;
                        // A header alone lets the host retire an oversized track without uploading it.
                        const oversized = bytes.length > \(BakeCache.maxBuffer);
                        const packet = new Uint8Array(4 + (oversized ? 0 : bytes.length));
                        new DataView(packet.buffer).setUint32(0,Math.min(bytes.length,0xffffffff));
                        const result = oversized ? bytes.slice().buffer : packet.buffer;
                        if (!oversized) packet.set(bytes,4);
                        const reply = await fetch(entry.upload,{method:"POST",body:packet.buffer});
                        await reply.arrayBuffer();
                        return oversized ? result : packet.buffer.slice(4);
                    }
                    if (surfaces.has(value)) value = await value.canvas();
                    if (value instanceof SVGSVGElement) value = await svgCanvas(value,{width:w,height:h});
                    if (!(value instanceof HTMLCanvasElement) &&
                        !(typeof OffscreenCanvas === "function" && value instanceof OffscreenCanvas))
                        throw Error("Return a canvas, SVG root or native layer for bakeLayer");
                    if (value.width !== w || value.height !== h)
                        throw Error("Bake layer dimensions must match its size or the output dimensions");
                    const layer = document.createElement("canvas");
                    layer.width = w;
                    layer.height = h;
                    const ctx = layer.getContext("2d", {willReadFrequently:true});
                    window.ivgoboCheckGPU(value);
                    ctx.drawImage(value,0,0);
                    if (entry.upload) {
                        const pixels = ctx.getImageData(0,0,w,h).data.buffer;
                        const reply = await fetch(entry.upload,{method:"POST",body:pixels});
                        await reply.arrayBuffer();
                    }
                    return layer;
                };
                const asPNG = async surface => {
                    if (surface instanceof HTMLCanvasElement) return surface.toDataURL("image/png");
                    const blob = await surface.convertToBlob({type:"image/png"});
                    return await new Promise((resolve, reject) => {
                        const reader = new FileReader();
                        reader.onload = () => resolve(reader.result);
                        reader.onerror = () => reject(reader.error);
                        reader.onabort = () => reject(Error("Canvas PNG read aborted"));
                        reader.readAsDataURL(blob);
                    });
                };
                // Assign whole ticks to (previous frame, current frame]. No accumulated floating point time.
                const fixedSteps = hz => {
                    if (!Number.isSafeInteger(hz) || hz < 1 || hz > 1000000)
                        throw Error("Expected an integer simulation frequency from 1 to 1000000 Hz");
                    const start = Math.floor(Math.max(0,index-1)*hz/fps);
                    const end = Math.floor(index*hz/fps);
                    const dt = 1/hz;
                    return {start, end, count:end-start, dt, alpha:(index*hz % fps)/fps,
                        *[Symbol.iterator]() {
                            for (let tick=start+1;tick<=end;tick++) yield {tick, dt, time:tick/hz};
                        }
                    };
                };
                const tick = timing ? performance.now.bind(performance) : () => 0;
                const issued = tick();
                window.dispatchEvent(new CustomEvent("ivgobo:frame", { detail: {
                    index, fps, time: index / fps, width, height, capture, fixedSteps,
                    params: JSON.parse(paramsJSON), requestedLayers: layerNames.slice(),
                    image: file => raster("image",file,0),
                    lut: file => resource("lut",file),
                    fontBytes: file => resource("font",file),
                    async fontURL(file) {
                        const urls = window.__ivgoboFontURLs;
                        if (!urls.has(file)) {
                            // The ephemeral document owns the blob URL. All frames
                            // share it so Troika can reuse its parsed font and atlas.
                            const load = resource("font",file).then(bytes =>
                                URL.createObjectURL(new Blob([bytes],{type:"font/" + file.slice(-3).toLowerCase()}))
                            ).catch(error => { urls.delete(file); throw error; });
                            urls.set(file,load);
                        }
                        return urls.get(file);
                    },
                    async shapeText(options) {
                        const {shapeRun} = await import("harfbuzzjs/ivgobo");
                        return shapeRun(options, file => resource("font",file));
                    },
                    async font(file,family,descriptors={}) {
                        const face = new FontFace(family,await resource("font",file),descriptors);
                        await face.load();
                        document.fonts.add(face);
                        return face;
                    },
                    videoFrame: (file,time=index/fps) => raster("video",file,time),
                    audio: (file,{time=index/fps,samples=2048,bands=32}={}) =>
                        media({kind:"audio",file,time,samples,bands}),
                    setLayer(name, surface) {
                        if (!capture || !layerNames.includes(name)) return;
                        if (named.has(name)) throw Error("Duplicate layer: "+name);
                        named.set(name,surface);
                    },
                    bake: (id, options, producer) => bake("data",id,options,producer),
                    bakeLayer: (id, options, producer) => bake("layer",id,options,producer),
                    bakeBuffer: (id, options, producer) => bake("buffer",id,options,producer),
                    waitUntil: promise => pending.push(Promise.resolve(promise)),
                    metal: options => native({metal:options}),
                    reality: options => native({reality:options}),
                    svgCanvas, svgSnapshot, texture, staticTexture, realityMesh,
                    textPaths: options => window.webkit.messageHandlers.ivText.postMessage(options),
                    setOutput(surface) {
                        if (!surfaces.has(surface) && !(surface instanceof SVGSVGElement) &&
                            !(surface instanceof HTMLCanvasElement) &&
                            !(typeof OffscreenCanvas === "function" && surface instanceof OffscreenCanvas))
                            throw Error("Expected a canvas, OffscreenCanvas, SVG root or native layer");
                        output = surface;
                    }
                }}));
                await Promise.all(pending);
                await document.fonts.ready;
                if (window.__ivgoboShaderError || window.__ivgoboError) throw Error(window.__ivgoboShaderError || window.__ivgoboError);
                const drawn = tick();
                let readMS=0, sendMS=0, pngMS=0;
                const measured = result => timing ? [result, drawn-issued, tick()-drawn, readMS, sendMS, pngMS, textureReadMS, textureSendMS] : result;
                if (capture) for (const [slot, name] of layerNames.entries()) {
                    let layer = named.get(name);
                    if (!layer) throw Error("Missing requested layer: "+name);
                    if (surfaces.has(layer)) layer = await layer.canvas();
                    if (layer instanceof SVGSVGElement) layer = await svgCanvas(layer);
                    if (layer.width!==width || layer.height!==height) throw Error("Wrong layer size: "+name);
                    const copy = document.createElement("canvas");
                    copy.width = width; copy.height = height;
                    const ctx = copy.getContext("2d",{willReadFrequently:true});
                    window.ivgoboCheckGPU(layer);
                    ctx.drawImage(layer,0,0);
                    const bytes = ctx.getImageData(0,0,width,height).data.buffer;
                    const response=await fetch("ivframe://local/layer"+slot,{method:"POST",body:bytes});
                    if (await response.text()!=="accepted") throw Error("Layer transfer failed: "+name);
                }
                if (surfaces.has(output)) return measured("native:" + surfaces.get(output));
                if (!capture) return measured("skip");
                let canvas = output || document.querySelector("canvas[data-ivgobo-output],svg[data-ivgobo-output]") ||
                             document.querySelector("canvas") || document.querySelector("svg");
                if (!canvas) throw Error("No canvas or SVG in the document");
                if (canvas instanceof SVGSVGElement) canvas = await svgCanvas(canvas);
                window.ivgoboCheckGPU(canvas);
                if (canvas.width !== width || canvas.height !== height)
                    throw Error("Unexpected canvas size " + canvas.width + "x" + canvas.height);
                if (movie && !window.__ivgoboNoBinary) {
                    try {
                        let ctx = canvas.getContext("2d");
                        if (!ctx) {
                            // Reuse only the private transfer surface. The scene keeps ownership of its canvases.
                            let stage = window.__ivgoboTransfer;
                            if (!stage || stage.width !== width || stage.height !== height) {
                                stage = window.__ivgoboTransfer = document.createElement("canvas");
                                stage.width = width;
                                stage.height = height;
                            }
                            ctx = stage.getContext("2d", {willReadFrequently:true});
                            ctx.clearRect(0,0,width,height);
                            ctx.drawImage(canvas,0,0);
                        }
                        if (ctx && (ctx.getContextAttributes?.().colorSpace ?? "srgb") === "srgb") {
                            const startRead = tick();
                            const rgba = ctx.getImageData(0, 0, width, height);
                            readMS = tick()-startRead;
                            if (rgba.data instanceof Uint8ClampedArray && rgba.colorSpace === "srgb") {
                                const startSend = tick();
                                const r = await fetch("ivframe://local/output", {method:"POST",body:rgba.data.buffer});
                                const accepted = await r.text() === "accepted";
                                sendMS = tick()-startSend;
                                if (accepted) return measured("pixels");
                                window.__ivgoboNoBinary = true;
                            }
                        }
                    } catch { window.__ivgoboNoBinary = true; }
                }
                const startPNG=tick();
                const png=await asPNG(canvas);
                pngMS=tick()-startPNG;
                return measured(png);
            } catch (error) {
                return "error: " + (window.__ivgoboShaderError || String(error));
            }
            """
        let value = try await web.callAsyncJavaScript(script,
            arguments: ["index": index, "fps": fps, "width": width, "height": height, "timing":timing,
                        "capture": capture, "movie": movie, "paramsJSON":paramsJSON, "layerNames":requestedLayers], in: nil, contentWorld: .page)
        let parts = value as? [Any]
        if timing, let parts, parts.count == 8 {
            let times = parts.dropFirst().compactMap { $0 as? Double }
            if times.count == 7 && times.allSatisfy({(0...86_400_000).contains($0)}) {
                eventMS += times[0]
                transferMS += times[1]
                readMS += times[2]
                submitMS += times[3]
                pngMS += times[4]
                textureReadMS += times[5]
                textureSendMS += times[6]
            }
        }
        guard let message = (parts?.first ?? value) as? String else { throw Failure("No frame response") }
        if message.hasPrefix("error: ") {
            let issue = models?.lastIssue.map { " GLB: " + $0 } ?? ""
            throw Failure(String(message.prefix(1600)) + issue)
        }
        if !capture && message == "skip" { return nil }
        if capture {
            for i in requestedLayers.indices { layerFrames.append(.pixels(try pixels.take("/layer\(i)"))) }
        }
        if message == "pixels" {
            transfers["rgba", default: 0] += 1
            return .pixels(try pixels.take())
        }
        if message.hasPrefix("native:") {
            if capture { transfers["native", default: 0] += 1 }
            let data = try await layers.render(String(message.dropFirst(7)),capture:capture,direct:direct)
            return capture ? data : nil
        }
        let prefix = "data:image/png;base64,"
        guard message.hasPrefix(prefix),
              let data = Data(base64Encoded: String(message.dropFirst(prefix.count))) else {
            throw Failure("Canvas PNG transfer failed")
        }
        transfers["png", default: 0] += 1
        return .png(data)
    }
}
