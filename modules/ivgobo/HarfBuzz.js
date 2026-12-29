import * as hb from 'harfbuzzjs';

// Each render has a fresh document and an immutable selection of project files.
// Keep a face per file. A new Font per run isolates variation settings.
const faces = new Map();

function parse(list, kind, type) {
    if (!Array.isArray(list)) throw Error('Expected an array of ' + kind + ' strings');
    return list.map(value => {
        const item = typeof value === 'string' && /^[ -~]+$/.test(value) && type.fromString(value);
        if (!item) throw Error('Invalid OpenType ' + kind);
        return item;
    });
}

// One font, script and direction. Leave paragraph layout and styling to the scene.
export async function shapeRun({text, fontFile, size = 100, direction = 'auto', script,
                                language, features = [], variations = []}, read) {
    if (typeof text !== 'string' || /[\r\n]/.test(text) || !text.length || text.length > 1024)
        throw Error('Use one text run of 1 to 1024 UTF-16 units');
    if (typeof fontFile !== 'string' || !fontFile) throw Error('Choose a project fontFile');
    if (!Number.isFinite(size) || size <= 0 || size > 4096) throw Error('Use a size above 0 and up to 4096');
    if (!['auto','ltr','rtl','ttb','btt'].includes(direction)) throw Error('Invalid text direction');
    if (script !== undefined && (typeof script !== 'string' || !/^[a-z]{4}$/i.test(script)))
        throw Error('Use a four-letter script tag such as Arab');
    if (language !== undefined && (typeof language !== 'string' || !/^[a-z0-9]+(-[a-z0-9]+)*$/i.test(language)))
        throw Error('Use a language tag such as ar or en-US');
    await hb.ready;
    const settings = parse(features, 'feature', hb.Feature);
    const axes = parse(variations, 'variation', hb.Variation);
    if (!faces.has(fontFile)) {
        const load = read(fontFile).then(bytes => new hb.Face(new hb.Blob(bytes)))
            .catch(error => { faces.delete(fontFile); throw error; });
        faces.set(fontFile, load);
    }
    const face = await faces.get(fontFile);
    const font = new hb.Font(face);
    if (axes.length) {
        const available = face.getAxisInfos();
        for (const axis of axes) {
            if (!Object.hasOwn(available, axis.tag) || !Number.isFinite(axis.value))
                throw Error('Unavailable font variation axis: ' + axis.tag);
        }
        font.setVariations(axes);
    }
    const buffer = new hb.Buffer();
    buffer.addText(text);
    if (direction !== 'auto') buffer.setDirection(hb.Direction[direction.toUpperCase()]);
    if (script) buffer.setScript(script);
    if (language) buffer.setLanguage(language);
    buffer.guessSegmentProperties();
    hb.shape(font, buffer, settings);

    // Convert both positioning and outlines from font units (Y up) to SVG
    // coordinates (Y down). A cluster is a UTF-16 source index, not a glyph ID.
    const scale = size / face.upem;
    const paths = new Map(), missing = new Set();
    let penX = 0, penY = 0;
    const glyphs = buffer.getGlyphInfosAndPositions().map(g => {
        const id = g.codepoint;
        if (!id) missing.add(g.cluster);
        if (!paths.has(id)) {
            const d = font.glyphToJson(id).map(({type, values}) =>
                type + values.map((v, i) => v * (i % 2 ? -scale : scale)).join(' ')).join('');
            paths.set(id, d);
        }
        const x = (penX + g.xOffset) * scale, y = -(penY + g.yOffset) * scale;
        penX += g.xAdvance;
        penY += g.yAdvance;
        return {id, cluster:g.cluster, x, y, xAdvance:g.xAdvance * scale,
                yAdvance:-g.yAdvance * scale, d:paths.get(id)};
    });
    return {glyphs, xAdvance:penX * scale, yAdvance:-penY * scale, missingClusters:[...missing]};
}
