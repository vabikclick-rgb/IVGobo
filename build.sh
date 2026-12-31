#!/bin/sh
set -eu
cd "$(dirname "$0")"
cache="$PWD/.build"
release=$(awk -F'"' '/^version = / { print $2; exit }' Cargo.toml)
build_id=$(uuidgen)
for link in "$cache/$release" "$cache/current"; do
    if [ -e "$link" ] && [ ! -L "$link" ]; then
        echo "Refusing to replace an existing installation: $link" >&2
        exit 1
    fi
done
mkdir -p "$cache/tmp" "$cache/releases"
stage=$(mktemp -d "$cache/tmp/packages.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 1' HUP INT TERM
out="$stage/product"
modules="$PWD/modules"
mkdir -p "$cache/tmp" "$cache/clang" "$cache/cargo" "$out/bin"
export TMPDIR="$cache/tmp" CLANG_MODULE_CACHE_PATH="$cache/clang"
export CARGO_HOME="$cache/cargo" CARGO_TARGET_DIR="$cache/target"
export CARGO_NET_OFFLINE=true
# A normal source build has no updater and requires no network.
sdk=${IVGOBO_SPARKLE_SDK:-}
set --
if [ -n "$sdk" ]; then
    archive=${IVGOBO_SPARKLE_ARCHIVE:-"$sdk/Sparkle.tar.xz"}
    test -f "$archive"
    pinned=5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528
    test "$(shasum -a 256 "$archive" | cut -d ' ' -f 1)" = "$pinned" || {
        echo "Unexpected Sparkle 2.11.2 archive" >&2
        exit 1
    }
    # Use the pinned payload directly. The supplied directory can contain
    # other builds or tools and is never copied into the application.
    sdk="$stage/sparkle"
    mkdir "$sdk"
    tar -xf "$archive" -C "$sdk"
    test -f "$sdk/Sparkle.framework/Sparkle"
    test "$(plutil -extract CFBundleShortVersionString raw "$sdk/Sparkle.framework/Resources/Info.plist")" = 2.11.2
    codesign --verify --deep --strict "$sdk/Sparkle.framework"
    test "$(printf '%s' "${IVGOBO_PUBLIC_KEY:?Missing public signing key}" | base64 -D | wc -c)" -eq 32
    set -- --features updates
fi
cargo build "$@" --locked --offline --release -j 1
set --
if [ -n "$sdk" ]; then set -- -D IVGOBO_SPARKLE; fi
sh packaging/WebP.sh "$stage/webp"
swiftc "$@" -j 1 -O -parse-as-library -module-cache-path "$cache/clang" -import-objc-header vendor/libwebp/src/webp/encode.h -Xcc "-I$PWD/vendor/libwebp" shared/*.swift mac/*.swift "$stage/webp/libwebp.a" -Xlinker -dead_strip -o "$out/bin/ivgobo-mac"
cp "$CARGO_TARGET_DIR/release/ivgobo" "$out/bin/ivgobo"
swiftc -j 1 -parse-as-library -module-cache-path "$cache/clang" shared/ModuleCatalog.swift packaging/Pack.swift -o "$stage/pack-modules"
"$stage/pack-modules" "$modules" "$stage/Modules"
cp -R "$stage/Modules" "$stage/AppModules"
install_modules() {
    mkdir -p "$1"
    echo "$build_id" > "$1/BuildID.txt"
    mv "$stage/$2" "$1/Modules"
}
install_modules "$out/Resources" Modules
"$out/bin/ivgobo" info
bundle="$out/IVGobo.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Helpers"
install_modules "$bundle/Resources" AppModules
swiftc -j 1 -parse-as-library -module-cache-path "$cache/clang" packaging/Icon.swift -o "$stage/draw-icon"
"$stage/draw-icon" "$stage/IVGobo.iconset"
iconutil -c icns "$stage/IVGobo.iconset" -o "$bundle/Resources/IVGobo.icns"
cp python/ivgobo.py python/README.md IVGOBO-VS-IVEDITOR.md "$bundle/Resources/"
cp python/ivgobo.py python/README.md IVGOBO-VS-IVEDITOR.md "$out/Resources/"
cp viewer/Inspector.html "$bundle/Resources/Inspector.html"
cp packaging/*-NOTICES.txt "$bundle/Resources/"
for resources in "$bundle/Resources" "$out/Resources"; do
    cp LICENSE THIRD-PARTY.md "$resources/"
    cmp LICENSE "$resources/LICENSE"
done
cp packaging/*-NOTICES.txt "$out/Resources/"
version=${release%%-*}
sed "s/VERSION_NUMBER/$version/" viewer/Info.plist > "$bundle/Info.plist"
if [ -n "$sdk" ]; then
    mkdir "$bundle/Frameworks"
    ditto "$sdk/Sparkle.framework" "$bundle/Frameworks/Sparkle.framework"
    cp "$sdk/LICENSE" "$bundle/Resources/Sparkle-LICENSE.txt"
    plist="$bundle/Info.plist"
    plutil -replace CFBundleIdentifier -string com.ivvideo.ivgobo "$plist"
    plutil -insert SUFeedURL -string https://github.com/vabikclick-rgb/IVGobo/releases/latest/download/appcast.xml "$plist"
    plutil -insert SUPublicEDKey -string "$IVGOBO_PUBLIC_KEY" "$plist"
    for key in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction SUPromptUserOnFirstLaunch; do
        plutil -insert "$key" -bool YES "$plist"
    done
    for key in SUAllowsKeyRotationBeforeExtraction SUAutomaticallyUpdate SUAllowsAutomaticUpdates SUEnableSystemProfiling SUEnableJavaScript; do
        plutil -insert "$key" -bool NO "$plist"
    done
    plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$plist"
    plutil -insert SUScheduledCheckInterval -integer 86400 "$plist"
    set -- "$@" -F "$sdk" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks
fi
swiftc "$@" -j 1 -O -parse-as-library -module-cache-path "$cache/clang" shared/*.swift mac/Tools.swift mac/RenderTask.swift mac/ModuleServer.swift viewer/*.swift -o "$bundle/MacOS/IVGobo"
cp "$out/bin/ivgobo" "$out/bin/ivgobo-mac" "$bundle/Helpers/"
plutil -lint "$bundle/Info.plist"
# Seal the complete local development bundle, including its module resources.
# An ad hoc signature uses no signing identity or provisioning profile.
codesign --force --sign - --timestamp=none "$out/IVGobo.app"
codesign --verify --deep --strict "$out/IVGobo.app"

"$bundle/Helpers/ivgobo" info
cmp "$out/Resources/BuildID.txt" "$bundle/Resources/BuildID.txt"
diff -qr "$out/Resources/Modules" "$bundle/Resources/Modules"
# Both entry points change only after the complete bundle has passed validation.
mv "$out" "$cache/releases/$build_id"
for name in "$release" current; do
    ln -s "releases/$build_id" "$stage/next"
    mv -fh "$stage/next" "$cache/$name"
done
echo "IVGobo $release ($build_id)"
