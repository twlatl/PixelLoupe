#!/bin/zsh
# Builds the WebP encoder that Export uses (GH-209): libwebp, pinned below, with its mux library (for the ICC profile,
# Exif and XMP chunks) and SharpYUV, as one static arm64 library with its headers, in
# Packages/WebPEncoder/libwebp.xcframework.
#
#   Scripts/build-libwebp.sh
#
# Needs git and CMake (brew install cmake). PixelLoupe only encodes with libwebp; ImageIO decodes WebP itself. Nothing
# is taken from Homebrew or the system, so the result is the same on any Mac. The work happens in build/libwebp, which
# is kept for the next run (delete it to start over).
#
# It also writes PixelLoupe/Resources/libwebp-LICENSE.txt, libwebp's license and patent grant, which ships in the app
# (THIRD_PARTY_NOTICES.md).
#
# To move to a newer libwebp, change version and commit together (git ls-remote --tags
# https://github.com/webmproject/libwebp.git, the peeled ^{} commit), run this script, build and test, and check
# THIRD_PARTY_NOTICES.md still describes what's bundled.
set -euo pipefail
cd "$(dirname "$0")/.."

version=v1.6.0
commit=4fa21912338357f89e4fd51cf2368325b59e9bd9
repository=https://github.com/webmproject/libwebp.git
output=Packages/WebPEncoder/libwebp.xcframework
licenses=PixelLoupe/Resources/libwebp-LICENSE.txt
work=build/libwebp
deployment_target=27.0

command -v cmake >/dev/null || { echo "CMake is needed: brew install cmake" >&2; exit 1; }

# Reproducible output: no timestamps in any archive, and source paths recorded relative to the checkout, so the same
# source and Xcode give the same bytes on any Mac.
export ZERO_AR_DATE=1
prefix_map="-ffile-prefix-map=$PWD/$work/src=libwebp -ffile-prefix-map=$PWD/$work/cmake=libwebp-build"

if [[ ! -d "$work/src/.git" ]]; then
  rm -rf "$work/src"
  git clone --quiet --depth 1 --branch "$version" "$repository" "$work/src"
fi
actual=$(git -C "$work/src" rev-parse HEAD)
if [[ "$actual" != "$commit" ]]; then
  echo "libwebp $version is at $actual, not the pinned $commit" >&2
  exit 1
fi

# A Release build of the static libraries: no tools, extras or decoder-side helpers PixelLoupe doesn't use.
generator=()
command -v ninja >/dev/null && generator=(-G Ninja)
cmake -S "$work/src" -B "$work/cmake" "${generator[@]}" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$deployment_target" \
  -DCMAKE_C_FLAGS="$prefix_map" \
  -DCMAKE_INSTALL_PREFIX="$PWD/$work/stage" \
  -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" \
  -DBUILD_SHARED_LIBS=OFF \
  -DWEBP_BUILD_ANIM_UTILS=OFF \
  -DWEBP_BUILD_CWEBP=OFF \
  -DWEBP_BUILD_DWEBP=OFF \
  -DWEBP_BUILD_GIF2WEBP=OFF \
  -DWEBP_BUILD_IMG2WEBP=OFF \
  -DWEBP_BUILD_VWEBP=OFF \
  -DWEBP_BUILD_WEBPINFO=OFF \
  -DWEBP_BUILD_WEBPMUX=OFF \
  -DWEBP_BUILD_EXTRAS=OFF \
  -DWEBP_BUILD_FUZZTEST=OFF \
  -DWEBP_BUILD_LIBWEBPMUX=ON \
  -DWEBP_USE_THREAD=ON \
  >/dev/null
cmake --build "$work/cmake" --config Release
rm -rf "$work/stage"
cmake --install "$work/cmake" --config Release >/dev/null

# One static library (the encoder, SharpYUV and mux) and the headers the wrapper includes.
libraries=(
  "$work/stage/lib/libwebp.a"
  "$work/stage/lib/libsharpyuv.a"
  "$work/stage/lib/libwebpmux.a"
)
for library in $libraries; do
  [[ -f "$library" ]] || { echo "Expected $library from the libwebp build" >&2; exit 1; }
done
rm -rf "$work/xcframework"
mkdir -p "$work/xcframework/Headers/webp"
libtool -static -no_warning_for_no_symbols -o "$work/xcframework/libwebp.a" $libraries
strip -S "$work/xcframework/libwebp.a"
cp "$work/stage/include/webp/"{types,encode,mux,mux_types}.h "$work/xcframework/Headers/webp/"
rm -rf "$output"
xcodebuild -create-xcframework -library "$work/xcframework/libwebp.a" -headers "$work/xcframework/Headers" \
  -output "$output" >/dev/null

{
  echo "PixelLoupe encodes WebP with libwebp $version (with its SharpYUV and mux libraries). Its license and patent"
  echo "grant follow."
  for part in "libwebp:COPYING" "libwebp patent grant:PATENTS"; do
    echo
    echo "==== ${part%%:*} ===="
    echo
    cat "$work/src/${part#*:}"
  done
} > "$licenses"

echo "libwebp $version ($commit) in $output ($(du -sh "$output" | cut -f1)); licenses in $licenses"
