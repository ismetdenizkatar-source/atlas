#!/bin/bash
# ATLAS ses profili: küçük bir yerel konuşmacı modeli (CAM++, yaklaşık 29 MB). İsteğe bağlıdır.
# Whisper kurulumunun venv'ini kullanır. Kullanım: setup-speaker.sh "<kurulum klasörü>"
set -euo pipefail

BASE="${1:?kurulum klasörü gerekli}"
MODEL_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/wespeaker_en_voxceleb_CAM%2B%2B.onnx"
MODEL_SHA="00eddc01af58afef93d870df1138e41711619b4b7c1c505b48106ee003daa833"
if [ ! -x "$BASE/venv/bin/python" ] || [ ! -x "$BASE/bin/uv" ]; then
  echo "Önce Dinlemeyi Kur ile Whisper'ı kur."
  exit 1
fi
export UV_PYTHON_INSTALL_DIR="$BASE/python"
export UV_CACHE_DIR="$BASE/cache"
mkdir -p "$BASE/speaker"
rm -f "$BASE/speaker.ok"

echo "ADIM 1/2: Gerekli paket denetleniyor…"
"$BASE/venv/bin/python" -c "import onnxruntime" 2>/dev/null || "$BASE/bin/uv" pip install --python "$BASE/venv/bin/python" onnxruntime

echo "ADIM 2/2: Ses profili modeli indiriliyor (29 MB)…"
curl -fL --retry 2 -o "$BASE/speaker/campplus.part" "$MODEL_URL"
if [ "$(shasum -a 256 "$BASE/speaker/campplus.part" | cut -d' ' -f1)" != "$MODEL_SHA" ]; then
  rm -f "$BASE/speaker/campplus.part"
  echo "İnen dosya beklenen dosya değil, kurulmadı."
  exit 1
fi
mv "$BASE/speaker/campplus.part" "$BASE/speaker/campplus.onnx"
"$BASE/venv/bin/python" -c "import sys, onnxruntime; onnxruntime.InferenceSession(sys.argv[1], providers=['CPUExecutionProvider'])" "$BASE/speaker/campplus.onnx"

touch "$BASE/speaker.ok"
echo "TAMAM"
