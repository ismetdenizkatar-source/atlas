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
SPEAKER_MODEL = sys.argv[4] if len(sys.argv) > 4 else ""
VERSION = 3  # keep equal to WhisperRequest.serverVersion
LOCK = threading.Lock()
WAKE_LOCK = threading.Lock()
SPEAKER_LOCK = threading.Lock()
WAKE_ENOUGH = 0.02  # keep equal to WakeGate.threshold
_wake = None
_wake_blank = None
_speaker = None


def _wake_reset() -> None:
    """Model.reset() recomputes four seconds of blank features each time; compute them once and reuse them."""
    global _wake_blank
    if _wake_blank is None:
        _wake.reset()
        _wake_blank = _wake.preprocessor.feature_buffer.copy()
        return
    state = _wake.preprocessor
    _wake.prediction_buffer.clear()
    state.raw_data_buffer.clear()
    state.melspectrogram_buffer = np.ones((76, 32))
    state.accumulated_samples = 0
    state.raw_data_remainder = np.empty(0)
    state.feature_buffer = _wake_blank.copy()


def _wake_pass(audio: np.ndarray) -> float:
    _wake_reset()
    pcm = (np.clip(audio, -1.0, 1.0) * 32767).astype(np.int16)
    frames = _wake.predict_clip(pcm, padding=1, chunk_size=1280)
    return float(max((max(frame.values()) for frame in frames if frame), default=0.0))


def level(audio: np.ndarray) -> np.ndarray:
    """Bring quiet speech to a steady loudness, judged by the loudest fifth of the clip."""
    if not len(audio):
        return audio
    loud = np.sort(audio ** 2)[int(len(audio) * 0.8):]
    return np.clip(audio * (0.12 / max(float(np.sqrt(loud.mean())), 1e-4)), -1.0, 1.0)


def faster(audio: np.ndarray, speed: float) -> np.ndarray:
    count = max(1, int(len(audio) / speed))
    return np.interp(np.linspace(0, len(audio) - 1, count), np.arange(len(audio)), audio).astype(np.float32)


def wake_score(audio: np.ndarray) -> float:
    """Peak "Hey Atlas" score of a clip from the local openWakeWord model (loaded on first use).

    The model misses many short, quiet clips. A miss gets two more tries: same loudness, slightly faster.
    Measured on the user's recordings this cut misses from 9/37 to 3/37 (quiet: 19/42 to 4/42) with no new false accepts.
    """
    global _wake
    if len(audio) < 1600:
        return 0.0
    with WAKE_LOCK:
        if _wake is None:
            from openwakeword.model import Model
            _wake = Model(wakeword_models=[WAKE_MODEL], inference_framework="onnx")
        best = _wake_pass(audio)
        start = level(audio[:40000])  # the call is at the start; do not rescore a long sentence
        for speed in (1.1, 1.2):
            if best >= WAKE_ENOUGH:
                break
            best = max(best, _wake_pass(faster(start, speed)))
    return best


def _mel_banks() -> np.ndarray:
    mel = lambda f: 1127.0 * np.log(1.0 + np.asarray(f) / 700.0)
    edges = np.linspace(mel(20.0), mel(8000.0), 82)
    bins = mel(np.arange(256) * 16000 / 512)
    up = (bins - edges[:-2, None]) / (edges[1:-1] - edges[:-2])[:, None]
    down = (edges[2:, None] - bins) / (edges[2:] - edges[1:-1])[:, None]
    return np.maximum(0.0, np.minimum(up, down))


MEL_BANKS = _mel_banks()


def fbank(audio: np.ndarray) -> np.ndarray:
    """Kaldi-style 80-bin log mel features with the mean removed, as the speaker model expects."""
    samples = np.asarray(audio, np.float64) * 32768
    count = 1 + (len(samples) - 400) // 160
    frames = samples[np.arange(400)[None] + 160 * np.arange(count)[:, None]]
    frames = frames - frames.mean(1, keepdims=True)
    frames = np.concatenate([frames[:, :1] * 0.03, frames[:, 1:] - 0.97 * frames[:, :-1]], 1)
    frames = frames * (0.54 - 0.46 * np.cos(2 * np.pi * np.arange(400) / 399))
    power = np.abs(np.fft.rfft(frames, 512))[:, :256] ** 2
    logs = np.log(np.maximum(power @ MEL_BANKS.T, 1.1920929e-7))
    return (logs - logs.mean(0)).astype(np.float32)


def speaker_embedding(audio: np.ndarray) -> list:
    """A voice fingerprint of the clip. Nothing is stored here."""
    global _speaker
    if len(audio) < 8000:
        return []
    with SPEAKER_LOCK:
        if _speaker is None:
            import onnxruntime
            options = onnxruntime.SessionOptions()
            options.intra_op_num_threads = 2
            _speaker = onnxruntime.InferenceSession(SPEAKER_MODEL, options, providers=["CPUExecutionProvider"])
        out = _speaker.run(None, {_speaker.get_inputs()[0].name: fbank(audio[:160000])[None]})[0][0]
    return [round(float(x), 5) for x in out / max(float(np.linalg.norm(out)), 1e-9)]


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
            self._send(200, {"ok": True, "model": MODEL, "wake": bool(WAKE_MODEL),
                             "speaker": bool(SPEAKER_MODEL), "version": VERSION})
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
        if self.path == "/speaker":
            if not SPEAKER_MODEL:
                self._send(503, {"error": "speaker model not installed"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                self._send(200, {"embedding": speaker_embedding(to_audio(self.rfile.read(length)))})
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
