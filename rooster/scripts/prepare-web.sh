#!/bin/sh -ve

# Build vodozemac (the encryption library) to wasm from the vendored copy
# (third_party/README.md), so the web app gets the same dependencies as the
# desktop ones.
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
# build-web runs from a Dart package that depends on the bridge.
rm -rf .vodozemac && mkdir -p .vodozemac
cat > .vodozemac/pubspec.yaml <<'EOF'
name: vodozemac_web
publish_to: none
environment:
  sdk: ^3.6.0
dependencies:
  flutter_rust_bridge: 2.13.0
EOF
flutter_rust_bridge_codegen build-web --dart-root .vodozemac \
  --rust-root "$(readlink -f ../third_party/flutter_vodozemac/rust)" --release
rm -f ./assets/vodozemac/vodozemac_bindings_dart*
mv .vodozemac/web/pkg/vodozemac_bindings_dart* ./assets/vodozemac/
rm -rf .vodozemac

# Setup livekit web worker from the vendored copy (third_party/README.md)
(cd ../third_party/livekit-client-sdk-flutter && dart pub get && \
  dart compile js web/e2ee.worker.dart -o ../../rooster/web/e2ee.worker.dart.js -m)

# Build the voice DSP (rust/audio_dsp) to WebAssembly for the AudioWorklet.
./scripts/build-audio-dsp-wasm.sh
