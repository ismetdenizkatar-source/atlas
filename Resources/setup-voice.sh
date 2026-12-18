#!/bin/bash
# ATLAS ses kurulumu: Piper (yerel, ücretsiz Türkçe ses) ve üç Türkçe erkek sesi.
# Kullanım: setup-voice.sh "<kurulum klasörü>"
set -euo pipefail

BASE="${1:?kurulum klasörü gerekli}"
mkdir -p "$BASE/bin" "$BASE/voices"
export UV_PYTHON_INSTALL_DIR="$BASE/python"
export UV_CACHE_DIR="$BASE/cache"

echo "ADIM 1/3: Kurulum aracı (uv) hazırlanıyor…"
if [ ! -x "$BASE/bin/uv" ]; then
  curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$BASE/bin" UV_NO_MODIFY_PATH=1 sh
fi

echo "ADIM 2/3: Piper kuruluyor (birkaç dakika sürebilir)…"
"$BASE/bin/uv" venv --python 3.12 --allow-existing "$BASE/venv"
"$BASE/bin/uv" pip install --python "$BASE/venv/bin/python" "piper-tts[http]==1.9.2"

echo "ADIM 3/3: Türkçe erkek sesleri indiriliyor…"
"$BASE/venv/bin/python" -m piper_tts.download_voices \
  tr_TR-fahrettin-medium tr_TR-fettah-medium tr_TR-dfki-medium \
  --data-dir "$BASE/voices"

echo "TAMAM"
