#!/usr/bin/env bash
# Fetches the official prebuilt onnxruntime.xcframework (needed for Piper's
# and Kokoro's acoustic models) into NativeCores/onnxruntime/build-apple/.
#
# onnxruntime ships no iOS binary in its GitHub releases. CocoaPods
# ("onnxruntime-c") points source.http at
#   https://download.onnxruntime.ai/pod-archive-onnxruntime-c-<version>.zip
# That host currently presents a *.azureedge.net certificate and returns 404
# for 1.20.0 through 1.30.0 (microsoft/onnxruntime#34408). The same 1.20.0
# xcframework is inside the official Microsoft.ML.OnnxRuntime NuGet package,
# which is what this script downloads. Stay on 1.20.0: the app's C calls are
# built against that ORT_API_VERSION.
#
# Not vendored in git — same reasoning as whisper.xcframework/llama.xcframework/
# openjtalk.xcframework (all gitignored build artifacts, regenerated locally).
set -euo pipefail
VERSION="1.20.0"
NUPKG_URL="https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/${VERSION}/microsoft.ml.onnxruntime.${VERSION}.nupkg"
# sha256 of the nupkg, then of the xcframework zip stored inside it.
NUPKG_SHA256="36dbafacb1bc532e92d02371bd70582a61105872561fc9982314854d1c7ebf72"
XCF_SHA256="d92cacf2ec95cddff5b4b87695b7772563cba0de6cfa28c81627ed2a8f9c399c"
INNER_ZIP="runtimes/ios/native/onnxruntime.xcframework.zip"
DEST="$(dirname "${BASH_SOURCE[0]}")/../../NativeCores/onnxruntime"

hash_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

expect_hash() {
  local file="$1" expected="$2" label="$3"
  local actual
  actual="$(hash_file "$file")"
  if [ "$actual" != "$expected" ]; then
    echo "checksum mismatch for ${label}: expected ${expected}, got ${actual}" >&2
    exit 1
  fi
}

mkdir -p "$DEST/build-apple"
curl -fL "$NUPKG_URL" -o /tmp/onnxruntime-c.nupkg
expect_hash /tmp/onnxruntime-c.nupkg "$NUPKG_SHA256" "Microsoft.ML.OnnxRuntime ${VERSION} nupkg"
unzip -p /tmp/onnxruntime-c.nupkg "$INNER_ZIP" > /tmp/onnxruntime-c.zip
expect_hash /tmp/onnxruntime-c.zip "$XCF_SHA256" "onnxruntime.xcframework.zip"
rm -rf /tmp/onnxruntime-c-extracted
unzip -oq /tmp/onnxruntime-c.zip -d /tmp/onnxruntime-c-extracted
rm -rf "$DEST/build-apple/onnxruntime.xcframework"
mv /tmp/onnxruntime-c-extracted/onnxruntime.xcframework "$DEST/build-apple/"
rm -rf /tmp/onnxruntime-c.nupkg /tmp/onnxruntime-c.zip /tmp/onnxruntime-c-extracted

# Flattened headers dir (project.yml's HEADER_SEARCH_PATHS): the xcframework's
# per-platform slice paths (ios-arm64 vs ios-arm64_x86_64-simulator) aren't a
# fixed path Xcode's HEADER_SEARCH_PATHS can reference directly the way
# framework-search-path-based linking can, so the bridging header's
# `#import <onnxruntime_c_api.h>` needs a stable, platform-independent copy.
rm -rf "$DEST/build-apple/Headers"
cp -R "$DEST/build-apple/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers" "$DEST/build-apple/Headers"

echo "onnxruntime.xcframework fetched to $DEST/build-apple/"
