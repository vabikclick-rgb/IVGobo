enum GraphicsAPI {
    static let summary = """
    \(ProductGuide.metal)
    Output is the canvas or SVG marked data-ivgobo-output, else first canvas or first SVG. \
    Per frame, detail.setOutput accepts a canvas at export size, OffscreenCanvas, SVG root or native layer. \
    detail.svgCanvas(svg) and layer.canvas() return a canvas promise for composition. Await native layers sequentially via detail.waitUntil. \
    Optional {width,height,styles:true,time:seconds} on detail.svgCanvas captures page styles and CSS animations on inline SVG. detail.svgSnapshot(svg,options) returns an editable SVG copy. \
    await detail.textPaths({text,font,size,ligatures}) gives width, ascent, descent, glyphs with SVG d relative to x,y at baseline (y down), UTF-16 index, id, font and advance. Choose font (installed PostScript name) or fontFile (project TTF/OTF). \
    Include font and LUT filenames in render media. Await detail.font(file,family,descriptors={}) once for a document FontFace, detail.fontBytes(file) for ArrayBuffer, detail.lut(file) for UTF-8 .cube/.3dl text to parse with the matching Three loader. \
    WebGL: import {Text,syncText} from 'troika-three-text', set mesh.font=await detail.fontURL(file) for a project font, await syncText(mesh) before rendering. No CDN fonts. \
    await detail.shapeText({text,fontFile,size,direction:'rtl',script:'Arab',language:'ar',features:['liga=1'],variations:[]}) uses harfbuzzjs for one run. Only text and fontFile required. Returns glyphs with id, UTF-16 cluster, x,y, xAdvance,yAdvance and SVG d (baseline, y down), missingClusters. Direct harfbuzzjs and bidi-js imports available. \
    detail.fixedSteps(hz) yields {tick,dt,time} for each completed tick since the previous frame. dt and time are in seconds. Frame 0 has zero steps. Fields start, end, count, dt and fractional alpha. \
    detail.bakeBuffer(id, options, producer) accepts a typed array or ArrayBuffer and resolves to a new ArrayBuffer of the exact bytes. \
    Optional project bakes: await detail.bake(id, {inputs}, producer) for JSON data per frame. On bake and bakeBuffer, resolutionIndependent:true reuses size-independent motion across output sizes at the same fps. \
    detail.bakeLayer(id, options, producer) returns a canvas. Optional size:[width,height] for canvas or SVG, default export size. Native layers use export size. still:true reuses a single canvas as a read-only source throughout the job. \
    Use a stable ID and inputs from frame 0. Add shared:true with all external dependencies in inputs to reuse across source edits. \
    The producer can be async. Hits skip the producer. Pass the promise to detail.waitUntil. \
    WebGPU depends on navigator.gpu and its adapter. \
    await detail.texture(canvasOrNativeLayer) returns a reusable input ID for this frame. Also accepts SVG, ImageData and images. Use sequential awaits. For unchanged inputs, call await detail.staticTexture(surface) once on first use, store the returned ID in scene state and reuse it across frames of this render. Each call freezes a new snapshot against the input budget. Keep detail.texture for changing inputs. \
    detail.metal({source,entry,stage,values,textures}) creates a Metal layer. MSL fragment entry defaults to render, metal_stdlib provided, \
    float4 position [[position]], constant float* [[buffer(0)]] contains width,height,timeSeconds,index,fps,then up to 1019 values. Return straight RGBA. \
    For stage:'fragment', read textures from [[texture(0)]] onward. For stage:'compute', write texture2d<float,access::write> at [[texture(0)]], inputs start at 1, one uint2 [[thread_position_in_grid]] per pixel. Use constexpr samplers. \
    For multiple passes use detail.metal({source,values,passes:[{stage,entry,textures,values,source,format},...]}). Each pass inherits source and values, textures is an array of texture IDs or earlier zero-based pass numbers. Up to 32 passes and 8 inputs each. Intermediate format 'rgba8' or 'rgba16float'. With profile:true see metrics.profile.native for pass counts, snapshots and upload bytes. \
    detail.reality({camera:{position,target,fov,near,far,orthographicHeight},background,lights,models,meshes}) creates a RealityKit layer (macOS 15+). \
    XYZ and RGB are triples, RGB 0..1. fov and spotlight angles in degrees. Lights have position,intensity,color and optional target (directional), radius (point), or target,innerAngle,outerAngle,radius (spot). \
    Models have mesh,position,scale,rotation [x,y,z,w],parent (earlier index),color,roughness,metallic,unlit,opacity,opacityThreshold,doubleSided. Optional pbr:true,clearcoat,clearcoatRoughness,specular,emissiveColor,emissiveIntensity. Use texture IDs for texture (base color), normalMap,metallicMap,roughnessMap,emissiveMap. \
    Mesh names refer to box,sphere,cylinder,cone,plane or custom meshes with positions (XYZ triples), indices (flat triangles), optional normals,uv (pairs with V up). await detail.realityMesh(threeMeshOrGeometry) returns a frame-local mesh ID with current posed vertices in world space. Optional second argument {world,flipV}. V flips automatically for maps with flipY=false. Supply materials separately.
    """
}
