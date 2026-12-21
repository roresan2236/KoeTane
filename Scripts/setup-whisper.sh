#!/bin/zsh
set -euo pipefail
[[ $(uname -m) == arm64 ]] || { echo "Apple Silicon が必要です"; exit 1; }
for tool in uv ffmpeg; do
  command -v "$tool" >/dev/null || { echo "先に brew install uv ffmpeg を実行してください"; exit 1; }
done
umask 077
venv="$HOME/Library/Application Support/KoeTane/whisper-env"
if [[ ! -x "$venv/bin/python" ]]; then
  uv venv --python 3.11 "$venv"
fi
uv pip install --python "$venv/bin/python" "mlx-whisper==0.4.3" "webrtcvad-wheels==2.0.14.post1"
HF_HUB_DISABLE_TELEMETRY=1 HF_HUB_DISABLE_IMPLICIT_TOKEN=1 "$venv/bin/python" -I - <<'PY'
from pathlib import Path
from huggingface_hub import snapshot_download
import mlx_whisper, webrtcvad
snapshot_download(
    repo_id="mlx-community/whisper-large-v3-turbo",
    revision="a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb",
    cache_dir=Path.home() / ".cache/huggingface/hub",
    allow_patterns=["config.json", "weights.safetensors"],
    token=False,
)
print("KoeTane の設定を開き直して、認識モデルを選んでください。")
PY
