"""ATLAS yerel Whisper sunucusu: 127.0.0.1 üzerinde WAV alır, metin döndürür. Ses Mac'ten çıkmaz."""
import io
import json
import sys
import threading
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
import mlx_whisper

MODEL = sys.argv[1]
PORT = int(sys.argv[2])
PROMPT = "Atlas."
LOCK = threading.Lock()


def to_audio(raw: bytes) -> np.ndarray:
    with wave.open(io.BytesIO(raw)) as wav:
        rate = wav.getframerate()
        frames = wav.readframes(wav.getnframes())
    audio = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0
    if rate != 16000 and len(audio):
        positions = np.linspace(0, len(audio), int(len(audio) * 16000 / rate), endpoint=False)
        audio = np.interp(positions, np.arange(len(audio)), audio).astype(np.float32)
    return audio


def transcribe(audio: np.ndarray) -> dict:
    with LOCK:
        result = mlx_whisper.transcribe(
            audio,
            path_or_hf_repo=MODEL,
            language="tr",
            initial_prompt=PROMPT,
            condition_on_previous_text=False,
            temperature=0.0,
            no_speech_threshold=0.6,
        )
    segments = [s for s in result.get("segments", []) if s.get("no_speech_prob", 0.0) < 0.6]
    # Don't spend a second inference pass on obvious decoder loops.
    if any(s.get("compression_ratio", 0) > 2.4 for s in segments):
        return {"text": "", "avg_logprob": -2}
    # Compare a second language hypothesis only when the first pass is uncertain.
    def score(rows):
        return sum(row.get("avg_logprob", -2) for row in rows) / max(1, len(rows)) if rows else -2
    # A short phrase from the former prompt repeatedly surfaced in unrelated
    # audio. Check the same recording without a prompt; never guess a replacement.
    def words(rows):
        return " ".join(s.get("text", "").strip() for s in rows).strip(" .,!?:…").lower().replace("\u0307", "")
    if words(segments) in {"ingilizce karışık", "türkçe ve ingilizce karışık"}:
        with LOCK:
            retry = mlx_whisper.transcribe(audio, path_or_hf_repo=MODEL, language="tr",
                                            condition_on_previous_text=False, temperature=0.0)
        check = [s for s in retry.get("segments", []) if s.get("no_speech_prob", 1) < 0.6]
        if not check or score(check) < -0.85 or any(s.get("compression_ratio", 0) > 2.4 for s in check):
            return {"text": "[ses belirsiz]", "avg_logprob": -2}
        if words(check) != words(segments) and score(check) < score(segments):
            return {"text": "[ses belirsiz]", "avg_logprob": -2}
        return {"text": " ".join(s.get("text", "").strip() for s in check), "avg_logprob": float(score(check))}
    # Keep a standalone wake word local instead of replacing it with an
    # unrelated English hypothesis. Never grant a command this exception.
    wake_only = " ".join(s.get("text", "").strip() for s in segments).strip(" .,!?:…").casefold() == "atlas"
    if segments and not wake_only and score(segments) < -0.65 and len(audio) <= 96000:
        with LOCK:
            other = mlx_whisper.transcribe(audio, path_or_hf_repo=MODEL, language="en",
                                           condition_on_previous_text=False, temperature=0.0)
        english = [s for s in other.get("segments", []) if s.get("no_speech_prob", 1) < 0.5]
        if score(english) > score(segments) + 0.25 and all(s.get("compression_ratio", 0) <= 2.4 for s in english):
            segments = english
    return {"text": " ".join(s.get("text", "").strip() for s in segments).strip(),
            "avg_logprob": float(score(segments))}


class Handler(BaseHTTPRequestHandler):
    def _send(self, code: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        if self.path == "/health":
            self._send(200, {"ok": True, "model": MODEL})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self) -> None:
        if self.path != "/transcribe":
            self._send(404, {"error": "not found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            self._send(200, transcribe(to_audio(self.rfile.read(length))))
        except Exception as error:  # a bad request must not kill the server
            self._send(400, {"error": str(error)})

    def log_message(self, *args) -> None:
        pass


if __name__ == "__main__":
    transcribe(np.zeros(8000, dtype=np.float32))  # load the model before reporting healthy
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
