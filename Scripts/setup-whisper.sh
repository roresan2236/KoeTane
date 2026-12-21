#!/bin/zsh -f
# アプリからの実行時、標準出力には進捗を表す行だけを出す。
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[[ $(uname -m) == arm64 ]] || { echo "Apple Silicon required" >&2; exit 1; }
requirements="${0:A:h}/requirements.txt"
base="$HOME/Library/Application Support/KoeTane"
envDir="$base/whisper-env"
revision=a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb
model="$HOME/.cache/huggingface/hub/models--mlx-community--whisper-large-v3-turbo/snapshots/$revision"
mkdir -p "$base" "$model"
stage=$(mktemp -d "$base/setup.XXXXXXXX")

# 検証に成功したファイルだけをキャッシュに置く。
fetch() {
  local url="$1" dest="$2" digest="$3" temp
  if [[ -f "$dest" ]] && [[ $(shasum -a 256 < "$dest") == "$digest  -" ]]; then
    return 0
  fi
  temp=$(mktemp "$dest.XXXXXXXX")
  curl -q --fail --silent --show-error --location --proto '=https' --retry 2 --connect-timeout 30 --speed-time 60 --speed-limit 1024 --output "$temp" "$url"
  [[ $(shasum -a 256 < "$temp") == "$digest  -" ]] || { echo "SHA-256 mismatch: ${dest:t}" >&2; exit 1; }
  mv -f "$temp" "$dest"
}

echo runtime
archive="$base/uv-0.14.0.tar.gz"
fetch https://github.com/astral-sh/uv/releases/download/0.14.0/uv-aarch64-apple-darwin.tar.gz "$archive" 9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1
tar -xzf "$archive" -C "$stage" --strip-components 1 uv-aarch64-apple-darwin/uv
export UV_PYTHON_INSTALL_DIR="$base/python" UV_CACHE_DIR="$base/uv-cache" UV_NO_CONFIG=1
"$stage/uv" venv --managed-python --python 3.11.18 "$stage/venv" >&2

echo packages
"$stage/uv" pip install --python "$stage/venv/bin/python" --require-hashes --only-binary :all: -r "$requirements" >&2

echo model
repo="https://huggingface.co/mlx-community/whisper-large-v3-turbo/resolve/$revision"
fetch "$repo/config.json" "$model/config.json" b34fc29e4e11e0a25e812775dd67f4dd16fc2c8eb43d28ae25ff7d660ecb6379
fetch "$repo/weights.safetensors" "$model/weights.safetensors" 951ed3fc1203e6a62467abb2144a96ce7eafca8fa77e3704fdb8635ff3e7f8a6

echo verify
HF_HUB_OFFLINE=1 "$stage/venv/bin/python" -I -c 'import mlx_whisper, webrtcvad, numpy' >&2
touch "$stage/venv/.ready"
# 仮想環境の絶対パスを維持し、旧環境は切り替え後も残す。
ln -s "$stage/venv" "$stage/active"
if [[ -e "$envDir" || -L "$envDir" ]]; then
  mv "$envDir" "$stage/previous"
fi
if ! mv "$stage/active" "$envDir"; then
  if [[ -e "$stage/previous" || -L "$stage/previous" ]]; then
    mv "$stage/previous" "$envDir"
  fi
  exit 1
fi
