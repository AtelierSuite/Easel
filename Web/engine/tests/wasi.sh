#!/bin/bash
set -eu
cd "$(dirname "$0")/../swift"
SWIFT="${SWIFT_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-6.4.2-RELEASE.xctoolchain}/usr/bin/swift"
args=(--swift-sdk "${SWIFT_SDK:-swift-6.4.2-RELEASE_wasm}" --product PaintbrushTests -c release -Xswiftc -gnone)
"$SWIFT" build "${args[@]}"
node ../tests/wasi.mjs "$("$SWIFT" build "${args[@]}" --show-bin-path)/PaintbrushTests.wasm"
