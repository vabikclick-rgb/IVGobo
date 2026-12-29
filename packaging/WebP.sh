# Run from the app root. Use the macOS SDK only, with no network or package manager.
set -eu
shasum -a 256 --quiet -c packaging/WebP.sha256
mkdir "$1"
root="$PWD/vendor/libwebp"
cd "$1"
# Compile each directory separately to avoid any colliding object names.
for dir in sharpyuv src/dsp src/utils src/enc src/dec; do
    mkdir -p "$dir"
    (cd "$dir" && clang -std=c11 -O2 -fvisibility=hidden -I"$root" -c "$root/$dir/"*.c)
done
libtool -static -o libwebp.a sharpyuv/*.o src/*/*.o
