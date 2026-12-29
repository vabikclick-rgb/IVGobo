import WebKit

@MainActor
final class VectorBridge: NSObject, WKScriptMessageHandlerWithReply {
    private let directory: URL?
    private let selected: [String:String]
    init(directory: URL?, selected: [String:String]) {
        self.directory = directory
        self.selected = selected
    }
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let request = message.body as? [String: Any] else {
            replyHandler(nil, "Expected a textPaths options object.")
            return
        }
        do { replyHandler(try VectorText.layout(request, directory:directory, selected:selected), nil) }
        catch { replyHandler(nil, String(describing: error)) }
    }

    // Read live WebKit styles only when requested. Ordinary SVG output stays cheap.
    static let script = #"""
    const svgSnapshot = (element, options = {}) => {
        if (!(element instanceof SVGSVGElement)) throw Error("Expected an SVG root");
        const {width:w=width, height:h=height, time, styles=false} = options;
        if (![w,h].every(n => Number.isInteger(n) && n >= 1 && n <= 8192) || w*h > 16777216)
            throw Error("Invalid SVG surface size");
        if (time !== undefined && !(Number.isFinite(time) && time >= 0 && Number.isFinite(time*1000)))
            throw Error("Expected SVG time in seconds");
        const svg = element.cloneNode(true);
        if (!svg.hasAttribute("viewBox") && element.width.baseVal.value && element.height.baseVal.value)
            svg.setAttribute("viewBox", "0 0 " + element.width.baseVal.value + " " + element.height.baseVal.value);
        svg.setAttribute("width",w);
        svg.setAttribute("height",h);
        if (!styles && time === undefined) return svg;
        if (!element.isConnected) throw Error("Attach SVG to the page before sampling computed styles");
        const animations = time === undefined ? [] : element.getAnimations({subtree:true})
            .filter(a => a.effect?.target && element.contains(a.effect.target) && !a.effect.pseudoElement)
            .map(a => [a, a.currentTime]).filter(([,old]) => typeof old === "number");
        try {
            for (const [a] of animations) a.currentTime = time * 1000;
            const properties = ("color fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-linecap " +
                "stroke-linejoin stroke-miterlimit stroke-dasharray stroke-dashoffset paint-order vector-effect " +
                "clip-path clip-rule mask mask-type filter opacity stop-color stop-opacity flood-color flood-opacity " +
                "lighting-color marker-start marker-mid marker-end mix-blend-mode isolation transform transform-box " +
                "transform-origin translate rotate scale display visibility text-anchor text-decoration dominant-baseline " +
                "alignment-baseline baseline-shift font-family font-size font-weight font-style font-variant font-stretch " +
                "letter-spacing word-spacing writing-mode direction white-space text-rendering shape-rendering " +
                "color-interpolation color-interpolation-filters").split(" ");
            const geometry = {rect:"x y width height rx ry",circle:"cx cy r",ellipse:"cx cy rx ry",path:"d"};
            const original = [element,...element.querySelectorAll("*")];
            const copies = [svg,...svg.querySelectorAll("*")];
            const prefix = document.URL.split("#")[0] + "#";
            for (let i=0; i<original.length; ++i) {
                const node = original[i], target = copies[i];
                if (!(node instanceof SVGElement) || node.localName === "style") continue;
                const css = getComputedStyle(node);
                const extra = Object.hasOwn(geometry, node.localName) ? geometry[node.localName] : "";
                const keys = extra ? properties.concat(extra.split(" ")) : properties;
                target.style.setProperty("animation","none","important");
                target.style.setProperty("animation-name","none","important");
                target.style.setProperty("transition","none","important");
                for (const key of keys) {
                    let val = css.getPropertyValue(key);
                    if (!val || val === "auto" || (key === "d" && val === "none")) continue;
                    if (val.includes("url(")) val = val.split(prefix).join("#");
                    target.style.setProperty(key,val,"important");
                }
            }
            svg.style.setProperty("width",w+"px","important");
            svg.style.setProperty("height",h+"px","important");
            return svg;
        } finally {
            for (const [a,old] of animations) a.currentTime = old;
        }
    };
    const svgCanvas = (element, options) => {
        const svg = svgSnapshot(element, options);
        const text = new XMLSerializer().serializeToString(svg);
        return toCanvas("data:image/svg+xml;charset=utf-8," + encodeURIComponent(text),
            Number(svg.getAttribute("width")),Number(svg.getAttribute("height")));
    };
    """#
}
