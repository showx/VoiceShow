#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
model=${QWEN_MODEL_DIR:-"$PWD/../sandbox-poc/.build/custom"}
mlx=${MLX_ROOT:-"$PWD/../.venv-mlx/lib/python3.11/site-packages/mlx"}
mkdir -p .build/{model/speech_tokenizer,lib} dist
for file in config.json model.safetensors vocab.json merges.txt speech_tokenizer/{config.json,model.safetensors}; do
  cp -cL "$model/$file" ".build/model/$file"
done
cp -cL "$mlx/lib/"{libjaccl.dylib,libmlx.dylib,mlx.metallib} .build/lib/
ln -sfn "$mlx/include" .build/include
(cd .build && shasum -a 256 -c ../assets.sha256)
plutil -lint Info.plist VoiceShow.entitlements PrivacyInfo.xcprivacy
xcodegen generate
