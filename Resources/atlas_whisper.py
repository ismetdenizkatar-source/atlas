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
WAKE_MODEL = sys.argv[3] if len(sys.argv) > 3 else ""
LOCK = threading.Lock()
WAKE_LOCK = threading.Lock()
_wake = None


def wake_score(audio: np.ndarray) -> float:
    """Peak "Hey Atlas" score of a clip from the local openWakeWord model (loaded on first use)."""
    global _wake
    with WAKE_LOCK:
        if _wake is None:
            from openwakeword.model import Model
            _wake = Model(wakeword_models=[WAKE_MODEL], inference_framework="onnx")
        _wake.reset()
        pcm = (np.clip(audio, -1.0, 1.0) * 32767).astype(np.int16)
        frames = _wake.predict_clip(pcm, padding=1, chunk_size=1280)
    return float(max((max(frame.values()) for frame in frames if frame), default=0.0))


def to_audio(raw: bytes) -> np.ndarray:
    with wave.open(io.BytesIO(raw)) as wav:
        rate = wav.getframerate()
        frames = wav.readframes(wav.getnframes())
    audio = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0
    if rate != 16000 and len(audio):
        positions = np.linspace(0, len(audio), int(len(audio) * 16000 / rate), endpoint=False)
        audio = np.interp(positions, np.arange(len(audio)), audio).astype(np.float32)
    return audio


def transcribe(audio: np.ndarray, preview: bool = False) -> dict:
    with LOCK:
        result = mlx_whisper.transcribe(
            audio,
            path_or_hf_repo=MODEL,
            language="tr",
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
    # Drop the former prompt fragment before any retry or chat handoff.
    # Do not substitute another guess for a known spurious transcript.
    words = " ".join(s.get("text", "").strip() for s in segments).strip(" .,!?:…").lower().replace("\u0307", "")
    if words in {"ingilizce karışık", "türkçe ve ingilizce karışık",
                 "ingilizce karışık konuşma", "türkçe ve ingilizce karışık konuşma"}:
        return {"text": "", "avg_logprob": -2}
    # Keep a standalone wake word local instead of replacing it with an
    # unrelated English hypothesis. Never grant a command this exception.
    wake_only = " ".join(s.get("text", "").strip() for s in segments).strip(" .,!?:…").casefold() == "atlas"
    if not preview and segments and not wake_only and score(segments) < -0.65 and len(audio) <= 96000:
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
            self._send(200, {"ok": True, "model": MODEL, "wake": bool(WAKE_MODEL)})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self) -> None:
        if self.path == "/wake":
            if not WAKE_MODEL:
                self._send(503, {"error": "wake model not installed"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                self._send(200, {"score": wake_score(to_audio(self.rfile.read(length)))})
            except (BrokenPipeError, ConnectionResetError):
                return
            except Exception as error:
                self._send(500, {"error": str(error)})
            return
        if self.path != "/transcribe":
            self._send(404, {"error": "not found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            preview = self.headers.get("X-Atlas-Wake") == "1"
            self._send(200, transcribe(to_audio(self.rfile.read(length)), preview=preview))
        except (BrokenPipeError, ConnectionResetError):
            return
        except Exception as error:  # a bad request must not kill the server
            self._send(400, {"error": str(error)})

    def log_message(self, *args) -> None:
        pass


if __name__ == "__main__":
    transcribe(np.zeros(8000, dtype=np.float32))  # load the model before reporting healthy
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
