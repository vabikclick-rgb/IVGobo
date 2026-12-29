"""Restore missing pinned modules from npm. No npm installation or script execution."""
import base64
from contextlib import contextmanager
import hashlib
import io
import json
from pathlib import Path
import re
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[1] / "modules"


def check(condition, message):
    if not condition:
        raise ValueError(message)


@contextmanager
def pinned_archive(item):
    name, version = item["name"], item["version"]
    leaf = name.split("/")[-1] + "-" + version
    url = "https://registry.npmjs.org/" + name + "/-/" + leaf + ".tgz"
    with urllib.request.urlopen(url, timeout=30) as response:
        check(response.url == url, "Unexpected download location")
        data = response.read(32 * 1024 * 1024)
    integrity = "sha512-" + base64.b64encode(hashlib.sha512(data).digest()).decode("ascii")
    check(integrity == item["integrity"], "Archive integrity mismatch")
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
        metadata = json.load(archive.extractfile("package/package.json"))
        check(metadata["name"] == name and metadata["version"] == version and metadata["license"] == item.get("license", "MIT")
              and metadata["license"] in ("MIT", "Apache-2.0")
              and (metadata.get("dependencies") or {}) == item.get("dependencies", {})
              and ("peerDependencies" not in item or metadata.get("peerDependencies") == item["peerDependencies"]),
              "Review new package requirements")
        yield archive


def read_member(archive, member):
    entry = archive.getmember("package/" + member)
    check(entry.isreg() and entry.size <= 8 * 1024 * 1024, "Unexpected member")
    return archive.extractfile(entry).read()


def local_troika(content):
    """Keep project fonts offline in the worker and on the main thread."""
    source = content.decode("utf-8")
    start = source.index("function unicodeFontResolverClientFactory(){")
    end = source.index("\n", start)
    # This factory is serialized into the library's worker. Keep it self-contained.
    source = source[:start] + """// IVGobo: missing glyphs never trigger a CDN lookup.
function unicodeFontResolverClientFactory() {
  return { getFontsForString(text) {
    const code = text.codePointAt(0).toString(16).toUpperCase().padStart(4, '0');
    return Promise.reject(new Error('Missing glyph U+' + code +
      '. Select a local project font covering this character with detail.fontURL().'));
  }};
}""" + source[end:]
    # In 0.54.0 the loop retries the primary font at every index, even when a
    # local defaultFontURL is configured. Try the selected fallback instead.
    edits = [
        ("if (userFonts.length) {", """// IVGobo: a style range is not a paragraph-wide fallback.
    if (userFonts.some(f => f.label === 'default')) {
      userFonts = userFonts.filter(f => f.label !== 'style');
    }
    const fallback = userFonts.length > 1 && userFonts.find(f => f.label === 'system');
    if (userFonts.length) {"""),
        ("(prevCharResult === RESOLVED && fontResolutions[charResolutions[i - 1]].supportsCodePoint(codePoint))",
         """(prevCharResult === RESOLVED &&
               (!fallback || fontResolutions[charResolutions[i - 1]].src !== fallback.src) &&
               fontResolutions[charResolutions[i - 1]].supportsCodePoint(codePoint))"""),
        ("userFonts.find(f => f.label === 'default') || userFonts[0] || {}",
         "userFonts[j] /* IVGobo: honor the local fallback */"),
        ("const request = new XMLHttpRequest();", """// IVGobo: reject external font sources before opening a request.
      if (!/^(blob|data):/i.test(url)) {
        onError(new Error('Use a local font from detail.fontURL() or a data URL.'));
        return;
      }
      const request = new XMLHttpRequest();""")
    ]
    for old, new in edits:
        check(source.count(old) == 1, "Review Troika font resolution before upgrading")
        source = source.replace(old, new)
    return source.encode("utf-8")


def local_harfbuzz(content):
    # A second import in WebKit can resolve while the first one is still
    # waiting on WASM. Expose the same initialization promise to the host.
    old = b"init(await createHarfBuzz());"
    check(content.count(old) == 1, "Review HarfBuzz startup before upgrading")
    return content.replace(old, b"""// IVGobo: share the local WASM initialization with the renderer.
export const ready = createHarfBuzz().then(init);
await ready;""")


def restore(item):
    name, version = item["name"], item["version"]
    check(name in ("three", "animejs", "three.quarks", "quarks.core", "proton-engine", "tsparticles",
                   "pixi.js", "matter-js", "@dimforge/rapier3d-compat", "@dimforge/rapier2d-compat",
                   "pixi-filters", "simplex-noise", "@svgdotjs/svg.js", "opentype.js",
                   "troika-three-text", "troika-three-utils", "troika-worker-utils",
                   "webgl-sdf-generator", "bidi-js", "harfbuzzjs")
          and re.fullmatch(r"\d+\.\d+\.\d+", version), "Unknown package")
    leaf = name.split("/")[-1] + "-" + version
    files = item["files"] + item["notices"]
    check(set(files) == set(item["sha256"]) and len(files) == len(set(files)), "Missing file pin")
    for path in files:
        if (name, path) in {("three", "ivgobo/GLTFLoader.js"), ("troika-three-text", "ivgobo/Troika.js"),
                            ("harfbuzzjs", "ivgobo/HarfBuzz.js")}:
            check((ROOT / path).is_file(), "Restore the IVGobo adapter from the app source")
            continue
        parts = path.split("/")
        check(parts[0] == leaf and all(re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", p) for p in parts),
              "Invalid destination")
    missing = []
    for path in files:
        check((ROOT / path).resolve() == ROOT / path, "Unsafe package path")
        if not (ROOT / path).exists():
            missing.append(path)
        else:
            check(hashlib.sha256((ROOT / path).read_bytes()).hexdigest() == item["sha256"][path],
                  "Local contents differ. Preserve this directory and inspect it before restoring.")
    if not missing:
        print(leaf, "already verified")
        return
    with pinned_archive(item) as archive:
        with tempfile.TemporaryDirectory(dir=ROOT) as scratch:
            staging = Path(scratch)
            for path in missing:
                notice = item.get("noticeSources", {}).get(path)
                if notice:
                    check(path in item["notices"] and notice["name"] == "tiny-inflate"
                          and re.fullmatch(r"\d+\.\d+\.\d+", notice["version"]), "Unknown notice source")
                    with pinned_archive(notice) as dependency:
                        content = read_member(dependency, "LICENSE")
                else:
                    content = read_member(archive, path.split("/", 1)[1])
                    if name == "troika-three-text" and path.endswith("/troika-three-text.esm.js"):
                        content = local_troika(content)
                    if name == "harfbuzzjs" and path.endswith("/dist/index.mjs"):
                        content = local_harfbuzz(content)
                check(hashlib.sha256(content).hexdigest() == item["sha256"][path], "File integrity mismatch")
                target = staging / path
                target.parent.mkdir(parents=True, exist_ok=True)
                with target.open("xb") as out:
                    out.write(content)
                print(path, len(content), "bytes verified")
            for path in missing:
                target = ROOT / path
                target.parent.mkdir(parents=True, exist_ok=True)
                check(target.resolve() == target, "Unsafe package path")
                with target.open("xb") as out:
                    out.write((staging / path).read_bytes())


if __name__ == "__main__":
    check(ROOT.resolve() == ROOT, "Unsafe module directory")
    for package in json.loads((ROOT / "registry.json").read_bytes())["packages"]:
        restore(package)
