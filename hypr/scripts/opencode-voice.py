#!/usr/bin/env python3
"""Global Hyprland voice-to-OpenCode toggle script.

Records from the default PipeWire mic with `pw-record`, transcribes locally
using the existing opencode-voice-dictation `whisper-server` + model, and
submits the text directly to the active OpenCode session via `opencode api`
without switching workspaces or stealing focus.
"""

from __future__ import annotations

import fcntl
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

HOME = Path.home()
RUNTIME_DIR = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/tmp/opencode-voice-{os.getuid()}") / "opencode-voice"
LOCK_FILE = RUNTIME_DIR / "lock"
STATE_FILE = RUNTIME_DIR / "recording.json"
AUDIO_FILE = RUNTIME_DIR / "recording.wav"
SERVER_LOG = RUNTIME_DIR / "whisper-server.log"

WHISPER_ROOT = HOME / ".local/share/opencode-voice-dictation/whisper.cpp"
WHISPER_BIN_DIR = WHISPER_ROOT / "whisper-bin-ubuntu-x64"
WHISPER_SERVER_BIN = WHISPER_BIN_DIR / "whisper-server"
DEFAULT_MODEL = WHISPER_ROOT / "ggml-large-v3-turbo-q5_0.bin"

SERVER_HOST = "127.0.0.1"
SERVER_PORT = int(os.environ.get("OPENCODE_VOICE_PORT", "18199"))
WHISPER_LANG = os.environ.get("OPENCODE_VOICE_LANG", "id")
WHISPER_THREADS = os.environ.get("OPENCODE_VOICE_THREADS", "9")
MIN_FREE_VRAM_MIB = int(os.environ.get("OPENCODE_VOICE_MIN_VRAM_MIB", "900"))
MAX_RECORD_SECONDS = int(os.environ.get("OPENCODE_VOICE_MAX_SECONDS", "90"))
MIN_AUDIO_BYTES = 16000 * 2 * 3 // 10  # ~0.3s at 16kHz s16 mono

NOTIFY_ID = "987654"
SOUNDS = {
    "start": "/usr/share/sounds/freedesktop/stereo/message-new-instant.oga",
    "stop": "/usr/share/sounds/freedesktop/stereo/complete.oga",
    "error": "/usr/share/sounds/freedesktop/stereo/dialog-warning.oga",
    "cancel": "/usr/share/sounds/freedesktop/stereo/audio-volume-change.oga",
}

OPENCODE_BIN = shutil.which("opencode") or str(HOME / ".opencode/bin/opencode")


def notify(title: str, body: str = "", urgency: str = "normal", expire_ms: int = 3000) -> None:
    cmd = [
        "notify-send",
        "-a", "OpenCode Voice",
        "-r", NOTIFY_ID,
        "-u", urgency,
        "-t", str(expire_ms),
        title,
    ]
    if body:
        cmd.append(body)
    subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def play_sound(kind: str) -> None:
    path = SOUNDS.get(kind)
    if not path or not os.path.exists(path):
        return
    player = shutil.which("pw-play") or shutil.which("paplay")
    if player:
        subprocess.Popen([player, path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def read_state() -> dict | None:
    if not STATE_FILE.exists():
        return None
    try:
        data = json.loads(STATE_FILE.read_text(encoding="utf-8"))
        pid = int(data.get("pid", 0))
        if pid > 0 and pid_alive(pid):
            return data
    except Exception:
        pass
    STATE_FILE.unlink(missing_ok=True)
    return None


def clear_state() -> None:
    STATE_FILE.unlink(missing_ok=True)


def port_open(host: str, port: int, timeout: float = 0.25) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def find_existing_whisper_port() -> int | None:
    if port_open(SERVER_HOST, SERVER_PORT):
        return SERVER_PORT
    # Reuse an already-running whisper-server from the OpenCode plugin if present.
    try:
        out = subprocess.check_output(["pgrep", "-af", "whisper-server"], text=True, stderr=subprocess.DEVNULL)
        for line in out.splitlines():
            m = re.search(r"--port\s+(\d+)", line)
            if m:
                port = int(m.group(1))
                if port_open(SERVER_HOST, port):
                    return port
    except Exception:
        pass
    return None


def free_vram_mib() -> int | None:
    nvidia_smi = shutil.which("nvidia-smi")
    if not nvidia_smi:
        return None
    try:
        out = subprocess.check_output(
            [nvidia_smi, "--query-gpu=memory.free", "--format=csv,noheader,nounits"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=2,
        )
        first = out.strip().splitlines()[0].strip()
        return int(first)
    except Exception:
        return None


def ensure_whisper_server() -> int:
    existing = find_existing_whisper_port()
    if existing is not None:
        return existing

    if not WHISPER_SERVER_BIN.exists():
        raise RuntimeError(f"whisper-server not found: {WHISPER_SERVER_BIN}")
    if not DEFAULT_MODEL.exists():
        raise RuntimeError(f"Model not found: {DEFAULT_MODEL}")

    args = [
        str(WHISPER_SERVER_BIN),
        "-m", str(DEFAULT_MODEL),
        "-l", WHISPER_LANG,
        "-t", WHISPER_THREADS,
        "--host", SERVER_HOST,
        "--port", str(SERVER_PORT),
    ]

    vram = free_vram_mib()
    use_cpu = vram is not None and vram < MIN_FREE_VRAM_MIB
    if use_cpu:
        args.append("-ng")

    env = os.environ.copy()
    ld_prev = env.get("LD_LIBRARY_PATH", "")
    env["LD_LIBRARY_PATH"] = f"{WHISPER_BIN_DIR}:{ld_prev}" if ld_prev else str(WHISPER_BIN_DIR)

    mode_label = "CPU" if use_cpu else "GPU"
    notify("⏳ Memuat Whisper…", f"Mode {mode_label} (pertama kali butuh beberapa detik)", expire_ms=10000)

    log_fp = open(SERVER_LOG, "ab")
    try:
        subprocess.Popen(
            args,
            cwd=str(WHISPER_BIN_DIR),
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=log_fp,
            stderr=log_fp,
            start_new_session=True,
        )
    finally:
        log_fp.close()

    deadline = time.monotonic() + 60.0
    while time.monotonic() < deadline:
        if port_open(SERVER_HOST, SERVER_PORT, timeout=0.4):
            return SERVER_PORT
        time.sleep(0.25)

    raise RuntimeError("whisper-server tidak siap dalam 60 detik")


def transcribe_wav(port: int, wav_path: Path) -> str:
    boundary = f"----opencodevoice{uuid.uuid4().hex}"
    audio_bytes = wav_path.read_bytes()

    parts = [
        f"--{boundary}\r\n"
        f'Content-Disposition: form-data; name="file"; filename="audio.wav"\r\n'
        f"Content-Type: audio/wav\r\n\r\n".encode("utf-8"),
        audio_bytes,
        b"\r\n",
        f"--{boundary}\r\n"
        f'Content-Disposition: form-data; name="response_format"\r\n\r\n'
        f"json\r\n".encode("utf-8"),
        f"--{boundary}--\r\n".encode("utf-8"),
    ]
    body = b"".join(parts)

    req = urllib.request.Request(
        f"http://{SERVER_HOST}:{port}/inference",
        data=body,
        headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=180) as resp:
        payload = json.loads(resp.read().decode("utf-8", errors="replace"))
    return clean_transcript(str(payload.get("text", "")))


def clean_transcript(text: str) -> str:
    text = text.strip()
    if not text:
        return ""
    noise_patterns = (
        r"^\[(?:BLANK_AUDIO|SILENCE|MUSIC|NOISE|AUDIO)\]$",
        r"^\((?:music|musik|silence|blank audio|noise)\)$",
        r"^\[[^\]]*\]$",
    )
    for pat in noise_patterns:
        if re.fullmatch(pat, text, flags=re.IGNORECASE):
            return ""
    return re.sub(r"\s+", " ", text).strip()


def opencode_api(method: str, path: str, data: dict | None = None) -> dict:
    cmd = [OPENCODE_BIN, "api", method, path]
    if data is not None:
        cmd.extend(["-d", json.dumps(data, ensure_ascii=False)])
    out = subprocess.check_output(cmd, text=True, stderr=subprocess.PIPE, timeout=30)
    return json.loads(out) if out.strip() else {}


def desktop_window_title() -> str | None:
    try:
        out = subprocess.check_output(["hyprctl", "clients", "-j"], text=True, stderr=subprocess.DEVNULL, timeout=3)
        clients = json.loads(out)
    except Exception:
        return None
    for c in clients:
        if c.get("class") == "ai.opencode.desktop":
            title = str(c.get("title") or "").strip()
            if title.endswith(" · OpenCode"):
                title = title[: -len(" · OpenCode")].strip()
            if title and title.lower() != "opencode":
                return title
    return None


def resolve_target_session() -> tuple[str, str]:
    sessions_resp = opencode_api("GET", "/api/session")
    sessions = sessions_resp.get("data", []) if isinstance(sessions_resp, dict) else []
    sessions_sorted = sorted(
        sessions,
        key=lambda s: int((s.get("time") or {}).get("updated") or 0),
        reverse=True,
    )

    win_title = desktop_window_title()
    if win_title:
        for s in sessions_sorted:
            if str(s.get("title") or "").strip() == win_title:
                return str(s["id"]), win_title

    try:
        active_resp = opencode_api("GET", "/api/session/active")
        active_map = active_resp.get("data", {}) if isinstance(active_resp, dict) else {}
        if isinstance(active_map, dict) and active_map:
            active_id = next(iter(active_map.keys()))
            for s in sessions_sorted:
                if s.get("id") == active_id:
                    return active_id, str(s.get("title") or active_id)
            return active_id, active_id
    except Exception:
        pass

    if sessions_sorted:
        top = sessions_sorted[0]
        return str(top["id"]), str(top.get("title") or top["id"])

    raise RuntimeError("Tidak ada session OpenCode ditemukan")


def start_recording() -> None:
    RUNTIME_DIR.mkdir(parents=True, exist_ok=True)
    AUDIO_FILE.unlink(missing_ok=True)

    pw_record = shutil.which("pw-record")
    if not pw_record:
        raise RuntimeError("pw-record tidak ditemukan")

    proc = subprocess.Popen(
        [pw_record, "--rate", "16000", "--channels", "1", "--format", "s16", str(AUDIO_FILE)],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    time.sleep(0.08)
    if proc.poll() is not None:
        raise RuntimeError("Gagal mulai merekam dari mikrofon")

    STATE_FILE.write_text(
        json.dumps({"pid": proc.pid, "started": time.time(), "audio": str(AUDIO_FILE)}),
        encoding="utf-8",
    )
    play_sound("start")
    notify("🎙 Rekam suara…", "Tekan SUPER+Space lagi untuk kirim · SUPER+Shift+Space batal", expire_ms=MAX_RECORD_SECONDS * 1000)


def stop_pw_record(pid: int) -> None:
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        return
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline and pid_alive(pid):
        time.sleep(0.05)
    if pid_alive(pid):
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass


def stop_and_send(state: dict) -> None:
    pid = int(state["pid"])
    clear_state()
    stop_pw_record(pid)
    play_sound("stop")

    if not AUDIO_FILE.exists() or AUDIO_FILE.stat().st_size < MIN_AUDIO_BYTES:
        AUDIO_FILE.unlink(missing_ok=True)
        notify("Voice dibatalkan", "Rekaman terlalu pendek", expire_ms=2000)
        return

    notify("⏳ Memproses suara…", "Transkripsi lokal whisper.cpp", expire_ms=30000)

    try:
        port = ensure_whisper_server()
        text = transcribe_wav(port, AUDIO_FILE)
    finally:
        AUDIO_FILE.unlink(missing_ok=True)

    if not text:
        play_sound("error")
        notify("Suara kosong", "Tidak ada teks terdeteksi", expire_ms=2500)
        return

    session_id, session_title = resolve_target_session()
    opencode_api("POST", f"/api/session/{session_id}/prompt", {"text": text})
    preview = text if len(text) <= 140 else text[:137] + "…"
    notify(f"✅ Terkirim → {session_title}", preview, expire_ms=4500)


def cancel_recording() -> None:
    state = read_state()
    if not state:
        return
    stop_pw_record(int(state["pid"]))
    clear_state()
    AUDIO_FILE.unlink(missing_ok=True)
    play_sound("cancel")
    notify("Voice dibatalkan", "", expire_ms=1800)


def stop_server() -> None:
    try:
        out = subprocess.check_output(["pgrep", "-af", f"whisper-server.*--port {SERVER_PORT}"], text=True)
        for line in out.splitlines():
            pid = int(line.split()[0])
            os.kill(pid, signal.SIGTERM)
        notify("Whisper server dihentikan", f"Port {SERVER_PORT}", expire_ms=2000)
    except Exception:
        notify("Whisper server tidak sedang jalan", "", expire_ms=2000)


def main() -> int:
    action = sys.argv[1] if len(sys.argv) > 1 else "toggle"
    RUNTIME_DIR.mkdir(parents=True, exist_ok=True)

    with open(LOCK_FILE, "w", encoding="utf-8") as lock_fp:
        try:
            fcntl.flock(lock_fp.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return 0

        try:
            if action == "cancel":
                cancel_recording()
            elif action == "stop-server":
                stop_server()
            else:
                state = read_state()
                if state:
                    stop_and_send(state)
                else:
                    start_recording()
        except Exception as exc:
            play_sound("error")
            notify("❌ Voice gagal", str(exc)[:180], urgency="critical", expire_ms=5000)
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
