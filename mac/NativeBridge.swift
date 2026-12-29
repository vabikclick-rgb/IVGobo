/// The binary route keeps images and indexed geometry out of the JSON layer
/// description. Each successful upload returns a handle for the frame or an explicit scene snapshot.
enum NativeBridge {
    static let stripeBytes = 4 << 20
    // One staging surface per document. Read new pixels for every snapshot,
    // including successive renders to the same WebGL canvas in one frame.
    static let staging = #"""
    window.__ivgoboTexturePixels = (() => {
        let copy, ctx;
        return (value,w,h) => {
            if (!ctx || copy.width!==w || copy.height!==h) {
                if (copy) copy.width=copy.height=1;
                copy=document.createElement("canvas");
                copy.width=w; copy.height=h;
                ctx=copy.getContext("2d");
            }
            try {
                ctx.clearRect(0,0,w,h);
                ctx.drawImage(value,0,0,w,h);
                return ctx.getImageData(0,0,w,h).data;
            } catch (error) {
                copy.width=copy.height=1;
                ctx=null;
                throw error;
            }
        };
    })();
    """#
    static let script = #"""
    let textureReadMS=0, textureSendMS=0;
    const pushNative = async (kind,shape,body,persistent=false,striped=false) => {
        let url = await window.webkit.messageHandlers.ivSurface.postMessage({upload:kind,shape,persistent,striped});
        // Only private canvas snapshots are immutable throughout these awaits.
        // Keep caller-owned ImageData and mesh uploads atomic.
        const stride=shape[0]*4;
        const step=striped ? Math.floor(\#(stripeBytes)/stride)*stride : body.byteLength;
        for (let i=0;i<body.byteLength;i+=step) {
            const bytes=striped ? body.subarray(i,i+step) : body;
            const reply = await fetch(url,{method:"POST",body:bytes,cache:"no-store"});
            const token = await reply.text();
            if (reply.ok && i+step>=body.byteLength && token.startsWith(kind+":")) return token;
            if (!reply.ok || !striped || !token.startsWith("ivsurface://local/input/"))
                throw Error(token || "Native upload failed");
            url=token;
        }
        throw Error("Incomplete native upload");
    };
    const texture = value => takeTexture(value,false);
    const staticTexture = value => takeTexture(value,true);
    const takeTexture = async (value,persistent) => {
        if (surfaces.has(value)) {
            return await window.webkit.messageHandlers.ivSurface.postMessage({
                surface:surfaces.get(value),transfer:persistent?"staticTexture":"texture"
            });
        }
        if (value instanceof SVGSVGElement) value = await svgCanvas(value);
        const w=value?.width, h=value?.height;
        if (!Number.isInteger(w)||!Number.isInteger(h)||w<1||h<1||w>8192||h>8192||w*h>16777216)
            throw Error("Expected a native layer, canvas, SVG, ImageData or image with valid dimensions");
        let rgba;
        if (value instanceof ImageData) {
            if (!(value.data instanceof Uint8ClampedArray) || value.colorSpace!=="srgb")
                throw Error("Use 8-bit sRGB ImageData");
            rgba=value.data;
        } else {
            const begin=tick();
            window.ivgoboCheckGPU(value);
            rgba=window.__ivgoboTexturePixels(value,w,h);
            textureReadMS+=tick()-begin;
        }
        const begin=tick();
        const striped=rgba.byteLength>=\#(2*stripeBytes) && !(value instanceof ImageData);
        const id=await pushNative("texture",[w,h],rgba,persistent,striped);
        textureSendMS+=tick()-begin;
        return id;
    };
    const realityMesh = async (value,{world=true,flipV}={}) => {
        const obj=value?.isMesh ? value : null;
        // GLTFLoader sets flipY=false on textures. RealityKit's V axis
        // starts at the bottom, like a regular Three.js geometry's UVs.
        const material=Array.isArray(obj?.material) ? obj.material[0] : obj?.material;
        flipV ??= (material?.map ?? material?.normalMap ?? material?.emissiveMap)?.flipY===false;
        const geometry=obj ? obj.geometry : value;
        const position=geometry?.attributes?.position;
        if (!geometry?.isBufferGeometry || !position || obj?.isInstancedMesh || obj?.isBatchedMesh)
            throw Error("Expected a Three.js triangle mesh or BufferGeometry, one instance at a time");
        const animated = obj?.isSkinnedMesh || obj?.morphTargetInfluences?.some(x=>x!==0);
        const normal=animated ? null : geometry.attributes.normal;
        const uv=geometry.attributes.uv;
        const n=position.count, count=geometry.index?.count ?? n;
        const size=n*(3+(normal?3:0)+(uv?2:0))+count;
        if (!Number.isInteger(n)||!Number.isInteger(count)||n<3||n>2000000||count<3||count%3||
            count>12000000||size>16777216||position.itemSize!==3||
            (normal&&(normal.itemSize!==3||normal.count!==n))||(uv&&(uv.itemSize!==2||uv.count!==n)))
            throw Error("Invalid or oversized RealityKit triangle geometry");
        const buf=new ArrayBuffer(size*4), data=new Float32Array(buf);
        let cursor=0;
        if (obj) {
            obj.updateWorldMatrix(true,false);
            if (obj.isSkinnedMesh) {
                for(const bone of obj.skeleton.bones) bone.updateWorldMatrix(true,false);
                obj.skeleton.update();
            }
        }
        const v=obj?.position.clone();
        const normals=normal&&obj&&world ? obj.normalMatrix.clone().getNormalMatrix(obj.matrixWorld) : null;
        function put3(attr,i) {
            data[cursor++]=attr.getX(i); data[cursor++]=attr.getY(i); data[cursor++]=attr.getZ(i);
        }
        for (let i=0;i<n;i++) {
            if (obj) {
                obj.getVertexPosition(i,v);
                if (world) v.applyMatrix4(obj.matrixWorld);
                v.toArray(data,cursor); cursor+=3;
            } else put3(position,i);
        }
        if (normal) for (let i=0;i<n;i++) {
            if (normals) {
                v.fromBufferAttribute(normal,i).applyNormalMatrix(normals).toArray(data,cursor);
                cursor+=3;
            } else put3(normal,i);
        }
        if (uv) for (let i=0;i<n;i++) {
            data[cursor++]=uv.getX(i);
            data[cursor++]=flipV ? 1-uv.getY(i) : uv.getY(i);
        }
        const ix=new Uint32Array(buf,cursor*4);
        const mirrored=obj&&world&&obj.matrixWorld.determinant()<0;
        for (let i=0;i<count;i++) {
            const k=mirrored&&i%3 ? i+(i%3===1?1:-1) : i;
            const id=geometry.index ? geometry.index.getX(k) : k;
            if (!Number.isInteger(id)||id<0||id>=n) throw Error("Invalid RealityKit vertex index");
            ix[i]=id;
        }
        return pushNative("mesh",[n,count,normal?1:0,uv?1:0],buf);
    };
    """#
}
