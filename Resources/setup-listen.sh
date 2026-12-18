#!/bin/bash
# ATLAS dinleme kurulumu: yerel Whisper (Apple Silicon, mlx-whisper) ve seçilen model.
# Kullanım: setup-listen.sh "<kurulum klasörü>" "<huggingface model>" "<model kısa adı>"
set -euo pipefail

BASE="${1:?kurulum klasörü gerekli}"
REPO="${2:?model gerekli}"
NAME="${3:?model adı gerekli}"
mkdir -p "$BASE/bin" "$BASE/hf"
export UV_PYTHON_INSTALL_DIR="$BASE/python"
export UV_CACHE_DIR="$BASE/cache"
export HF_HOME="$BASE/hf"

echo "ADIM 1/3: Kurulum aracı hazırlanıyor…"
if [ ! -x "$BASE/bin/uv" ]; then
  curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$BASE/bin" UV_NO_MODIFY_PATH=1 sh
fi
"$BASE/bin/uv" venv --python 3.12 --allow-existing "$BASE/venv"

echo "ADIM 2/3: Whisper kuruluyor (birkaç dakika sürebilir)…"
"$BASE/bin/uv" pip install --python "$BASE/venv/bin/python" "mlx-whisper==0.4.3"

echo "ADIM 3/3: Konuşma modeli indiriliyor ($NAME)…"
"$BASE/venv/bin/python" -c "import sys; from huggingface_hub import snapshot_download; snapshot_download(sys.argv[1])" "$REPO"

touch "$BASE/whisper-$NAME.ok"
echo "TAMAM"
