#!/bin/bash
set -eu
cd "$(dirname "$0")/../swift"
# Compile the shared tests against the package, without the Apple app host.
mkdir -p Sources/PaintbrushTests/Shared
tests=$(mktemp -d Sources/PaintbrushTests/Shared/run.XXXXXX)
trap 'rm -rf "$tests"' EXIT
for suite in TestSupport AlignTests ClippingTests CompositionTests GroupMaskTests PainterTests PatternTests LayerEffectTests PathOperationTests StraightenTests VectorStrokeTests AdjustmentLayerTests BlendModeTests ColorReplaceTests EdgeTraceTests WhiteBalanceTests; do
    sed -e '/^@testable import Easel$/d' "../../../EaselTests/$suite.swift" > "$tests/$suite.swift"
done
SWIFT="${SWIFT_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-6.4.2-RELEASE.xctoolchain}/usr/bin/swift"
args=(--scratch-path .build/wasi-tests --swift-sdk "${SWIFT_SDK:-swift-6.4.2-RELEASE_wasm}" --product PaintbrushTests -c release -Xswiftc -gnone -Xswiftc -enable-testing)
"$SWIFT" build "${args[@]}"
node ../tests/wasi.mjs "$("$SWIFT" build "${args[@]}" --show-bin-path)/PaintbrushTests.wasm"
