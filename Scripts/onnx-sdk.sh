#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build
cd build

version=1.32.0
digest=8ddca23f532b9d4fbb279ba9b08dab6c0ac94fdc9aec2eb44a1db7049216c043
name=onnxruntime-osx-arm64-$version
archive=$name.tgz
if [[ -f onnx-sdk/version && $(<onnx-sdk/version) == "$digest" && -s onnx-sdk/include/module.modulemap && \
      -s onnx-sdk/lib/libonnxruntime.1.dylib && -s onnx-sdk/LICENSE && -s onnx-sdk/ThirdPartyNotices.txt ]]; then
    exit 0
fi

stage=$(mktemp -d onnx.XXXXXXXX)
if [[ ! -f "$archive" ]]; then
    curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --retry 2 --max-time 600 "https://github.com/microsoft/onnxruntime/releases/download/v$version/$archive" \
        -o "$stage/$archive"
    print "$digest  $stage/$archive" | shasum -a 256 -c -
    mv "$stage/$archive" "$archive"
else
    print "$digest  $archive" | shasum -a 256 -c -
fi
tar -xzf "$archive" -C "$stage" --strip-components=1 \
    "$name/include" "$name/LICENSE" "$name/ThirdPartyNotices.txt" "$name/lib/libonnxruntime.$version.dylib"
mv "$stage/lib/libonnxruntime.$version.dylib" "$stage/lib/libonnxruntime.1.dylib"
ln -s libonnxruntime.1.dylib "$stage/lib/libonnxruntime.dylib"
print 'module COnnxRuntime { header "onnxruntime_c_api.h" export * }' > "$stage/include/module.modulemap"
print "$digest" > "$stage/version"
if [[ -e onnx-sdk ]]; then
    mv onnx-sdk "$stage/previous"
fi
mv "$stage" onnx-sdk
