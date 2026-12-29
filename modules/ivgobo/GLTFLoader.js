// Apply the local defaults per parse, leaving the original Three.js modules
// and explicit decoder choices available to the scene.
import { GLTFLoader as ThreeLoader } from 'three/addons/loaders/GLTFLoader.raw.js';

const draco = 'KHR_draco_mesh_compression';
const basis = 'KHR_texture_basisu';
const meshopt = ['KHR_meshopt_compression', 'EXT_meshopt_compression'];

function metadata(data) {
    if (!(data instanceof ArrayBuffer) || data.byteLength < 20) return null;
    const head = new DataView(data);
    if (head.getUint32(0, true) !== 0x46546c67 || head.getUint32(16, true) !== 0x4e4f534a) return null;
    const length = head.getUint32(12, true);
    if (length > 16 * 1024 * 1024 || length + 20 > data.byteLength) return null;
    const bytes = new Uint8Array(data, 20, length);
    const text = new TextDecoder().decode(bytes);
    if (!text.includes('extensionsUsed') && !text.includes('\\u')) return null;
    return JSON.parse(text);
}

function checkDraco(gltf) {
    const {json, associations} = gltf.parser;
    for (const scene of gltf.scenes) scene.traverse(object => {
        const ref = associations.get(object);
        const primitive = json.meshes?.[ref?.meshes]?.primitives?.[ref?.primitives ?? 0];
        if (!primitive?.extensions?.[draco] || !object.geometry) return;
        const {attributes, index} = object.geometry;
        if (attributes.position?.count !== json.accessors[primitive.attributes.POSITION].count ||
            (primitive.indices !== undefined && index?.count !== json.accessors[primitive.indices].count)) {
            throw Error('Draco geometry does not match the GLB accessor counts.');
        }
    });
}

export class GLTFLoader extends ThreeLoader {
    load(url, onLoad, onProgress, onError) {
        // A loader can serve concurrent requests. Keep the name per request.
        const local = Object.create(this);
        if (typeof url === 'string' && !url.startsWith('data:')) {
            local.ivName = url.split(/[?#]/)[0].split('/').pop().slice(0, 255);
            try { local.ivName = decodeURIComponent(local.ivName); } catch {}
        }
        return super.load.call(local, url, onLoad, onProgress, onError);
    }

    // Optional. Without a renderer Basis defaults to portable RGBA pixels.
    setRenderer(renderer) {
        this.ivRenderer = renderer;
        return this;
    }

    parse(data, path, onLoad, onError) {
        const json = metadata(data);
        const used = json?.extensionsUsed || [];
        // Concurrent calls to the same loader must not share disposable workers.
        const local = Object.create(this);
        // Three r188 resolves a failed image to null. Check only assignments
        // actually requested, after the loader selects extensions or fallbacks.
        local.pluginCallbacks = [...this.pluginCallbacks, parser => {
            const assign = parser.assignTexture;
            parser.assignTexture = async function(params, role, ref, colorSpace) {
                const texture = await assign.call(this, params, role, ref, colorSpace);
                if (texture) return texture;
                const materials = this.json.materials || [];
                const index = materials.findIndex(m => [m, m.pbrMetallicRoughness,
                    ...Object.values(m.extensions || {})].some(group =>
                        group && Object.values(group).includes(ref)));
                const name = String(materials[index]?.name || '#' + index).slice(0, 128);
                throw Error((local.ivName || 'GLB') + ': cannot decode texture ' + ref.index +
                    ' for material "' + name + '" (' + role + '). Check the embedded image.');
            };
            return { name: 'IVGoboTextureCheck' };
        }];
        if (![...meshopt, draco, basis].some(name => used.includes(name))) {
            return super.parse.call(local, data, path, onLoad, onError);
        }
        async function decode() {
            const owned = [];
            let timer;
            try {
                if (!local.meshoptDecoder && meshopt.some(name => used.includes(name))) {
                    const { MeshoptDecoder } = await import('three/addons/libs/meshopt_decoder.module.js');
                    local.setMeshoptDecoder(MeshoptDecoder);
                }
                if (!local.dracoLoader && used.includes(draco)) {
                    const { DRACOLoader, DRACO_GLTF_CONFIG } = await import('three/addons/loaders/DRACOLoader.js');
                    const decoder = new DRACOLoader().setDecoderPath(DRACO_GLTF_CONFIG).setWorkerLimit(1);
                    owned.push(decoder);
                    local.setDRACOLoader(decoder);
                }
                if (!local.ktx2Loader && used.includes(basis)) {
                    const { KTX2Loader } = await import('three/addons/loaders/KTX2Loader.js');
                    const loader = new KTX2Loader().setWorkerLimit(1);
                    if (local.ivRenderer) loader.detectSupport(local.ivRenderer);
                    else loader.workerConfig = {}; // Three r188, no GPU compression extensions.
                    owned.push(loader);
                    local.setKTX2Loader(loader);
                }
                const gltf = await new Promise((resolve, reject) => {
                    if (owned.length) timer = setTimeout(() => reject(Error('GLB decoder timed out.')), 30000);
                    ThreeLoader.prototype.parse.call(local, data, path, resolve, reject);
                });
                // GLTFLoader permits missing textures. Never silently export a
                // material after its embedded Basis payload failed to transcode.
                for (const texture of json.textures || []) {
                    const ext = texture.extensions?.[basis];
                    if (ext) {
                        try { await gltf.parser.sourceCache[ext.source]; }
                        catch { throw Error('Cannot transcode KTX2/Basis image ' + ext.source + '. Check the embedded texture.'); }
                    }
                }
                if (used.includes(draco)) checkDraco(gltf);
                return gltf;
            } finally {
                clearTimeout(timer);
                for (const loader of owned) loader.dispose();
            }
        }
        decode().then(onLoad, reason => {
            const formats = [];
            if (used.includes(draco)) formats.push('Draco');
            if (meshopt.some(name => used.includes(name))) formats.push('Meshopt');
            if (used.includes(basis)) formats.push('KTX2/Basis');
            const error = new Error('GLB decoding failed (' + formats.join(', ') + '): ' +
                (reason?.message || reason?.error || reason));
            if (onError) onError(error);
            else console.error(error);
        });
    }
}
