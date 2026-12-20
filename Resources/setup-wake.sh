#!/bin/bash
# ATLAS "Hey Atlas" uyanma modeli: openWakeWord + hazır hey_atlas modeli (yaklaşık 200 KB).
# Whisper kurulumunun venv'ini kullanır. Kullanım: setup-wake.sh "<kurulum klasörü>"
set -euo pipefail

BASE="${1:?kurulum klasörü gerekli}"
MODEL_URL="https://github.com/briankelley/atlas-voice-training/releases/download/hey_atlas-v1/hey_atlas.onnx"
if [ ! -x "$BASE/venv/bin/python" ] || [ ! -x "$BASE/bin/uv" ]; then
  echo "Önce Dinlemeyi Kur ile Whisper'ı kur."
  exit 1
fi
export UV_PYTHON_INSTALL_DIR="$BASE/python"
export UV_CACHE_DIR="$BASE/cache"
mkdir -p "$BASE/wake"
rm -f "$BASE/wake.ok"

echo "ADIM 1/3: openWakeWord kuruluyor…"
"$BASE/bin/uv" pip install --python "$BASE/venv/bin/python" "openwakeword==0.6.0"

echo "ADIM 2/3: Ortak ses modelleri indiriliyor…"
"$BASE/venv/bin/python" -c "import openwakeword.utils as u; u.download_models(['hey_jarvis'])"

echo "ADIM 3/3: Hey Atlas modeli indiriliyor…"
curl -fL --retry 2 -o "$BASE/wake/hey_atlas.onnx" "$MODEL_URL"
"$BASE/venv/bin/python" -c "import sys; from openwakeword.model import Model; Model(wakeword_models=[sys.argv[1]], inference_framework='onnx')" "$BASE/wake/hey_atlas.onnx"

touch "$BASE/wake.ok"
echo "TAMAM"
