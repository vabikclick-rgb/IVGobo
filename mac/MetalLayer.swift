import Foundation
import Metal

/// Full-screen passes share one command buffer. User code never receives
/// addresses, writable host buffers or references to another scene's textures.
@MainActor
final class MetalLayer {
    enum Stage: String, Decodable { case fragment, compute }
    enum Reference: Decodable {
        case frame(String), pass(Int)
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let index = try? value.decode(Int.self) { self = .pass(index) }
            else { self = .frame(try value.decode(String.self)) }
        }
    }
    struct Pass: Decodable {
        let source, entry: String?
        let stage: Stage?
        let values: [Float]?
        let textures: [Reference]?
        let format: String?
    }
    struct Input: Decodable {
        let source, entry: String?
        let stage: Stage?
        let values: [Float]?
        let textures: [Reference]?
        let passes: [Pass]?
    }
    private struct Key: Hashable {
        let source, entry: String
        let stage: Stage
        let format: MTLPixelFormat
    }
    private enum Pipeline {
        case fragment(MTLRenderPipelineState)
        case compute(MTLComputePipelineState)
    }
    private struct Program {
        let pipeline: Pipeline
        let inputs: Int
    }
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let target: MTLTexture
    private var programs = [Key:Program]()
    private var sources = [String:MTLLibrary]()
    private var scratch = [MTLTexture]()
    private var inCommand = Set<ObjectIdentifier>()

    init(device: MTLDevice, width: Int, height: Int) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw Failure("Cannot create Metal queue") }
        self.queue = queue
        target = try NativeLayers.surface(device,width,height,srgb:false)
    }

    private func library(_ source: String) throws -> MTLLibrary {
        if let item = sources[source] { return item }
        guard !source.isEmpty, source.utf8.count <= 256*1024, !source.utf8.contains(0) else {
            throw Failure("Invalid Metal source")
        }
        let code = source.replacingOccurrences(of: "#include <metal_stdlib>", with: "")
        guard !code.contains("#"), !code.contains("%:") else {
            throw Failure("Use self-contained Metal source. The Metal standard library is already included.")
        }
        let prefix = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 ivgoboFullScreen(uint id [[vertex_id]]) {
            return float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0.0, 1.0);
        }
        #line 1

        """
        let result: MTLLibrary
        do { result = try device.makeLibrary(source: prefix + code, options: nil) }
        catch { throw Failure("Metal compilation failed. " + String(error.localizedDescription.prefix(1400))) }
        if sources.count >= 32 { sources.removeAll() }
        sources[source] = result
        return result
    }

    private func validate(_ bindings: [MTLBinding], compute: Bool) throws -> Int {
        var slots = 0, output = false
        for binding in bindings {
            if let buffer = binding as? MTLBufferBinding {
                guard buffer.index == 0, buffer.access == .readOnly, buffer.bufferDataSize <= 4096 else {
                    throw Failure("Metal accepts one read-only constant buffer at index 0 up to 4096 bytes")
                }
            } else if let t = binding as? MTLTextureBinding {
                guard t.textureType == .type2D, !t.isDepthTexture, t.arrayLength == 1,
                      t.textureDataType == .float || t.textureDataType == .half else {
                    throw Failure("Use individual 2D float or half Metal textures")
                }
                if compute && t.index == 0 {
                    guard t.access == .writeOnly else { throw Failure("Metal compute texture 0 must be write-only") }
                    output = true
                } else {
                    guard t.access == .readOnly else { throw Failure("Metal input textures must be read-only") }
                    slots = max(slots, t.index + (compute ? 0 : 1))
                }
            } else {
                throw Failure("Unsupported Metal binding. Use buffer 0, 2D textures and constexpr samplers.")
            }
        }
        if compute && !output { throw Failure("Metal compute requires a write-only output at texture 0") }
        return slots
    }

    private func compile(_ key: Key) throws -> Program {
        if let program = programs[key] { return program }
        guard !key.entry.isEmpty, key.entry.utf8.count <= 256, !key.entry.utf8.contains(0) else {
            throw Failure("Invalid Metal function name")
        }
        let lib = try library(key.source)
        let function = lib.makeFunction(name:key.entry)
        let opts: MTLPipelineOption = [.bindingInfo,.bufferTypeInfo]
        let program: Program
        switch key.stage {
        case .fragment:
            guard let vertex = lib.makeFunction(name:"ivgoboFullScreen"),
                  let function, function.functionType == .fragment else {
                throw Failure("Missing Metal fragment function \(key.entry)")
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = function
            descriptor.colorAttachments[0].pixelFormat = key.format
            if #available(macOS 15.0, *) { descriptor.shaderValidation = .enabled }
            var reflection: MTLRenderPipelineReflection?
            let state = try device.makeRenderPipelineState(descriptor:descriptor,options:opts,reflection:&reflection)
            guard let reflection, reflection.vertexBindings.isEmpty else { throw Failure("Invalid Metal vertex bindings") }
            program = Program(pipeline:.fragment(state),inputs:try validate(reflection.fragmentBindings,compute:false))
        case .compute:
            guard let function, function.functionType == .kernel else {
                throw Failure("Missing Metal compute kernel \(key.entry)")
            }
            let descriptor = MTLComputePipelineDescriptor()
            descriptor.computeFunction = function
            if #available(macOS 15.0, *) { descriptor.shaderValidation = .enabled }
            var reflection: MTLComputePipelineReflection?
            let state = try device.makeComputePipelineState(descriptor:descriptor,options:opts,reflection:&reflection)
            guard let reflection else { throw Failure("Missing Metal compute reflection") }
            program = Program(pipeline:.compute(state),inputs:try validate(reflection.bindings,compute:true))
        }
        if programs.count >= 64 { programs.removeAll() }
        programs[key] = program
        return program
    }

    private func temporary(_ format: MTLPixelFormat, excluding live: [Int:MTLTexture]) throws -> MTLTexture {
        func free(_ item: MTLTexture) -> Bool { !live.values.contains { $0 === item } }
        if let item = scratch.first(where:{ $0.pixelFormat == format && free($0) }) {
            inCommand.insert(ObjectIdentifier(item))
            return item
        }
        // Metal retains all encoded resources until the command completes.
        // Discard only unused cache entries from earlier commands.
        scratch.removeAll { !inCommand.contains(ObjectIdentifier($0)) }
        let size = target.width * target.height * (format == .rgba16Float ? 8 : 4)
        guard scratch.reduce(size, { $0 + $1.allocatedSize }) <= 384 << 20 else {
            throw Failure("Metal intermediate textures exceed 384 MiB. Use fewer live outputs or smaller frames.")
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:target.width,
                                                            height:target.height,mipmapped:false)
        desc.usage = [.renderTarget,.shaderRead,.shaderWrite]
        desc.storageMode = .private
        guard let result = device.makeTexture(descriptor:desc) else { throw Failure("Cannot allocate Metal pass texture") }
        scratch.append(result)
        inCommand.insert(ObjectIdentifier(result))
        return result
    }

    func draw(_ input: Input, index: Int, fps: Int, textures: [String:MTLTexture]) throws -> MTLTexture {
        let passes = input.passes ?? [Pass(source:nil,entry:input.entry,stage:input.stage,values:nil,
                                            textures:input.textures,format:nil)]
        guard (1...32).contains(passes.count) else { throw Failure("Expected 1 to 32 Metal passes") }
        if input.passes != nil && (input.stage != nil || input.entry != nil || input.textures != nil) {
            throw Failure("Put Metal stage, entry and textures on each pass when using passes")
        }
        var last = [Int:Int]()
        for (i,pass) in passes.enumerated() {
            guard (pass.textures?.count ?? 0) <= 8 else { throw Failure("Use at most eight inputs per Metal pass") }
            for ref in pass.textures ?? [] {
                if case .pass(let id) = ref {
                    guard (0..<i).contains(id) else { throw Failure("Metal pass \(i) references a missing or later pass") }
                    last[id] = i
                }
            }
        }
        guard let command = queue.makeCommandBuffer() else { throw Failure("Cannot start Metal commands") }
        inCommand.removeAll(keepingCapacity:true)
        var live = [Int:MTLTexture]()
        for (i,pass) in passes.enumerated() {
            do {
                let extra = pass.values ?? input.values ?? []
                guard extra.count <= 1019, extra.allSatisfy(\.isFinite) else { throw Failure("Invalid Metal values") }
                let final = i == passes.count-1
                let format = pass.format ?? "rgba8"
                guard format == "rgba8" || (!final && format == "rgba16float") else {
                    throw Failure("Use rgba8 for output. Intermediate passes also accept rgba16float.")
                }
                let dest = final ? target : try temporary(format == "rgba8" ? .bgra8Unorm : .rgba16Float, excluding:live)
                let inputs = try (pass.textures ?? []).map { ref -> MTLTexture in
                    switch ref {
                    case .frame(let key): if let t = textures[key] { return t }
                    case .pass(let id): if let t = live[id] { return t }
                    }
                    throw Failure("Missing or expired Metal texture. Use detail.texture in this frame or a saved detail.staticTexture ID from this render.")
                }
                let program = try compile(Key(source:pass.source ?? input.source ?? "",entry:pass.entry ?? "render",
                                              stage:pass.stage ?? .fragment,format:dest.pixelFormat))
                guard program.inputs <= inputs.count else {
                    throw Failure("Metal function expects \(program.inputs) input textures, received \(inputs.count)")
                }
                var data = [Float(dest.width), Float(dest.height), Float(index)/Float(fps), Float(index), Float(fps)] + extra
                data += [Float](repeating:0,count:1024-data.count)
                // Clear even for kernels with conditional writes. Never expose the
                // previous contents of a recycled target through untouched pixels.
                let render = MTLRenderPassDescriptor()
                render.colorAttachments[0].texture = dest
                render.colorAttachments[0].loadAction = .clear
                render.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
                render.colorAttachments[0].storeAction = .store
                guard let encoder = command.makeRenderCommandEncoder(descriptor:render) else {
                    throw Failure("Cannot start Metal render pass")
                }
                switch program.pipeline {
                case .fragment(let state):
                    encoder.setRenderPipelineState(state)
                    data.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:0) }
                    for (j,texture) in inputs.enumerated() { encoder.setFragmentTexture(texture,index:j) }
                    encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
                    encoder.endEncoding()
                case .compute(let state):
                    encoder.endEncoding()
                    guard let kernel = command.makeComputeCommandEncoder() else { throw Failure("Cannot start Metal compute") }
                    kernel.setComputePipelineState(state)
                    data.withUnsafeBytes { kernel.setBytes($0.baseAddress!,length:$0.count,index:0) }
                    kernel.setTexture(dest,index:0)
                    for (j,texture) in inputs.enumerated() { kernel.setTexture(texture,index:j+1) }
                    let x = min(state.threadExecutionWidth, state.maxTotalThreadsPerThreadgroup)
                    let y = min(8,state.maxTotalThreadsPerThreadgroup/x)
                    kernel.dispatchThreads(MTLSize(width:dest.width,height:dest.height,depth:1),
                                           threadsPerThreadgroup:MTLSize(width:x,height:y,depth:1))
                    kernel.endEncoding()
                }
                live = live.filter { (last[$0.key] ?? -1) > i }
                if last[i] != nil { live[i] = dest }
            } catch { throw Failure("Metal pass \(i): \(error)") }
        }
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw Failure(command.error?.localizedDescription ?? "Metal render failed") }
        return target
    }
}
